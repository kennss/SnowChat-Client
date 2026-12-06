/**
 * @file        LiteRtLmBridge.kt
 * @description LiteRT-LM Engine ↔ Flutter MethodChannel bridge.
 *              Loads the Gemma 4 E2B .litertlm model and runs streaming inference.
 *              Follows the LlmChatModelHelper pattern of Google AI Edge Gallery.
 * @author      Kennt Kim
 * @company     Calida Lab
 * @created     2026-04-16
 * @lastUpdated 2026-12-01 (comments translated to English). Earlier 2026-04-20
 *
 * @functions
 *  - initialize(): create the Engine + Conversation
 *  - sendMessage(): streaming inference (EventChannel)
 *  - resetConversation(): reset the conversation history
 *  - dispose(): release resources
 */

package com.snowchat.snowchat

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.Content
import com.google.ai.edge.litertlm.Contents
import com.google.ai.edge.litertlm.Conversation
import com.google.ai.edge.litertlm.ConversationConfig
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.EngineConfig
import com.google.ai.edge.litertlm.Message
import com.google.ai.edge.litertlm.MessageCallback
import com.google.ai.edge.litertlm.SamplerConfig
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CancellationException

private const val TAG = "LiteRtLmBridge"
private const val METHOD_CHANNEL = "com.snowchat/litert_lm"
private const val EVENT_CHANNEL = "com.snowchat/litert_lm_stream"

class LiteRtLmBridge(
    private val context: Context,
    flutterEngine: FlutterEngine,
) : MethodChannel.MethodCallHandler {

    private val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null

    private var engine: Engine? = null
    private var conversation: Conversation? = null
    // V1 stability: the GPU backend holds 4GB of GL mtrack → causes the IME process to be killed.
    // CPU as the default (at E2B size the CPU is fast enough too). The GPU option goes to a V2 user setting.
    private var currentBackend: Backend = Backend.CPU()
    private var modelPath: String? = null
    private var maxTokens: Int = 2048
    private var lastTopK: Int = 40
    private var lastTopP: Double = 0.95
    private var lastTemperature: Double = 0.7
    private var isBusy = false

    init {
        methodChannel.setMethodCallHandler(this)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }
                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initialize" -> {
                val modelPath = call.argument<String>("modelPath") ?: run {
                    result.error("MISSING_ARG", "modelPath required", null)
                    return
                }
                val maxTokens = call.argument<Int>("maxTokens") ?: 2048
                val topK = call.argument<Int>("topK") ?: 40
                val topP = call.argument<Double>("topP") ?: 0.95
                val temperature = call.argument<Double>("temperature") ?: 0.7
                initialize(modelPath, maxTokens, topK, topP, temperature, result)
            }
            "sendMessage" -> {
                val text = call.argument<String>("text") ?: run {
                    result.error("MISSING_ARG", "text required", null)
                    return
                }
                sendMessage(text, result)
            }
            "resetConversation" -> {
                val topK = call.argument<Int>("topK") ?: 40
                val topP = call.argument<Double>("topP") ?: 0.95
                val temperature = call.argument<Double>("temperature") ?: 0.7
                resetConversation(topK, topP, temperature, result)
            }
            "stopResponse" -> {
                conversation?.cancelProcess()
                result.success(null)
            }
            "dispose" -> {
                dispose()
                result.success(null)
            }
            "isInitialized" -> {
                result.success(engine != null && conversation != null)
            }
            else -> result.notImplemented()
        }
    }

    private fun initialize(
        modelPath: String,
        maxTokens: Int,
        topK: Int,
        topP: Double,
        temperature: Double,
        result: MethodChannel.Result
    ) {
        Thread {
            try {
                Log.d(TAG, "Initializing engine: $modelPath")
                this.modelPath = modelPath
                this.maxTokens = maxTokens
                this.lastTopK = topK
                this.lastTopP = topP
                this.lastTemperature = temperature

                // Clean up the existing resources
                dispose()

                // V1 stability default: CPU backend.
                // The GPU backend holds 4GB of GL mtrack → system memory pressure →
                // the Android Low Memory Killer kills the IME (keyboard) process →
                // the user cannot type. The CPU backend uses only ~1GB of native heap.
                val selectedBackend: Backend = Backend.CPU()
                val cpuConfig = EngineConfig(
                    modelPath = modelPath,
                    backend = selectedBackend,
                    maxNumTokens = maxTokens,
                )
                val newEngine = Engine(cpuConfig)
                newEngine.initialize()
                currentBackend = selectedBackend
                Log.d(TAG, "CPU backend initialized (V1 stability default)")

                val conv = newEngine.createConversation(
                    ConversationConfig(
                        samplerConfig = SamplerConfig(
                            topK = topK,
                            topP = topP,
                            temperature = temperature,
                        )
                    )
                )

                engine = newEngine
                conversation = conv

                Log.d(TAG, "Engine + conversation ready (backend: $selectedBackend)")
                mainHandler.post { result.success(true) }
            } catch (e: Exception) {
                Log.e(TAG, "Initialize failed", e)
                mainHandler.post { result.error("INIT_FAILED", e.message, null) }
            }
        }.start()
    }

    private fun sendMessage(text: String, result: MethodChannel.Result) {
        val conv = conversation
        if (conv == null) {
            result.error("NOT_INITIALIZED", "Call initialize first", null)
            return
        }
        if (isBusy) {
            result.error("BUSY", "Inference in progress", null)
            return
        }

        isBusy = true
        val fullResponse = StringBuilder()

        conv.sendMessageAsync(
            Contents.of(listOf(Content.Text(text))),
            object : MessageCallback {
                override fun onMessage(message: Message) {
                    val token = message.toString()
                    fullResponse.append(token)
                    mainHandler.post {
                        eventSink?.success(mapOf(
                            "type" to "token",
                            "data" to fullResponse.toString()
                        ))
                    }
                }

                override fun onDone() {
                    isBusy = false
                    mainHandler.post {
                        eventSink?.success(mapOf(
                            "type" to "done",
                            "data" to fullResponse.toString()
                        ))
                        result.success(fullResponse.toString())
                    }
                }

                override fun onError(throwable: Throwable) {
                    isBusy = false
                    if (throwable is CancellationException) {
                        Log.i(TAG, "Inference cancelled")
                        mainHandler.post { result.success(fullResponse.toString()) }
                    } else {
                        Log.e(TAG, "Inference error", throwable)
                        mainHandler.post { result.error("INFERENCE_ERROR", throwable.message, null) }
                    }
                }
            },
            emptyMap()
        )
    }

    private fun resetConversation(topK: Int, topP: Double, temperature: Double, result: MethodChannel.Result) {
        try {
            conversation?.close()
            val conv = engine?.createConversation(
                ConversationConfig(
                    samplerConfig = SamplerConfig(
                        topK = topK,
                        topP = topP,
                        temperature = temperature,
                    )
                )
            )
            conversation = conv
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "Reset failed", e)
            result.error("RESET_FAILED", e.message, null)
        }
    }

    private fun dispose() {
        try { conversation?.close() } catch (_: Exception) {}
        try { engine?.close() } catch (_: Exception) {}
        conversation = null
        engine = null
        isBusy = false
    }
}
