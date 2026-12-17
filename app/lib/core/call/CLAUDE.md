# VoIP 음성 통화 — Claude 가이드

본 문서는 SnowChat의 VoIP 음성 통화 구현(Phase 8.2)에 대한 **AI 코딩 보조 규칙**을 정의한다.

## 0. 종속 관계

본 문서는 **프로젝트 루트 `CLAUDE.md`에 종속**된다. 다음 우선순위로 적용:

1. 프로젝트 루트 `CLAUDE.md` (전체 정책)
2. **본 문서** (`app/lib/core/call/CLAUDE.md` — VoIP 특화 규칙)
3. `Documentation/CONVENTION.md` (코드 스타일)
4. `Documentation/Dev-plan2/Phase8.2-VoIP-Voice-Call.md` (구현 사양)

루트 `CLAUDE.md`의 모든 규칙(파일 헤더, Zero-Knowledge, 하드코딩 금지, TODO 관리 등)이 그대로 적용되며, 본 문서는 VoIP 영역에 **추가로 강화된 규칙**을 정의한다.

---

## 1. VoIP 아키텍처 개요

```
┌─────────────────────────────────────────────────────────┐
│  Caller (A)                  Callee (B)                  │
│  ┌────────────┐              ┌────────────┐              │
│  │ flutter_   │  ←──P2P──→  │ flutter_   │              │
│  │ webrtc     │  Audio (SRTP) │ webrtc     │              │
│  └────┬───────┘              └────┬───────┘              │
│       │ Signaling (E2EE 봉투)     │ Signaling             │
│       └──────────┬───────────┬────┘                       │
│                  │           │                            │
│            ┌─────┴───────────┴─────┐                      │
│            │   SnowChat Server     │                      │
│            │   (Socket.IO relay)   │                      │
│            │   Zero-Knowledge:     │                      │
│            │   봉투 내용 미인지    │                      │
│            └───────────────────────┘                      │
│                                                           │
│  STUN/TURN: Cloudflare Realtime TURN (managed default)   │
│         or a self-run coturn (TURN_PROVIDER=self)        │
└─────────────────────────────────────────────────────────┘
```

### 1.1 핵심 구성 요소

| 컴포넌트 | 위치 | 역할 |
|----------|------|------|
| `CallService` | `core/call/call_service.dart` | WebRTC PeerConnection 관리 |
| `CallSignaling` | `core/call/call_signaling.dart` | 시그널링 페이로드 **Sealed Sender 봉투** (24.2, 5차 보강) |
| `CallKitManager` | `core/call/callkit_manager.dart` | iOS CallKit + Android ConnectionService |
| `TurnCredentialManager` | `core/call/turn_credential_manager.dart` | TURN REST API 자격증명 캐싱 |
| `CallNotifier` | `features/call/providers/call_provider.dart` | 통화 상태 머신 (Riverpod) |
| `*CallScreen` | `features/call/screens/` | 발신/수신/통화중 UI |

---

## 2. 절대 금지 사항 (정책 23절: Zero-Trace)

다음 코드는 **PR 단계에서 차단**된다. 작성 시도 자체를 금지한다.

### 2.1 통화 기록 저장 금지

```dart
// ❌ 절대 금지 — drift 테이블 생성 금지
class CallLogs extends Table { ... }

// ❌ 절대 금지 — secure_storage에 통화 정보 저장 금지
await _secureStorage.write('call_history', ...);

// ❌ 절대 금지 — SharedPreferences에 통화 정보 저장 금지
await prefs.setString('last_call_id', ...);

// ❌ 절대 금지 — 메모리 캐시 필드 금지
class CallNotifier {
  CallState? _lastCall; // ❌ 종료된 통화를 보관하면 안 됨
  List<CallLog> _history = []; // ❌
}
```

### 2.2 부재중 통화 — 제한적 알림 정책 (V1.0.1, 2026-04-20)

**원칙**: 부재중 통화 정보를 **영속** 저장하지 않는다. 단 콜백을 위한 최소한의 hint 는 다음 두 가지 형태로만 허용 — 둘 다 5분 시한 (auto-expire).

#### 허용 패턴

1. **시스템 알림** (5분 후 auto-dismiss):

```dart
await flutterLocalNotificationsPlugin.show(
  DateTime.now().millisecondsSinceEpoch ~/ 1000,
  callerName,
  'Missed call',
  NotificationDetails(
    android: AndroidNotificationDetails(
      'missed_call_channel', 'Missed Calls',
      timeoutAfter: 5 * 60 * 1000, autoCancel: true,
    ),
  ),
);
```

2. **수신자 측 1:1 채팅방 system 메시지** (V1.0.1 추가):

   - 위치: 발신자와의 1:1 `LocalMessages` (`type='system'`, `eventType='missed_voice_call'`)
   - 본문: `"Missed voice call from {callerName} · HH:MM"`
   - **카운트다운 표시**: `"Auto-deletes in mm:ss"` 작은 라벨 (5분에서 매 초 감소)
   - TTL: **300초 강제** (대화방 disappearing 설정 무시)
   - 발신자 측: 무처리 (OutgoingCallScreen 의 "No answer" 표시로 충분)
   - **조건**: `prevStatus == incoming && endedReason != 'declined'` (incoming 상태에서 본인 명시 거절 외 모든 종료 = missed)
     - `timeout` (ConnectionService 60s ringer 자동 종료)
     - `ended` (발신자가 60s 안에 끊음 — 가장 흔한 패턴)
     - `busy` / `failed` / `offline` 등 시스템 사유
     - `declined` (본인이 거절 누름) → 메시지 X (인지)
   - 60s 레이트 제한: 동일 peer 60s 내 중복 차단 (in-memory `Map<String, DateTime>`, 영속 X)
   - 기존 `system_message_bubble` 인프라 재사용 — `_MissedCallBubble` private StatefulWidget (Timer 1s, mounted 시 dispose cancel)
   - 5분 후 expire timer (`expiring_message_manager`) 가 drift row 자동 삭제 → 영속 X

#### 여전히 금지

```dart
class MissedCalls extends Table {}  // ❌ 새 테이블
class CallLogs extends Table {}     // ❌ 통화 기록
final missedCount = ...;            // ❌ 카운터
state.missedCalls.add(...);         // ❌ 메모리 list
```

#### 정책 정신

5분 한도 = "콜백 hint" 의 최소 시간. 영구 저장 X → Zero-Trace 유지.

### 2.3 통화 녹음 관련 코드 금지

```dart
// ❌ 절대 금지 — 녹음 API
import 'package:record/record.dart';        // ❌ 패키지 import 금지
final recorder = AudioRecorder();           // ❌
MediaRecorder recorder;                     // ❌

// ❌ 절대 금지 — 녹음 권한 요청
await Permission.audio.request();           // ❌ (음성 녹음 컨텍스트)

// ❌ 절대 금지 — 통화 중 오디오 stream 캡처
_localStream.getAudioTracks().first.captureFrame(...); // ❌
```

### 2.4 시스템 통화 앱 통합 금지 (iOS Phone / Android Telecom DB)

```swift
// iOS — ❌ 절대 금지
let config = CXProviderConfiguration()
config.includesCallsInRecents = true  // ❌ 반드시 false

// ✓ 필수
config.includesCallsInRecents = false  // 정책 강제
```

```kotlin
// Android — ❌ 절대 금지 (ManagedConnectionService)
// PhoneAccount.CAPABILITY_CALL_PROVIDER 사용 시 시스템 통화 기록에 추가됨

// ✓ 필수 — Self-Managed 모드
PhoneAccount.builder(handle, "SnowChat")
  .setCapabilities(PhoneAccount.CAPABILITY_SELF_MANAGED)
  .build()
```

### 2.5 서버 메타데이터 저장 금지

```typescript
// ❌ 절대 금지 — server/src/handlers/callHandler.ts
socket.on('call_invite', async (payload) => {
  // ❌ DB 저장 금지
  await prisma.callLog.create({ ... });
  
  // ❌ 통화 메타데이터 로그 금지
  logger.info('Call from X to Y', { caller, callee });
  
  // ❌ 메트릭 카운터에 사용자 ID 포함 금지
  metrics.increment('calls.total', { caller, callee });
  
  // ❌ Redis에 통화 정보 저장 금지
  await redis.set(`call:${callId}`, JSON.stringify(payload));
});

// ✓ 허용 — 메모리 only relay
socket.on('call_invite', async (payload) => {
  await relay(io, payload.recipientSnowchatId, 'call_invite', payload);
  // 함수 종료 → payload 변수 GC 대상
});
```

### 2.6 푸시 페이로드 메타데이터 노출 금지

```typescript
// ❌ 절대 금지 — APNs/FCM payload에 평문 메타데이터
await apnsProvider.send({
  payload: {
    callerSnowchatId: 'snow...',  // ❌ 평문 노출
    callerDisplayName: 'Alice',   // ❌ 평문 노출
    callId: '...',                // ❌ 평문 노출
  },
}, voipPushToken);

// ✓ 필수 — nonce only
await apnsProvider.send({
  payload: {
    type: 'incoming_call',
    nonce: generateNonce(),       // 평문 메타데이터 0
  },
}, voipPushToken);
// 클라이언트는 nonce로 SnowChat 서버에 1:1 E2EE 메시지 fetch
```

### 2.6.1 FCM Voice Push (Android) — Phase I, 2026-04-21

Phase 8.2 §25의 FCM Voice Push 경로도 §2.6 규칙을 그대로 따른다. 추가 강화 조항:

```typescript
// ❌ 절대 금지 — FCM payload에 notification 필드 사용
await messaging.send({
  token,
  data: { type: 'incoming_call', nonce },
  notification: { title: '...', body: '...' },  // ❌ data-only 위반
  // Android가 system tray만 띄우고 Dart onBackgroundMessage 미실행.
  // 설사 notification UX를 원해도 VoIP 경로에선 금지 — CallKit이 UI 제공.
});

// ❌ 절대 금지 — VoIP payload에 callerName/callerSnowchatId 포함
data: {
  type: 'incoming_call',
  nonce,
  callerName: 'Alice',           // ❌ 평문 노출
  callerSnowchatId: 'snow...',   // ❌ 평문 노출
}

// ✓ 필수 — nonce + expiresAt 만
data: {
  type: 'incoming_call',
  nonce,                           // random UUID, Redis key
  expiresAt: String(Date.now() + 60_000),
}
```

**Android CallKit 표시 정책** (§25.3 사용자 확정, Signal 패턴):

```dart
// ❌ 절대 금지 — FCM 경로 CallKit 표시에 실제 발신자 이름
await FlutterCallkitIncoming.showCallkitIncoming(CallKitParams(
  nameCaller: callerName,        // ❌ 평문 노출 경로 — 백그라운드 isolate 단계
  handle: callerSnowchatId,      // ❌
));

// ✓ 필수 — 익명 표시 (메인 isolate가 초대를 복호한 뒤에만 이름을 붙일 수 있다 — 아래)
await FlutterCallkitIncoming.showCallkitIncoming(CallKitParams(
  id: nonce,
  nameCaller: 'SnowChat Call',   // 익명 (Signal 패턴) — kAnonymousCallName
  handle: '',                    // ID/전화번호 노출 0
));
```

**시스템 통화 화면의 이름 — 설정 "Show caller name on calls" (2026-11-23 오너 결정, 기본 켜짐)**:

- **처음 띄울 때는 모든 경로가 익명**이다: iOS PushKit 보고(`VoipPushBridge.swift`), Android FCM 백그라운드 isolate(`voip_push_handler.dart`), 메인 isolate의 `CallKitManager.showIncoming(callId)`(이름 인자가 아예 없다). 플러그인은 띄울 때의 파라미터를 Android `SharedPreferences`(ACTIVE_CALLS)에 저장하므로 이름은 여기에 절대 넣지 않는다.
- **켜짐**: 메인 isolate가 call_invite를 복호하면 `CallNotifier._labelSystemCallWindow`가 그 통화의 모든 창(PushKit nonce, FCM/소켓 callId)에 `CallKitManager.updateCallerName(callId, name)`으로 이름을 붙인다. 이름은 이 기기가 아는 이름(`CallNotifier.deviceCallerName` — 연락처 → 이름 증명서 캐시, 없으면 앱 안 화면과 같은 짧은 snowId)이며 거는 쪽이나 서버가 보낸 값이 아니다. 울리는 중에도, 받은 뒤 통화 중에도 바뀐다.
  - iOS: `CXCallUpdate`에 `localizedCallerName`만 — `remoteHandle`은 건드리지 않아 보고 때의 generic/빈 값이 남는다. UUID 모양이 아닌 id, 이 provider가 갖고 있지 않은 통화는 무시.
  - Android: self-managed Telecom `Connection.setCallerDisplayName`, 수신·통화 중 알림, 전체 화면 수신 화면. 이름은 플러그인 **메모리에만**(`CallerDisplayNames`) — 저장된 통화 목록에도 Telecom extras에도 들어가지 않고, 통화가 끝나면(end/decline/timeout, `endCall`/`endAllCalls`) 지운다.
- **꺼짐**: 어떤 시스템 통화 화면도 "SnowChat Call"만 보인다(전엔 Android 메인 isolate 경로가 이름을 보였다). iOS 발신 창도 마찬가지. 앱 안 화면(Incoming/ActiveCallScreen)은 설정과 무관하게 이름을 보인다.
- **안전번호 (2026-12-06, 오너 결정 A, iOS만)**: 잠긴 아이폰은 CallKit 화면만 보이므로, 안전번호가 계산되면(`CallService.sasEvents`) 그 통화의 CallKit 창 이름 줄을 `"4781 · 이름"`(이름 설정 꺼짐: `"SnowChat Call · 4781"`)으로 바꾼다(`CallNotifier.systemCallLabel`). 안전번호는 사람을 특정하지 않는 값(소리 내어 맞춰 보는 값)이라 이름 설정과 무관하다. 줄은 바뀔 때만 보낸다(창마다 마지막 줄을 기억). Android는 통화 중 앱 화면이 잠금 위에 올라와 안전번호를 보이므로 시스템 UI는 이름만.
- **조직이 확인하지 않은 계정 (2026-12-09, 오너 결정, 조직 빌드의 ORG_UNPROVEN_POLICY warn만)**: 시스템 통화 화면의 이름 줄 앞에 `⚠ Unconfirmed`(`kUnconfirmedCallMark`)를 울릴 때부터 붙인다 — `"⚠ Unconfirmed · 이름"`, 이름 설정 꺼짐이면 `"SnowChat Call · ⚠ Unconfirmed"`, 안전번호가 붙으면(iOS) `"4781 · ⚠ Unconfirmed · 이름"` / `"SnowChat Call · 4781 · ⚠ Unconfirmed"`(`CallNotifier.systemCallLabel(unconfirmed:)`). 판정은 초대에 실린 조직 증명을 먼저 처리한 뒤(`OrgProofService`, 설계 2026-12-08 §6.4). 안전번호처럼 사람을 특정하지 않으므로 이름 설정과 무관하다. 이름과 같은 한계 — 메인 isolate가 초대를 복호하기 전에는 익명 줄 그대로다. block 정책에서는 그런 통화가 울리지 않는다.
- **울리는 동안 초대 읽기 (I-1, 2026-12-13, 오너 결정)**: 초대를 아직 읽지 않은 창이 울리고 있으면, 메인 isolate가 받기를 기다리지 않고 그 창의 대기 목록을 가져와(`GET /calls/pending`) 읽는다. 그러면 통화가 `incoming`이 되고, 위 규칙대로 창에 이름·안전번호가 붙는다(`CallNotifier._maybePrefetch`).
  - 조건: 창이 울리는 중(받지 않음)이고, 앱이 닫은 창이 아니며, 이 기기에 다른 통화가 없다. 메인 isolate의 sealed sender가 준비돼 있어야 하고, **소켓이 연결돼 있어야 한다**. 서버 목록을 가져간 뒤의 신호는 소켓으로 오기 때문이다.
  - 계기: 창이 뜸(`incomingShown`), 소켓 (재)연결, notifier 생성, 앱 복귀.
  - 가져오기는 창마다 한 번(`_take`)이다. 미리 가져오기, 받기, 거절이 같은 결과를 기다린다. 응답 전에 실패한 가져오기만 다시 묻는다.
  - 백그라운드 isolate는 여전히 복호하지 않는다. 그래서 Android에서 앱 프로세스가 죽어 있으면 이름은 받은 뒤에야 붙는다(BFU, 패스코드 전도 같다).
  - 백그라운드에서 다시 연결되는 소켓은 연결 즉시 `app_state=background`를 보낸다(`SocketManager` onConnect). 서버는 소켓이 끊기면 그 기록을 지우기 때문이다. 보내지 않으면 가져간 뒤 거는 쪽의 end가 소켓 중계로만 간다.
  - 서버(S-1): 가져간 통화는 봉투 없는 표시로 원래 60초 끝까지 남는다. 그래서 그 뒤 거는 쪽의 `end`도 Android 취소 푸시를 받는다.
  - 설계 `Documentation/TO-DO/2026-12-13-i1-ringing-caller-name-design.md`.
- **시스템 창의 받기는 모두 "Require PIN for calls"(SC-37)를 따른다 (I-1, 2026-12-13)**: `CallNotifier._acceptWhenUnlocked` / `CallAcceptGate`. 전에는 다시 시작한 받기에만 있었다. 그래서 초대를 이미 읽은 통화(소켓으로 온 초대 포함)는 잠금 화면에서 패스코드 없이 받아졌다.
- **울림 시간 초과의 call_end는 보증한 계정에만 보낸다 (D-3, 2026-12-13)**: `CallService.declineCall(reason: 'timeout')`. 초대를 읽기 전(`declinePendingVoipCall`)과 같은 규칙이다(SC-43). 부재중 줄 규칙은 바뀌지 않는다.
- 설정 값을 읽을 수 없으면(부팅 후 첫 잠금 해제 전) 꺼짐으로 다룬다(`SettingsNotifier.callShowCallerNameForCall`). 콜드 스타트에서 저장값을 읽기 전의 기본값(켜짐)이 저장된 "꺼짐"을 대신하지 않도록 저장값을 기다린다.
- 이름·id는 로그에 남기지 않는다(네이티브 포함).

**Redis pending envelope 가드** (서버 측):

```typescript
// ✓ 필수 — TTL 60s + fetch 후 즉시 DEL
await redis.setex(`voip:pending:${nonce}`, 60, envelope);
// ...fetch 시
const env = await redis.get(key);
await redis.del(key);  // 1회성 보장 — persist 0
```

**대기 봉투의 범위와 한도 (SC-52·SC-54, 2026-12-07; SC-53부터 서버 프로세스 메모리, Redis 없음)**: 대기 통화는 초대한 때부터 60초 뒤에 사라진다. 덧붙임은 수명을 늘리지 않는다. 자리는 (받는 사람, 거는 사람)마다 하나다(둘 다 HMAC 태그). callId 별칭은 받는 사람 범위 안에 있고, 먼저 만든 거는 사람이 갖는다. 대기 바이트는 프로세스 메모리 장부가 센다(`services/callPendingLedger.ts`): 거는 계정마다 동시 256 KiB, 하루 8 MiB, 전체 64 MiB. 받는 쪽이 가져가면 바로 돌려받는다. 한도에 걸리거나 callId를 다른 거는 사람이 쥐고 있으면, 그 초대는 대기 목록도 푸시도 만들지 않는다(소켓 중계는 그대로). 재시작하면 대기 통화는 모두 사라진다. 아래 Redis 예시 코드는 Phase I 당시의 기록이다. 설계: `Documentation/TO-DO/2026-12-07-sc52-sc54-call-pending-design.md`.

**iOS 분기 차단**: ~~Phase I 시점 iOS는 Apple Dev cert 미확보 → `osType === 'android'` 필터로 발송 0~~ → **2026-04-28 Apple Dev cert 확보 후 해제**. iOS PushKit + APNs(`ApnsService.ts`) 통합 완료. 상세 Phase 8.2 §25.7 + §28 (Phase E-2 hardening). `Documentation/TO-DO/ios-voip-push.md`는 archive 처리됨.

### 2.6.2 FCM data callId echo — Telecom dual-Connection zombie 차단 (Z-fix, 2026-05-05)

**예외 조항**: FCM voip data payload 에 envelope 의 `callId` 를 echo 하는 것을 **허용**한다. §2.6.1 의 "callId 평문 노출 금지" 와 충돌하는 것처럼 보이지만, 다음 근거로 무해:

1. 서버는 이미 `sealed_call_signaling` socket 메시지의 plaintext metadata 필드로 `callId` 를 들고 있음 (`call_signaling.dart:192-199`, v208 push gating 용).
2. `callId` 는 caller-side random UUID 로, recipient identity 와 무관 (per-call 일회성). nonce 와 동일 threat class.
3. 서버는 callId 를 DB/log/metric 에 영속화하지 않음 — relay metadata 로만 사용 (Zero-Trace §2.5 그대로 유지).

**필요성**: BG isolate (FCM path) 와 main isolate (socket call_invite path) 가 같은 통화에 대해 `showCallkitIncoming` 을 두 번 호출 — 각자 독립 UUID 사용 시 Telecom 에 별개 Connection 2개 등록됨. endCall 은 그 중 하나만 종료시켜 다른 하나가 좀비화 (Galaxy logcat 2026-05-05 21:04:47 TC@222 ON_HOLD 7분 잔존 사례). 같은 callId 통일 시 fork 의 `CallkitIncomingBroadcastReceiver.kt:116-119` dedup gate 가 두 번째 등록을 silent skip → 단일 Connection 보장.

```typescript
// ✓ 허용 — Z-fix 이후 (2026-05-05)
data: {
  type: 'incoming_call',
  nonce,                           // Redis pending key (server-allocated)
  callId,                          // envelope callId (caller-allocated, single source)
  expiresAt: String(Date.now() + 60_000),
}
```

```dart
// ✓ 허용 — BG isolate 가 callId 우선 사용
final unifiedId = (data['callId'] as String?) ?? data['nonce'] as String;
await FlutterCallkitIncoming.showCallkitIncoming(
  CallKitParams(id: unifiedId, ...),
);
```

**여전히 금지** (§2.6.1 그대로):
- `callerName` / `callerDisplayName` / `callerSnowchatId` — recipient identity 노출
- `notification` 필드 — data-only 강제

### 2.7 Ringtone / Ringback 재생 시 audio session 필수 (Phase E-2, 2026-04-29)

ringtone 또는 ringback 재생은 **반드시 `_configureAudioSession()` (audio_session 패키지, voiceChat mode) 통과 후** 수행해야 한다. iOS는 정의되지 않은 session category에서 audioplayers 재생 시 silenced — foreground 무음 회귀 발생 (Phase 8.2 §27 12차 식별).

```dart
// ❌ 금지 — call_service.dart 278-281의 변경 전 패턴
if (Platform.isIOS) unawaited(_startRingtone());

// ✓ 필수 — audio session configure 선행
if (Platform.isIOS) {
  await _configureAudioSession();   // playAndRecord + voiceChat 명시
  unawaited(_startRingtone());
}
```

**추가 가드**: `_startRingtone` 내부에서 idempotent하게 `AudioSession.instance.setActive(true)` 호출. iOS silent switch 한계 인정 — `playback` 카테고리는 silent switch가 mute하므로 `playAndRecord` 유지 필수. 상세 Phase 8.2 §26.5 강화안.

**WebRTC takeover**: `_pc!.onIceConnectionState`에서 `Connected/Completed` 진입 직후 `_stopRingback()` + `_stopRingtone()` 동기 호출 (call_service.dart 611-613 패턴).

---

## 3. 시그널링 페이로드 E2EE — Sealed Sender 기반 (24.2절, 5차 보강) — 필수

### 3.1 원칙

**모든 시그널링 메시지는 Sealed Sender 봉투로 감싸서 전송**한다. 내부는 Phase 5 Double Ratchet으로 암호화되고, 외부는 Phase 10.1 Sealed Sender로 한 번 더 래핑된다. 서버는 봉투(envelope)를 불투명한 base64 문자열로 취급하며, **SDP/ICE 후보 내용은 물론 발신자 ID조차 보지 못한다**.

메시징의 `sendSealedMessage()` 패턴과 동일 구조. Signal 메신저가 VoIP 시그널링을 일반 메시지 채널로 전송하여 Sealed Sender 혜택을 자동 수용하는 것과 동일 철학.

### 3.2 발신 패턴

```dart
// ❌ 나쁜 예 1 — 평문 전송 (서버가 SDP를 봄)
_socketManager.emit('rtc_offer', {
  'recipientSnowchatId': recipientId,
  'sdp': offer.sdp,  // ❌ 평문!
});

// ❌ 나쁜 예 2 — E2EE 봉투만 (서버가 발신자 ID를 봄) — 5차 보강 이전 구설계
await _callSignaling.sendEncryptedSignaling(...);  // ❌ 폐기됨

// ✓ 좋은 예 — Sealed Sender 봉투
await _callSignaling.sendSealedSignaling(
  recipientId: recipientId,
  eventType: 'rtc_offer',
  innerPayload: {
    'callId': callId,
    'sdp': finalSdp,
    // SC-10 (2026-11-22): the SDP's DTLS fingerprint signed for this call — §4.1
    ..._fingerprintSignatureField(finalSdp),   // {'fpSig': base64}
  },
);
```

### 3.3 모든 통화 이벤트에 적용

다음 이벤트는 **반드시** Sealed Sender 봉투를 거쳐야 한다:

- `call_invite` — 통화 초대
- `call_answer` — 수락
- `call_end` — 종료
- `rtc_offer` — SDP offer
- `rtc_answer` — SDP answer
- `retry_receipt` — 복호 실패한 봉투의 재전송 요청(아는 상대에게만, §3.3.1)
- `ice_candidate` — 통화 중 새로 모인 경로(2026-12-17, §9.5). 양쪽이 offer·answer에 `iceTrickle: 1`을 실었을 때만 보낸다. 묶인 상대의, 지금 통화의 것만 받는다.

(처음 SDP와 재시작 SDP의 경로는 지금처럼 SDP에 담는다. `ice_candidate`는 그 라운드가 끝난 뒤 모인 경로만 나른다. `call_busy`·`call_ringing`은 없다 — "통화 중"은 `call_end` reason `busy`.)

### 3.3.1 신호는 통화 상대에게 묶인다 (SC-36·SC-51·SC-43, 2026-12-01)

- **묶임**: 거는 쪽은 `startCall`, 받는 쪽은 초대(`call_invite`)가 `CallService._remoteSnowchatId`를 정한다. 묶인 동안 다른 계정의 신호는 버린다(상태 변화·종료·응답 없음). 다른 계정의 초대만 busy 경로 — busy `call_end`는 아는 상대(vouch한 계정 또는 지금 통화의 상대)에게만.
- **거는 쪽은 어떤 offer도 적용하지 않는다**(재시작 표시가 있든 없든). answer는 묶인 상대에게만 보낸다. 지문 서명은 묶인 상대의 키로, 첫 검증 때 고정해 통화 끝까지 쓴다(엄격한 Ed25519).
- **묶이지 않은 동안**: `rtc_offer`는 보낸 사람별 버퍼(4명, 사람마다 최신 1개, 60초; vouch하지 않은 사람의 칸부터 버림), 초대로 묶이면 그 사람 칸만 남는다. `call_end`는 **좁힌 Fix B** — 플러그인의 창 목록(`CallKitManager.systemCallWindows`: Android는 창 id = callId, iOS는 PushKit nonce → callId를 `VoipPushBridge`가 프로세스 메모리에 쥠)에서 그 callId의 창만 닫는다. `_cleanup`·상태 변화·버퍼 정리 없음. 부재중 행은 창이 맞았거나 보낸 사람을 vouch했을 때.
- 원격 이벤트는 한 번에 하나씩, 도착 순서로 처리한다(`remoteEventsSettled`).
- **앱이 닫은 창은 거절이 아니다**: `CallNotifier._closeSystemWindow`로 닫은 창의 ENDED·DECLINE 이벤트는 버린다. 사용자가 누른 거절만 `call_end(declined)`, 울림 시한 종료는 vouch한 상대에게만. 포크 iOS `endCall`은 넘겨받은 id의 통화만(모르는 id는 no-op), Android `endCall`·`endAllCalls`는 ENDED.
- **복호 실패 복구**: `SignalSessionManager.recoverAfterFailedDecrypt(knownPeer: CallService.isCallPeer)` — 아는 상대에게만, 쿨다운·기기 전체 분당 6번, 리셋이 실제로 돌았을 때만 `retry_receipt`. 최근 끝난 callId의 초대에 대한 `call_end`도 vouch한 상대에게만.
- 설계: `Documentation/TO-DO/2026-11-30-audit-1130-fixes-design.md` §1.1·§2.5.

### 3.3.2 연결이 없을 때의 신호 (2026-12-15)

PushKit으로 깨어난 아이폰은 그제야 죽은 소켓을 알아차린다. 다시 연결하기까지 5초 동안 받으면 `call_answer`·`rtc_answer`가 `NOT_CONNECTED`로 버려졌고, 거는 쪽은 30초 동안 울렸다. 그래서 다음과 같이 바꿨다.

- **소켓**(`SocketManager`):
  - 망이 끊긴 경우(`transport close`·`transport error`·`ping timeout`)는 첫 재시도만 0~500 ms에 바로 한다. 서버가 끊은 경우는 5초부터, 앱이 끊은 경우는 재시도하지 않는다. 회차는 연결이 30초 유지된 뒤에만 초기화한다.
  - 핸드셰이크가 진행 중이면 어떤 경로도 새로 시작하지 않는다.
  - `connectNow`·`reconnectNow`(살아 있는 척하는 소켓을 버림)·`waitConnected`를 둔다.
  - 수신 창이 뜨면 바로 연결한다(`CallNotifier._onWindowShown`).
- **신호**(`CallSignaling.sendSealedSignaling`):
  - **봉인 전에** 연결을 기다린다. 끝내 못 보낸 신호에 래칫이 움직이지 않는다.
  - 받는 사람마다 한 줄로, 요청한 순서대로 나간다.
  - `cancel`(통화가 사라짐)이면 `SendResult.gone()`이다. 대기는 `waitUntil`이나 `connectWait`에서 끝난다.
  - `call_answer`·`rtc_offer`·`rtc_answer`는 ack가 없거나(소켓을 먼저 버림) 봉인 뒤 끊겼을 때 **같은 봉투**를 한 번 더 보낸다. 받는 쪽은 중복을 버린다.
  - `call_invite`·`call_end`는 두 번 보내지 않는다. 초대는 창이 두 번 뜨고, end는 새 통화의 Android 취소 푸시에 닿을 수 있다.
- **통화**(`CallService`):
  - 통화마다 `_callGone`(정리 때 완료)과 `callSignalWindow` 20초(받기·초대부터, 신호마다가 아님)를 둔다. 재시작 신호와 `call_end`는 `lateSignalWait` 10초다.
  - `call_end`는 그 통화의 정리로 취소되지 않는다.
  - 받기는 보내기 전에 `connecting`이 되고, 한 번만 돈다(`_accepting`).
  - `call_answer`의 실패로는 끝내지 않는다. 첫 `rtc_answer`를 못 보내면 `failed`로 끝내고 상대에게 알린다. 재시작 응답 실패는 §9.5에 맡긴다.
  - 나가지 못한 초대(연결 없음·서버 거절) 뒤에는 `call_end`가 없다. ack 없는 초대 뒤에는 있다.
  - `rtc_answer`와 retry_receipt 재전송은 원격 이벤트 큐를 붙잡지 않는다. 거절은 `call_end`를 기다리지 않는다.
  - 모든 await 뒤에서 같은 통화인지 확인한다(`_ensureSameCall`).
- 설계: `Documentation/TO-DO/2026-12-15-call-signal-offline-send-design.md`. 시험: `socket_manager_reconnect_test.dart`, `call_signaling_ack_test.dart`, `call_signal_wait_test.dart`.

서버 측 단일 이벤트 `sealed_call_signaling`만 존재하며, 이벤트 타입은 봉투 내부. 평문으로 전달되는 것은 **수신자 ID (`recipientSnowchatId`)** 와 **봉인한 수신자 신원 키(`recipientIdentityKey`, 2026-12-11 QA-13)** — 둘 다 받는 쪽에 대한 것이고 서버가 이미 아는 값이다(신원 키는 `/keys/identity`로 공개). 거는 쪽에 대한 것은 없다.

**받는 쪽 키가 바뀐 신호 (QA-13, 2026-12-11)**: 받는 쪽이 복구 문구로 새 기기에 복원하면 기기 신원 키가 바뀐다. 옛 키로 봉인한 신호는 열 수 없고 보낸 사람도 알 수 없어 조용히 사라진다(초대면 아무것도 울리지 않는다). 서버는 `recipientIdentityKey`가 받는 계정 기기 키 중 하나가 아니면 `RECIPIENT_KEY_CHANGED`로 답하고 중계·푸시·대기 저장을 하지 않는다(필드가 없는 옛 앱은 확인 안 함). `CallSignaling.sendSealedSignaling`은 그 답에 `ensureFreshSession`으로 키를 다시 찾고 **한 번 더** 보낸다 — 거절된 초대는 중계되지 않았으므로 두 번 울리지 않는다. 키 확인은 차단·접속 여부와 무관해서 W-14(ack가 받는 쪽 상태를 말하지 않음)를 깨지 않는다. 설계: `Documentation/TO-DO/2026-12-11-qa-high-fixes.md`.

### 3.4 봉투 형식

```dart
// 최내부 (Sealed Sender + Double Ratchet 둘 다 통과)
{
  'type': 'rtc_offer',
  'data': { /* SDP, fingerprint, signature 등 */ },
  'timestamp': '2026-04-17T12:34:56Z',
}

// 중간층 — Double Ratchet 암호문 (Sealed Sender 봉투 안)
{
  'drCiphertext': <bytes>,
  'drMessageType': 1,  // 1=normal, 2=prekey
}

// 최외부 — 서버가 보는 부분
{
  'recipientSnowchatId': 'snow...',      // ✓ 평문 (라우팅 필수)
  'envelope': 'base64-sealed-ciphertext', // ✓ Sealed Sender 봉투
  'recipientIdentityKey': 'base64 32B',   // ✓ 봉인한 받는 쪽 신원 키 (QA-13 — 공개 키, 서버가 이미 앎)
  // ❌ senderSnowchatId 없음 — Sealed Sender가 내부에 은폐
  // ❌ messageType 없음 — Sealed Sender 내부에 포함
}
```

### 3.5 서버 `sealed_call_signaling` 핸들러 — 완전 불투명

```typescript
// server/src/handlers/callHandler.ts
socket.on('sealed_call_signaling', async (payload: {
  recipientSnowchatId: string;
  envelope: string;
}) => {
  // ❌ 금지: envelope 디코딩 / 이벤트 타입 추론 / 발신자 ID 첨부 / 로그 기록
  // ✓ 허용: 수신자 ID 라우팅 + envelope 원본 그대로 forward
  await relay(io, payload.recipientSnowchatId, 'sealed_call_signaling', {
    envelope: payload.envelope,  // senderSnowchatId 첨부 절대 금지
  });
});
```

메시징 `sealed_message` 이벤트와 동일한 불투명 relay 패턴. 서버는 "누가 누구에게 통화 시그널링을 보냈는지"를 **저장·기록하지 않는다** — 봉투에는 수신자 ID만 있다. (보내는 소켓은 인증돼 있어 서버가 중계하는 순간 거는 쪽을 알기는 한다: 같은 이유로 `senderHash`를 계산한다. 그 순간 외에는 남기지 않는다.)

**차단 (X1, 2026-11-21; 2026-11-22부터 `block_tags`)**: 수신자가 거는 쪽을 차단했으면(서버의 차단 태그 — 기기 목록이 원본, 서버는 환경 키로만 대조되는 태그를 둔다) 서버는 그 순간 확인해 중계·푸시·큐 저장 없이 버리고, 로그도 남기지 않는다. 거는 쪽에는 다른 모든 신호와 같은 ack(`{accepted: true}`, W-14)를 준다 — 차단 사실을 알리지 않는다(거는 쪽은 응답 없음 시간까지 울린다). 수신자 앱도 `CallSignaling`에서 복호한 뒤 차단한 계정의 신호를 흘려보내지 않는다(세션은 맞춰 둠, 복구 신호도 보내지 않음, 받기·거절 경로의 `parseEnvelope`는 null). 설계: `Documentation/TO-DO/2026-11-21-x1-blocked-accounts-design.md`.

---

## 4. Safety Number / SAS (24.3절) — 필수

### 4.1 자동 검증 (모든 통화)

구현됨 (2026-11-22, 보안 보고서 SC-10). `call_verification.dart` + `call_service.dart`.

- **서명 대상**: `"SnowChat-Call-DTLS-v1|" + callId + "|" + fingerprint`(소문자 hex). callId를 묶어 다른 통화로 옮겨 쓰지 못하게 한다. 지문은 보낸 SDP에서 뽑는다 — 따로 `fingerprint` 필드를 보내지 않는다(받는 쪽이 받은 SDP에서 직접 뽑으니 불일치가 생길 수 없다).
- **키**: 서명 = 자기 Signal 계층 Ed25519 씨앗(`SignalProtocolService.signingKeySeed`), 검증 = 상대의 계정에 묶인 Ed25519(`SignalSessionManager.getPeerEd25519PublicKey` — 바인딩된 기록 먼저, 없으면 바인딩을 검증한 디렉터리). `callServiceProvider`가 주입.
- **필드**: `rtc_offer`·`rtc_answer`·ICE 재시작 offer 안쪽 payload의 `fpSig`(base64 64바이트).
- **받는 쪽** (`CallVerification.checkRemote`, `setRemoteDescription` 전):
  - `fpSig` 있음 → 반드시 검증돼야 한다. 상대 키 없음·형식 오류·다른 통화/지문/키의 서명 → **통화 종료**(상대에게 `call_end` reason `failed`, 이쪽도 `failed`).
  - `fpSig` 없음 → **통화 종료**(`failed`). 2026-11-22부터 필수다 — 빌드 1000 호환은 친구 그래프 설계의 한 번 전환과 함께 없앴다(`Documentation/TO-DO/2026-11-22-friend-graph-off-server-design.md` §7). (이전 문구: 빌드 1000 상대로 보고 받아들였다 — `Documentation/TO-DO/2026-11-22-audit-remainder-design.md` §8).
- 서명·키는 로그에 남기지 않는다.

### 4.2 SAS 표시 (사용자 검증)

`ActiveCallScreen`에 4자리 SAS를 항상 표시:

```dart
final sas = _computeSAS(localFingerprint, remoteFingerprint);
// HKDF-SHA256으로 도출한 4자리 숫자

// UI 표시 (필수)
Text('안전 번호: $sas', style: ...)
Text('음성으로 확인하세요', style: ...)
```

---

## 5. 메모리 wipe — 필수

### 5.1 통화 종료 시 명시적 wipe

```dart
Future<void> _cleanup() async {
  await _peerConnection?.close();
  _localStream?.getTracks().forEach((t) => t.stop());

  // 모든 필드 명시적 wipe
  _peerConnection = null;
  _localStream = null;
  _callId = null;
  _remoteSnowchatId = null;
  _remoteDisplayName = null;
  _alwaysRelay = false;
  _muted = false;
  _speakerOn = false;
  _startedAt = null;
  _localFingerprint = null;
  _remoteFingerprint = null;
  _sas = null;

  // CallProvider state 초기화
  state = const CallState.idle();

  // Debug 빌드: wipe 검증
  assert(_peerConnection == null);
  assert(_callId == null);
  assert(_remoteSnowchatId == null);
}
```

### 5.2 종료 후 메타데이터 보관 금지

```dart
// ❌ 절대 금지
class CallNotifier {
  CallState? lastCall;       // ❌
  String? lastRemoteId;      // ❌
  Duration? lastDuration;    // ❌
  DateTime? lastEndedAt;     // ❌
}
```

---

## 6. 화면 캡처 / 백그라운드 스냅샷 방지 — 필수

### 6.1 Android — `FLAG_SECURE`

```dart
// ActiveCallScreen.initState()
if (Platform.isAndroid) {
  await FlutterWindowManager.addFlags(FlutterWindowManager.FLAG_SECURE);
}

// dispose()
if (Platform.isAndroid) {
  await FlutterWindowManager.clearFlags(FlutterWindowManager.FLAG_SECURE);
}
```

### 6.2 iOS — 백그라운드 스냅샷 가림

```dart
// AppLifecycleState.inactive 감지 시 통화 화면을 빈 view로 덮기
// (iOS는 백그라운드 진입 시 자동 스냅샷 생성)
```

---

## 7. iOS CallKit / Android ConnectionService 필수 설정

### 7.1 iOS CallKit

| 설정 | 값 | 사유 |
|------|:--:|------|
| `includesCallsInRecents` | **`false`** | 시스템 Phone 앱 노출 차단 — 모든 경로가 명시(아래) |
| `supportsVideo` | `false` | MVP는 음성만 |
| `maximumCallGroups` | `1` | 동시 통화 차단 |
| `maximumCallsPerCallGroup` | `1` | 동일 |

**모든 iOS CallKit 경로가 `false`를 명시한다** (2026-11-23): PushKit 보고(`VoipPushBridge.swift`의 `ios` dict), `CallKitManager.showIncoming`·`startOutgoing`의 `IOSParams`, `voip_push_handler.dart`의 `IOSParams`(iOS에선 실행되지 않지만 같은 값). 포크의 기본값도 `false`(`Call.swift` `Data` init 세 곳 — 업스트림은 `true`)라 키가 빠져도 Recents로 가지 않는다. 플러그인의 `CXProvider`는 프로세스에서 **처음 한 번** 그 첫 통화의 `Data`로 만들어지므로(`initCallkitProvider`) 어느 경로가 먼저 오든 같은 값이어야 한다. 2026-11-23 전엔 아무 경로도 넘기지 않아 기본값 `true`로 통화가 Phone 앱 최근 기록에 남았다(정책 위반).

### 7.2 Android ConnectionService

| 설정 | 값 | 사유 |
|------|:--:|------|
| `PROPERTY_SELF_MANAGED` | ✓ | Telecom DB 분리 |
| `CAPABILITY_VIDEO_CALLING` | ✗ | MVP는 음성만 |

### 7.3 flutter_callkit_incoming 사용 시

포크(`external/flutter_callkit_incoming`)가 `IOSParams.includesCallsInRecents`를 노출하고(2026-11-23 추가 — 업스트림 Dart 엔티티엔 없었다) 네이티브 기본값을 `false`로 바꿨다. 그래도 **기본값에 기대지 말고 모든 경로에서 명시**한다.

---

## 8. Always Relay 옵션 (13절)

### 8.1 사용자 설정

```dart
// 설정 → 개인정보 → 통화
// "항상 Relay 사용 (IP 주소 숨기기)"
final alwaysRelay = await _secureStorage.read('call_always_relay') == 'true';
```

### 8.2 PeerConnection 설정

```dart
final config = <String, dynamic>{
  'iceServers': await _turnManager.getIceServers(),
  if (alwaysRelay) 'iceTransportPolicy': 'relay',
  'bundlePolicy': 'max-bundle',
  'rtcpMuxPolicy': 'require',
};
```

### 8.3 양쪽 OR 연산

```dart
// call_invite payload에 alwaysRelay 포함
// 수신자는 자신의 선호도와 OR 연산 후 최종 결정
final useRelay = myPreference || remotePreference;
```

---

## 9. 코드 작성 시 필수 패턴

### 9.1 헤더 주석 (CLAUDE.md 규칙)

```dart
/// @file        call_service.dart
/// @description WebRTC PeerConnection 관리 + 시그널링 E2EE 봉투 통합
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     YYYY-MM-DD
/// @lastUpdated YYYY-MM-DD
///
/// @functions
///  - CallService.startCall(): 통화 발신
///  - CallService.answerCall(): 통화 수락
///  - CallService._cleanup(): 메모리 wipe (정책 23절)
```

### 9.2 통화 상태 머신

```dart
enum CallStatus {
  idle,        // 대기
  outgoing,    // 발신 중
  incoming,    // 수신 알림
  connecting,  // ICE 협상
  active,      // 통화 중
  ended,       // 종료 (cleanup 진행)
}

// 상태 전이는 CallNotifier에서만 수행
// 외부에서 직접 state = ... 금지
```

### 9.3 동시 통화 (Busy) 처리

```dart
Future<void> handleIncomingCall(CallInvitePayload payload) async {
  if (state.status != CallStatus.idle) {
    // Busy 응답 (E2EE 봉투로)
    await _callSignaling.sendEncryptedSignaling(
      recipientId: payload.callerSnowchatId,
      eventType: 'call_end',
      innerPayload: {
        'callId': payload.callId,
        'reason': 'busy',
      },
    );
    return;
  }
  // ... 정상 수신 처리
}
```

### 9.4 마이크 권한 (2026-11-22 개정)

- **첫 실행에 한 번 묻는다** — `core/permissions/microphone_permission.dart`의 `askMicrophoneOnce()`. 시작 때 권한 창은 `askStartupPrompts()` 한 곳에서만 차례로 띄운다(알림 → 마이크, `PushService.initialize`). 안드로이드는 권한 창이 떠 있는 동안 들어온 두 번째 요청을 창 없이 "거부"로 답한다 — 1005 첫 실행에서 알림 요청이 두 곳(FirebaseMessaging·로컬 알림 플러그인)에서 동시에 나가 마이크가 보이지 않는 거부로 끝났다. 잠금 화면에서 CallKit으로 받는 첫 통화는 앱이 앞에 없어 권한 창을 띄울 수 없다: `getUserMedia`가 아무도 못 보는 창을 기다리고, `call_answer`가 안 가서 거는 쪽은 타임아웃까지 울렸다(1003 TestFlight 실기 시험).
  - 2026-12-11 QA-1: `askStartupPrompts()`는 `allowStartupPrompts()`가 불릴 때까지 기다린다. 메인 화면(`_MainShell`)이 허용한다.
    - 이미 물은 설치는 바로 허용한다.
    - 계정은 있는데 아직 묻지 않은 설치는 짧은 설명("Two permissions") 뒤에 허용한다.
    - 계정이 없는 Welcome에서는 묻지 않는다.
    - 마이크를 첫 실행에 묻는 원칙은 그대로다.
- **받을 때 마이크를 못 열면 바로 끝낸다** — `CallService._acceptCallImpl`: 권한이 없으면 `call_end` reason `permission_denied`, 그 밖의 실패는 `failed`(`microphoneGranted()`로 구분). 거는 쪽 OutgoingCallScreen이 사유를 보여 준다.
- 권한 창은 `record` 패키지(`AudioRecorder.hasPermission`)로 띄운다 — 음성 메시지와 같은 권한. **통화 코드(core/call, features/call)는 `record`를 import하지 않는다**(§2.3): 헬퍼는 core/permissions에 있고 통화 코드는 `microphoneGranted()`만 부른다. 녹음은 하지 않는다.
- `permission_handler`는 쓰지 않는다: iOS에서 권한마다 Podfile 매크로(`PERMISSION_MICROPHONE=1`)로 켜야 하고, 없으면 묻지도 않고 거부를 돌려준다.

### 9.5 통화 중 끊김과 복구 — 2026-12-17 개정

설계: `Documentation/TO-DO/2026-12-17-call-reconnect-design.md`. 시험: `test/core/call/call_ice_restart_test.dart`, `test/core/network/socket_manager_network_change_test.dart`.

- **경로 계속 모으기**(`continualGatheringPolicy: gather_continually`): 통화 중 망이 바뀌거나 돌아오면 libwebrtc가 바로 새 경로를 모은다. Signal(RingRTC)·Telegram(tgcalls)도 같다.
- **통화 중 경로 보내기**(`ice_candidate`):
  - 라운드가 끝난 뒤 모인 경로를 묶어 보낸다(200 ms, 최대 20개). 보내는 쪽에서 보관하는 것은 최대 40개다.
  - 조건: 상대가 SDP에 `iceTrickle: 1`을 실었고, 이 라운드의 SDP가 보내기 줄에 들어갔고(`_trickleHeld`), 경로의 ICE 자격이 지금 local SDP와 같다.
  - 나가지 못한 묶음은 보관했다가 소켓이 다시 연결되면 보낸다.
  - 받는 쪽은 묶인 상대·지금 callId·remote description 있음·지금 remote 자격과 같은 것만 `addCandidate`한다. 형식 오류(`candidate:`로 시작, 512자, 한 줄, mid·index)가 하나라도 있으면 신호 전체를 버린다.
  - 옛 빌드는 표시를 보내지 않으므로 받지도 않는다. 옛 빌드가 이 신호를 받아도 switch에 없어 지나친다.
- **거는 쪽(처음 offer를 만든 쪽, `_isOfferer`)만 재시작 offer를 보낸다.** 양쪽이 동시에 offer를 보내면 서로 have-local-offer에서 상대 offer를 받아 둘 다 실패한다(libwebrtc는 암묵적 rollback이 없다).
- **재시작 = `restartIce()` 뒤 제약 없는 `createOffer()`**:
  - flutter_webrtc는 제약에서 `mandatory`·`optional`만 읽는다. 그래서 `{'iceRestart': true}`는 한 번도 전달된 적이 없다. TURN 갱신(`setConfiguration`)이 성공했을 때만 우연히 재시작됐다.
  - ICE 자격(ufrag)이 그대로인 재시작 offer는 보내지 않는다.
  - 재시작 SDP(거는 쪽 offer, 받는 쪽 answer)는 매번 새 TURN 자격 증명(`invalidate` → `getIceServers` 3초 → `setConfiguration`)으로 만들고, 한 라운드를 모은 뒤(§9.6) 서명(`fpSig`)해 보낸다.
- **시도는 신호 연결이 있을 때만**(`CallService.signalingConnected`):
  - 한 번에 하나씩 한다.
  - 소켓이 다시 연결되면 곧바로 시도한다. 단, 서버까지 간 재시작 offer가 answer를 기다리는 중이면 바꾸지 않는다.
  - 나가지 못한 시도는 세지 않는다.
  - 시도 사이 대기는 10·12·15초, 그 뒤는 15초 반복이다.
- **답이 오지 않은 재시작 offer는 닫지 않는다**(설계 §6.4a, 2026-12-17 실기에서 발견). 서버는 끊긴 소켓을 최대 55초 동안 살아 있다고 보고 중계하므로, 그사이 보낸 재시작 offer는 사라질 수 있다.
  - 거는 쪽은 answer를 적용할 때까지 그 offer를 **바꾸지 않고 다시 보낸다**(같은 자격, 서명만 새로).
  - ICE가 옛 자격으로 다시 붙어도 계속 보낸다(이때는 75초 시한 없음). 재시작 시도가 진행 중일 때 붙으면, 그 시도가 끝날 때 offer를 걸었는지 보고 정한다. 닫으면 이쪽만 새 자격을 쥐고 있어서, 다음 망 변화 뒤 한쪽만 들린다.
  - answer는 have-local-offer일 때만, 재시작이면 지금 remote 자격과 다를 때만 적용한다.
  - 받는 쪽은 같은 재시작 offer에 같은 answer를 다시 보낸다.
- **끝 = 시간**: 끊김(Disconnected·Failed)부터 `iceRecoveryDeadline` 75초, 양쪽 공용(O-1). 지나면 `call_end` reason `failed`를 보내고 끝낸다.
- **받는 쪽**: 같은 통화의 `rtc_offer`가 큐에 더 있으면 지금 재시작 offer는 건너뛴다.
- **신호 소켓(R0)**: 망이 바뀌면 `SocketManager`가 연결된 소켓을 확인한다.
  - 연결 때 있던 기기 주소가 사라졌으면 바로 다시 연결한다.
  - 아니면 빈 `gv2_ack`로 확인하고, 3초 안에 답이 없으면 다시 연결한다.
  - 망 종류만 보면 Wi-Fi→Wi-Fi를 놓친다.
- **끊긴 동안 알리기**:
  - 한 번 연결된 통화가 Disconnected·Failed가 되면 즉시 `reconnectingEvents` true, 다시 연결되거나 끝나면 false.
  - 화면은 "Reconnecting…"이다. iOS CallKit 줄은 `"Reconnecting… · 4781 · 이름"`이다.
  - 알림음은 1초 뒤 한 번, 그 뒤 5초마다 울린다. 네이티브로 재생하며(`call_cue.dart` — iOS `AVAudioPlayer`, Android `ToneGenerator` 음성 통화 스트림), 오디오 세션·모드·포커스·스피커폰은 건드리지 않는다. audioplayers는 세션을 바꾸므로 쓰지 않는다.

### 9.6 후보 모으기 라운드가 끝나는 때 (2026-12-14)

SDP(처음 offer, 모든 answer, 재시작 offer)는 그 라운드에서 모은 후보를 담아 한 번에 보낸다. 라운드 뒤에 모인 후보는 §9.5의 `ice_candidate`로 간다. 2026-12-17부터는 경로를 계속 모으므로 Complete가 오지 않는다. 라운드는 아래 셋 중 먼저 오는 것에서 끝난다.

1. **Complete** — libwebrtc가 모든 서버의 응답(또는 포기)을 받았을 때.
2. **Settle** — relay 후보가 하나라도 들어온 뒤, 새 후보 없이 `CallService.iceGatherSettle`(500 ms)이 지났을 때(`_restartIceSettle`: 후보마다 타이머를 다시 건다). relay 후보가 없으면 settle하지 않는다 — 대칭 NAT에서 연결을 지키는 것은 relay이기 때문.
3. **Timeout** — `iceGatherTimeout`(5초). 그때까지 모은 SDP를 보낸다.

**이유 (2026-12-14 측정)**: Complete는 모든 포트가 끝나야 온다. TURN 서버가 UDP로 답하지 않으면 그 할당은 libwebrtc의 STUN 재전송(약 40초) 동안 열려 있고, Android는 loopback·IPv6 네트워크에도 포트를 만들어 그쪽 UDP 할당도 매달린다. 에뮬레이터에서 쓸 만한 후보(host·srflx·TCP/TLS relay)는 0.4초 안에 다 들어왔는데 Complete는 30초 넘게 오지 않았고, 그래서 모든 offer·answer가 5초를 꽉 채워 기다렸다(갤럭시 실기도 발신 → 연결음 5.2~6.4초). Settle 뒤엔 거는 쪽 0.6초, 받는 쪽 0.8초에 보낸다.

**잃는 것**: settle 뒤에 늦게 오는 후보는 SDP에 없다(정상 서버의 relay는 0.14초 안에 온다). 진단: debug/profile 빌드는 후보마다 `ICE candidate +Nms type/protocol`, 라운드 끝에 `ICE gather settled|timeout`과 getStats의 로컬 후보(종류·전송·relay 전송·서버 URL)를 찍는다 — 주소는 찍지 않는다.

### 9.7 안드로이드 통화 서비스 — 앱을 벗어나도 마이크 유지 (2026-12-17)

설계: `Documentation/TO-DO/2026-12-17-android-call-mic-background-design.md`. 시험: `test/core/call/call_foreground_test.dart`.

- **원인 (실기)**: 안드로이드는 백그라운드 앱의 마이크를 `microphone` 타입 포그라운드 서비스가 있을 때만 살려 둔다. 그런 서비스가 없어서 통화 중 앱을 벗어나면 약 5초 뒤 audioserver가 녹음을 무음으로 바꿨다(`App op 27 missing, silencing record`). 상대는 무음 패킷만 받았고, ICE는 연결된 채였다.
  - 플러그인의 서비스는 `phoneCall` 타입뿐이었고, 받는 쪽에만 있었다.
  - 거는 쪽(안드로이드)에는 서비스가 아예 없었다.
- **`OngoingCallService`**(앱 코드, `phoneCall|microphone`): 통화의 마이크와 수명이 같다.
  - `CallService._acquireLocalStream`이 마이크를 연 뒤 `startCallForeground`, `_cleanup`이 `stopCallForeground`(`core/call/call_foreground.dart` → `snowchat/call_service` → MainActivity).
  - 이 프로세스가 보일 때만 시작한다(while-in-use, API 34+). 보이지 않으면 기다렸다가 `MainActivity.onResume`에서 시작한다.
  - 마이크 타입이 거부되면 `phoneCall`만으로 시작하고, 앱이 다시 보일 때 마이크 타입을 더한다.
  - 알림 "SnowChat Call · Ongoing call"에는 이름이 없다.
- **플러그인의 통화 중 알림은 끈다**: `callingNotification.showNotification: false`(`showIncoming`, `voip_push_handler.dart`). 플러그인은 받기 때 수신 알림만 지운다.
- **안드로이드 발신에 플러그인 `startCall`을 쓰지 않는다**: 플러그인이 그 통화를 `accepted: true`로 저장 목록에 넣는데, `CallNotifier`의 복구(`_recoverAcceptedCallFromCallKit`)와 `systemCallWindows`가 그 목록을 받은 수신 창으로 읽는다.
- **남는 한계**: 앱이 한 번도 보이지 않은 채 받은 통화(블루투스·워치에서 Telecom이 넘기는 받기 등)는 앱을 열 때까지 마이크가 무음이다. 지금 받기 경로는 모두 activity를 지난다.

---

## 10. CI lint 차단 패턴 (정책 검증)

다음 grep 패턴은 PR 단계에서 차단된다. 코드에 절대 등장하면 안 된다.

```bash
# 통화 기록 저장 패턴
grep -rn "class CallLog" app/lib/                            # ❌
grep -rn "callLogs" app/lib/core/database/                   # ❌
grep -rn "prisma\.callLog" server/src/                       # ❌
grep -rn "lastCall\s*=" app/lib/features/call/               # ❌
grep -rn "callHistory" app/lib/                              # ❌
grep -rn "missedCallCount" app/lib/                          # ❌

# 녹음 패턴
grep -rn "MediaRecorder" app/lib/                            # ❌
grep -rn "AudioRecorder" app/lib/features/call/              # ❌
grep -rn "package:record/" app/lib/features/call/            # ❌
grep -rn "captureFrame" app/lib/features/call/               # ❌

# 평문 시그널링 패턴
grep -rn "emit.*'rtc_offer'.*sdp" app/lib/                   # ❌ (Sealed 봉투 우회)
grep -rn "emit.*'call_invite'.*callerSnowchatId" app/lib/    # ❌
grep -rn "emit.*'call_signaling'" app/lib/                   # ❌ (구설계, sealed_call_signaling만 허용)
grep -rn "senderSnowchatId" server/src/handlers/callHandler  # ❌ (Sealed Sender 우회 — 발신자 ID 평문 첨부 금지)

# CallKit 위반 패턴
grep -rn --include='*.swift' --include='*.dart' "includesCallsInRecents.*true" app/ios/ app/lib/ external/flutter_callkit_incoming/  # ❌ (포크 기본값 포함 — `?? true`도 걸린다)
grep -c "includesCallsInRecents: false" app/lib/core/call/callkit_manager.dart  # ⚠ 2 (showIncoming, startOutgoing) — 줄면 누락
grep -c "\"includesCallsInRecents\": false" app/ios/Runner/VoipPushBridge.swift  # ⚠ 1 (PushKit 보고)
grep -rn --include='*.dart' "showIncoming(.*callerName\|nameCaller: callerName" app/lib/  # ❌ (§2.6.1: 띄울 때는 익명, 이름은 updateCallerName으로만)
grep -rn "CAPABILITY_CALL_PROVIDER" app/android/             # ❌ (self-managed 아님)

# 평문 푸시 페이로드
grep -rn "callerDisplayName" server/src/services/PushNotification # ❌

# FCM Voice Push (Phase I) 위반 패턴
grep -rn "sendVoipIncomingCall.*callerName" server/src/             # ❌ (payload에 이름 평문)
grep -rn "sendVoipIncomingCall.*callerSnowchatId" server/src/       # ❌
# (callId echo 는 §2.6.2 Z-fix 로 허용 — Telecom dual-Connection zombie 차단 목적)
grep -rn "voip:pending.*SETEX.*[^6][0-9]\{3,\}" server/src/         # ❌ (TTL 60s 초과 금지)
grep -rn "type.*incoming_call.*notification" server/src/            # ❌ (data-only 강제)
grep -rn "showCallkitIncoming.*nameCaller.*[^S]" app/lib/core/call/voip_push # ❌ (익명 강제: "SnowChat Call" 외 금지)

# 메타데이터 로그
grep -rn "logger\.(info|debug).*call.*caller" server/src/    # ❌
grep -rn "debugPrint.*call.*recipient" app/lib/features/call # ❌

# Phase E-2 (PushKit Production Hardening, §28) 추가 패턴
# 1. ringtone/ringback 재생 시 audio session 미configure 차단 (§2.7, foreground 무음 bug)
grep -rnE "_startRingtone\(\)|_startRingback\(\)" app/lib/core/call/  # ⚠ 호출부에서 _configureAudioSession 선행 확인 필수
# 2. iOS PushKit token Optional drop 방지 (§25.7 함정 #1)
grep -rn "SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP" app/ios/Runner/  # ⚠ AppDelegate didInitializeImplicitFlutterEngine 시점 확인
# 3. nonce 형식 호환 widening 회귀 방지 (§25.7 함정 #2)
grep -n "_noncePattern" app/lib/core/call/voip_push_handler.dart     # ⚠ UUID 36만 (2026-11-30부터 서버도 UUID만 — base64url{43} 되살리지 말 것)
# 4. Firebase swizzle 비활성 유지 (§25.7 함정 #4)
grep -n "FirebaseAppDelegateProxyEnabled" app/ios/Runner/Info.plist  # ⚠ <false/> 유지 (true 또는 누락 시 PushKit 가로챔)
# 5. APNs production/sandbox env 일관성 (§25.7 함정 #5)
grep -n "APNS_PRODUCTION" server/.env.example                         # ⚠ deploy 환경 매트릭스에 명시
# 6. DIAG 진단 로그 일괄 제거 후 재발 방지 (§28.4)
grep -rnE "\[DIAG-VOIP-2026\]|\[DIAG:CallService\]|\[DIAG:CallSignal\]|\[DIAG:CallNotifier\]|\[FCM\] voip|\[APNs\] " server/src app/lib app/ios | head -20  # ❌ production diff 시 0건이어야 함
# 8. 플러그인 이벤트 구독은 CallKitManager 한 곳만 (2026-12-06) — 플러그인은 네이티브 싱크를 하나만 둔다(listen이 갈아 끼우고 cancel이 지운다)
grep -rn "FlutterCallkitIncoming.onEvent" app/lib/ | grep -v core/call/callkit_manager.dart  # ❌ (시험 test/core/call/plugin_event_single_subscriber_test.dart가 막는다)
# 7. _processedEnvelopes lifecycle (§28.5(a))
grep -n "_processedEnvelopes" app/lib/core/call/call_signaling.dart  # ⚠ _cleanup 시 clear 호출 필수 — 누락 시 다음 통화 차단 가능
```

---

## 11. 보안 검증 체크리스트 (PR 시 필수)

VoIP 관련 PR을 작성하거나 리뷰할 때 다음을 모두 확인한다:

### 11.1 정책 준수

- [ ] 통화 기록 DB 모델/테이블 생성 없음 (Prisma `CallLog` 또는 drift `call_logs`)
- [ ] 부재중 통화 영속화 코드 없음
- [ ] 통화 녹음 API/패키지 사용 없음
- [ ] CallKit `includesCallsInRecents = false` 명시
- [ ] Android `PROPERTY_SELF_MANAGED` 사용
- [ ] 서버 callHandler에 DB/로그/메트릭 없음
- [ ] 푸시 페이로드 nonce-only

### 11.2 암호 보안

- [ ] 모든 시그널링이 E2EE 봉투를 거침
- [ ] DTLS fingerprint Ed25519 서명 검증
- [ ] SAS 4자리 UI 표시
- [ ] DH 결과 all-zero 차단 (Phase 5 인프라)
- [ ] 키 정보 debugPrint 없음

### 11.3 메모리 / forensic

- [ ] `_cleanup()`에서 모든 필드 명시적 wipe
- [ ] Debug `assert`로 wipe 검증
- [ ] 종료된 통화의 메타데이터 보관 필드 없음
- [ ] Android `FLAG_SECURE` 적용
- [ ] iOS 백그라운드 스냅샷 가림

### 11.4 사용성

- [ ] 권한 거부 시 fallback 다이얼로그
- [ ] 동시 통화 (busy) 응답
- [ ] ICE restart 구현 (네트워크 전환)
- [ ] 첫 통화 시 정책 명시 다이얼로그
- [ ] ActiveCallScreen에 🔒 E2EE 표시

---

## 12. 작업 시 우선순위

### 12.1 Phase별 의존성

```
Phase A (패키지)
  ↓
Phase B (서버 시그널링 + TURN API + 봉투 처리) ─┬─→ Phase F (TURN 인프라)
  ↓                                            │
Phase C (WebRTC + 시그널링 E2EE 통합)──────────┘
  ↓
  ├─→ Phase G (Safety Number 검증)
  ↓
Phase D (UI + SAS 표시 + 정책 다이얼로그)
  ↓
Phase E (PushKit/CallKit/ConnectionService)
```

**Phase B → C → G → D → E**가 핵심 경로. Phase F(TURN)는 병렬 가능.

### 12.2 작업 시작 전 확인

1. `Documentation/Dev-plan2/Phase8.2-VoIP-Voice-Call.md` 전체 정독
2. 본 문서의 정책(2~11절) 숙지
3. 사전 준비 체크리스트(20절) — Apple Developer, TURN_SECRET 등
4. 외부 의존성(flutter_webrtc 등) 빌드 사전 검증

---

## 13. 예외 처리 / 정책 변경 요청

본 문서의 규칙을 위반해야 할 정당한 사유가 있다면:

1. **PR에서 명시적으로 사유 제시** (단순 "쉽게 가려고"는 거부)
2. **`Documentation/Dev-plan2/Phase8.2-VoIP-Voice-Call.md`에 변경 이력 추가**
3. **본 문서(`CLAUDE.md`)도 함께 업데이트**
4. **23절 Zero-Trace 정책의 일관성 매트릭스(23.10) 재검증**

특히 다음 항목은 **사용자 명시적 결정 없이 변경 불가**:
- 통화 기록 저장 도입
- 통화 녹음 기능 도입
- 부재중 통화 기록 도입
- `includesCallsInRecents = true` 변경
- 시그널링 평문 전송
- Safety Number 검증 생략

---

## 14. 참조

- **상위 정책**: 프로젝트 루트 `CLAUDE.md`
- **구현 사양**: `Documentation/Dev-plan2/Phase8.2-VoIP-Voice-Call.md`
- **보안 백서**: `Documentation/Whitepaper/SnowChat-Signal-WhatsApp-보안비교.md`
- **E2EE 백서**: `Documentation/Whitepaper/SnowChat-E2EE-Whitepaper.md`
- **코딩 컨벤션**: `Documentation/CONVENTION.md`
- **WebRTC 표준**: RFC 8825, RFC 5764 (DTLS-SRTP), RFC 5766 (TURN), RFC 7635 (TURN REST API)

---

## 15. 변경 이력

| 날짜 | 변경 |
|------|------|
| 2026-04-07 | 초판 작성 — Phase 8.2 24절 보강까지 모든 정책 반영 |
| 2026-04-17 | 5차 보강 — 시그널링 페이로드를 **Sealed Sender 봉투**로 전환 (3절 전면 재작성). `call_signaling` → `sealed_call_signaling` 이벤트 단일화. 발신자 메타데이터까지 서버로부터 은폐. 그룹 통화는 V3 최후 유보(마지막 구현 예정)로 재분류 — 관련 금지 패턴은 변동 없음. |
| 2026-04-20 | V1.0.1 — §2.2 부재중 통화 정책을 "제한적 알림 정책" 으로 전환. 수신자 측 1:1 채팅방에 5분 강제 TTL `system` 메시지 insert 허용 (기존 인프라 재사용, 새 테이블 X, 영속 X, 60s peer 레이트 제한). 콜백 hint 가 시스템 알림 dismiss 후에도 채팅방에서 5분 잔존 → UX 개선 + Zero-Trace 정신 유지. |
| 2026-04-20 | V1.0.1 후속 — 트리거 조건 확장: `endedReason == 'timeout'` → `prevStatus == incoming && endedReason != 'declined'`. iPhone 발신자가 60s 안에 끊는 흔한 패턴 (reason='ended') 도 cover. UI: `_MissedCallBubble` 카운트다운 (Auto-deletes in mm:ss) 추가. |
| 2026-04-21 | Phase I — FCM Voice Push (Android) 정책 확장. §2.6.1 신설: FCM 경로도 §2.6 nonce-only 원칙 + 추가 강화 (notification 필드 금지, callerName/callerSnowchatId 평문 금지, CallKit 표시는 "SnowChat Call" 익명 강제 — Signal 패턴, Redis TTL 60s + fetch 후 즉시 DEL, iOS 분기 차단). §10 CI lint grep 패턴 6개 추가. 상세 Phase 8.2 §25. |
| 2026-04-29 | Phase E-2 — Apple Dev cert 확보 후 iOS PushKit 활성화. §2.6.1의 "iOS 분기 차단" 조항 해제 (PushKit + APNs `ApnsService.ts` 통합 완료). **§2.7 신설** — ringtone/ringback 재생 시 `_configureAudioSession()` 선행 필수 (foreground 무음 ringtone bug 방지). §10 CI lint에 7개 패턴 추가 (`_startRingtone` 호출부 audit, plugin sharedInstance Optional drop 방지, nonce regex widening 유지, `FirebaseAppDelegateProxyEnabled=false` 유지, `APNS_PRODUCTION` env 명시, DIAG 로그 production 0건, `_processedEnvelopes` lifecycle). 상세 Phase 8.2 §25.7 + §28. |
| 2026-05-05 | Z-fix — **§2.6.2 신설**: FCM voip data 에 envelope `callId` echo 허용. Galaxy 21:04:47 logcat 에서 BG isolate(FCM nonce) + main isolate(socket envelope callId) 가 각자 다른 UUID 로 `showCallkitIncoming` 호출 → Telecom 에 Connection 2개 등록 → endCall 1개만 처리 → TC@222 좀비 7분 잔존 발견. 단일 source-of-truth (envelope callId) 통일 시 fork dedup gate 가 두 번째 등록 silent skip → 단일 Connection. callId 는 caller-side random UUID, nonce 와 동일 threat class, 서버 영속화 없음 — Zero-Trace 매트릭스 무영향. §10 lint 의 `sendVoipIncomingCall.*callId` 차단 항목을 §2.6.2 예외로 표시. |
| 2026-11-21 | X1 — 차단한 계정의 통화: 서버가 중계 순간 `user_blocks`를 확인해 버림(중계·푸시·저장·로그 없음, 거는 쪽엔 오프라인 수신자와 같은 ack), 클라이언트 `CallSignaling`도 복호 뒤 버림. §3.5 문구 정정: 서버는 거는 쪽을 "모르는" 게 아니라 "저장·기록하지 않는" 것(인증된 소켓). Zero-Trace 매트릭스 무영향 — 새로 저장·기록하는 것 없음. |
| 2026-11-21 | 벨이 끝나지 않던 문제 (실기 시험) — V1: 거는 쪽 30초 응답 없음 타임아웃도 정리 전에 `call_end`(reason `timeout`)를 보낸다(전엔 `_cleanup`만 해서 받는 쪽이 계속 울림). V2: 받는 쪽 자체 벨 제한 `CallService.incomingRingTimeout` 65초(시스템 UI 60초 뒤의 안전망) — 만료 시 `declineCall('timeout')`. V3: iOS 앱이 켜져 있는데 CallKit 창이 안 뜨면(VoIP 푸시 미도착) 3초 뒤 앱 안 수신 화면(`CallState.inAppIncoming`); 늦게 뜬 CallKit 창은 아직 울리면 넘겨받고, 이미 앱에서 받았거나 끝났으면 닫고 그 이벤트를 무시. Dart에서 iOS CallKit은 여전히 띄우지 않는다. 설계: `Documentation/TO-DO/2026-11-21-voip-ring-end-design.md`. |
| 2026-11-22 | 시작 권한 창을 `askStartupPrompts()` 한 곳으로 — 알림 요청이 두 곳에서 동시에 나가 안드로이드가 마이크를 창 없이 거부한 문제(1005 갤럭시 첫 실행). |
| 2026-11-22 | 마이크 권한 — 첫 실행에 한 번 묻고(`askMicrophoneOnce`), 받을 때 마이크를 못 열면 `call_end`(`permission_denied`/`failed`)로 바로 끝낸다. §9.4 개정. 1003 TestFlight 실기 시험에서 잠금 화면 첫 수신이 연결되지 않던 문제. |
| 2026-11-22 | 친구 그래프를 서버에서 내림(`Documentation/TO-DO/2026-11-22-friend-graph-off-server-design.md`) — `fpSig` 필수(없으면 `failed`), 수신 전화 이름은 거는 쪽이 보낸 값이 아니라 기기의 이름(연락처 → 이름 증명서 캐시 → 짧은 snowId; 초대에 `senderDisplayName`을 싣지 않는다), X1의 서버 차단은 `block_tags`. |
| 2026-11-22 | SC-10 (2026-11-10 보안 보고서 A-5) — DTLS 지문 서명 구현: 보내는 모든 SDP(offer·answer·ICE 재시작)에 `fpSig` = 통화 id에 묶인 지문의 Ed25519 서명(Signal 계층 키), 받은 `fpSig`는 상대의 계정에 묶인 키로 검증 — 틀리거나 검증할 수 없으면 통화 종료(`failed`). `fpSig` 없는 SDP는 빌드 1000 상대로 받아들임(최소 지원 빌드 이후 필수). §3.2·§4.1 갱신. 설계: `Documentation/TO-DO/2026-11-22-audit-remainder-design.md` §4. |
| 2026-11-29 | W-14 — `sealed_call_signaling` ack가 받는 사람 상태를 말하지 않는다: 받아들인 신호는 모두 `{accepted: true}`(접속·오프라인·백그라운드·차단 같은 모양), 오류는 입력·한도(A-13)·없는 snowId만. ack는 입력 검사·한도·받는 사람 조회 직후, 차단 확인·푸시·큐·중계 전에 보낸다 — ack 시점이 푸시 여부를 말하지 않는다. 소켓마다 두 줄(받아들이기·보내기)로 거는 쪽 신호 순서를 지킨다. 앱 `SendResult`는 accepted / error(옛 서버의 relayed·offline도 accepted). 설계: `Documentation/TO-DO/2026-11-29-w14-call-signal-ack-design.md`. |
| 2026-11-29 | A-8 — 통화 중계를 고를 수 있다: `TURN_PROVIDER` = `cloudflare`(기본, 지금 운영) 또는 `self`(coturn `use-auth-secret`, `TURN_URLS`·`TURN_SHARED_SECRET` — 서버가 TURN REST API 자격증명을 만든다, 사용자 이름 = 만료 시각:무작위 값). 설정 오류·운영에서 미설정이면 서버가 시작하지 않는다. 앱 변경 없음(응답 모양 `{iceServers, ttl}` 그대로). 서버 `services/TurnService.ts`, 설계 `Documentation/TO-DO/2026-11-29-a8-front-service-web-logs-turn-design.md`. |
| 2026-11-30 | §9.5 ICE 재시작 개정 — 재시작 offer에 후보가 없었고(trickle off인데 모으기를 안 기다림, answer도 이전 라운드 Complete를 보고 바로 보냄), 양쪽이 다 재시작해 glare로 실패했다. 거는 쪽만 재시작, 재시작 SDP는 새 TURN 자격 증명(`TurnCredentialManager.invalidate` — 아무도 안 부르던 것) + 모은 뒤 전송, 다 쓰면 `call_end failed`. 설계: `Documentation/TO-DO/2026-11-30-turn-refresh-ice-restart-design.md`. |
| 2026-11-30 | 옛 경로 삭제(`Documentation/TO-DO/2026-11-30-legacy-paths-removal-design.md` L4) — VoIP nonce는 UUID만: 서버 `routes/calls.ts`와 앱 `_noncePattern`·`_voipNoncePattern`에서 43자 base64url(2026-04-29 전 생성기)을 뺐다. §2.6.1·§10 갱신. |
| 2026-12-01 | SC-36·SC-51·SC-43·SC-48·SC-08 — §3.3.1 신설(신호를 통화 상대에 묶기, 좁힌 Fix B, 앱이 닫은 창, 아는 상대에게만 자동 응답). §3.3 이벤트 목록에서 `ice_candidate`·`call_busy`·`call_ringing` 삭제. iOS 네이티브 수락 fetch 삭제(`CallAcceptCoordinator`는 fulfil·백그라운드 태스크·watchdog만, 410은 Dart가 창을 닫음). `diagLog`·`snowchat/diag_log` 삭제(릴리즈 logcat에 nonce가 남던 길). 설계 `Documentation/TO-DO/2026-11-30-audit-1130-fixes-design.md`. |
| 2026-12-06 | **BFU(재시작 뒤 첫 잠금 해제 전) 수신** — 1014 실기: 벨이 울리고 받을 수 있었지만 Dart가 키를 못 읽어 대기 중이라 아무것도 서버로 가지 않았다(거는 쪽 계속 울림, 끊어도 아이폰 창이 "통화 중"으로 남음). `VoipPushBridge`가 자기 키체인 탐침(`AfterFirstUnlockThisDeviceOnly`, `errSecInteractionNotAllowed` = BFU)으로 판정해, BFU면 포크 `reportUnanswerableIncoming`으로 보고하고 곧바로 failed로 끝낸다(플러그인 통화 목록·Dart 이벤트·`callIdByNonce` 없음). 부재중 행(§2.2)의 시각은 대기열 행의 `serverTimestamp`(`CallSignalingEvent.queuedAt` → `UnboundCallEnd.queuedAt` → `missedCallTime`), 실시간 신호와 미래 시각은 지금 시각. 설계 `Documentation/TO-DO/2026-11-30-audit-1130-fixes-design.md` §3.5-1. |
| 2026-12-06 | 갤럭시 BFU 실기: 앱이 뜨지 않아 벨이 울리지 않는다(Direct Boot 비대응). 잠금 해제 직후 FCM이 들고 있던 통화 푸시가 끝난 통화를 2.2초 울렸다 → 서버 `android.ttl`을 60초에서 거는 쪽 응답 없음 시한 30초로(`server/src/services/voipPushMessage.ts`, `expiresAt`·Redis 60초는 그대로). |
| 2026-12-07 | SC-53 (서버) — Redis 제거: 통화 대기 저장소도 서버 프로세스 메모리로(규칙은 SC-52·54 그대로, 시작할 때 정리는 필요 없어짐). §2.6.1. 앱 변경 없음. |
| 2026-12-07 | SC-52·SC-54 (서버) — 통화 대기에 거는 계정마다 몫(동시 256 KiB, 하루 8 MiB, 프로세스 메모리 장부, 가져가면 돌려받음), 대기 수명은 초대부터 60초 고정, 자리는 (받는 사람, 거는 사람)마다, callId 별칭은 받는 사람 범위 안에서 먼저 만든 쪽이 가짐, 시작할 때 `voip:*` 정리. §2.6.1. 앱 변경 없음. |
| 2026-12-06 | 안전번호를 iOS CallKit 화면에(오너 결정 A) — 잠긴 아이폰은 CallKit 화면만 보여 안전번호를 맞춰 볼 수 없었다. §2.6.1. |
| 2026-12-06 | **iOS 수신 받기가 통하지 않던 회귀(1010·1011)** — `FlutterCallkitIncoming.onEvent`는 들을 때마다 네이티브 싱크를 갈아 끼우는데(마지막 구독자만 받는다), `VoipPushService`가 토큰을 듣느라 CallKitManager 뒤에 구독해 수락·창 표시 이벤트를 모두 가져갔다. 앱 수신 화면에서 한 번 더 받아야 했고, 잠금에선 계속 울렸다(1012 진단 빌드의 식별자 없는 trace로 확정). 구독은 CallKitManager 한 곳, 토큰은 `CallKitManager.voipTokenUpdates`로. §10 8번 + 가드 시험. |
| 2026-12-09 | F-15: Android 취소 푸시는 거는 쪽 자신의 대기 통화(초대의 callId)에만 서버가 보내고, 백그라운드 isolate는 푸시의 callId **와** nonce가 그 창을 띄운 푸시와 같을 때만 끈다(`VoipPushHandler.handleCancel`, 창의 extra `pushNonce`). 통화 봉투는 base64 글자만(F-16). 통화 대기 장부에 출발 대역(IPv6 /48, IPv4 주소)별 몫 16 MiB, 전역 상한이 차면 가장 많이 가진 대역의 오래된 통화부터 밀어냄(R-03). |
| 2026-12-09 | 조직 빌드(ORG_UNPROVEN_POLICY warn): 조직이 확인하지 않은 계정의 전화는 시스템 통화 줄에 `⚠ Unconfirmed`를 울릴 때부터 붙인다(오너 결정). §2.6.1. 설계 2026-12-08 §6.4. |
| 2026-12-11 | R-03 (F-27, 2026-12-10 보안 보고서): ORG_UNPROVEN_POLICY block에서 확인 안 된 거는 쪽의 초대 — 거절·울림 시한 경로의 `parseEnvelope`도 정책을 적용해 null(아무것도 보내지 않고 창만 닫음, 초대의 증명은 먼저 처리), 메인 isolate가 초대를 읽으면 그 callId의 시스템 창을 조용히 닫는다(`CallSignalingEvent.orgRefused` → `CallService._closeRefusedInvite` → 좁힌 Fix B, 부재중 행 없음). 메인 isolate가 돌지 않는 잠긴 기기는 사용자가 누를 때까지 울린다. 설계 `Documentation/TO-DO/2026-12-10-r02-r03-org-key-state-proofs.md`. |
| 2026-12-11 | QA-13 — 통화 신호가 봉인한 받는 쪽 신원 키(`recipientIdentityKey`)를 함께 보낸다. 받는 쪽이 새 기기로 복원해 키가 바뀌었으면 서버가 `RECIPIENT_KEY_CHANGED`로 거절(중계·푸시 없음), 거는 쪽은 키를 다시 찾아 한 번 더 보낸다. §3.4·§3.5. 거는 쪽 메타데이터는 늘지 않는다(받는 쪽의 공개 키). |
| 2026-12-13 | I-1 — 울리는 동안 초대 읽기(이름이 울릴 때부터), 가져오기는 창마다 한 번, SC-37을 모든 시스템 창 받기로, 울림 시간 초과 call_end는 보증한 계정에만(D-3), 서버 S-1(가져간 통화 표시로 Android 취소 푸시 유지). §2.6.1. 설계 `Documentation/TO-DO/2026-12-13-i1-ringing-caller-name-design.md`. |
| 2026-12-14 | 보안 변경분 검토(2026-12-13) — DR-1: "Require PIN for calls"로 미룬 받기는 그 창에 묶인다(한 번에 하나, 창이 닫히거나 거절·ENDED·65초면 취소, 잠금 해제 때 플러그인이 그 창을 "받음"으로 가질 때만, 묶인 통화는 거는 쪽까지 확인). DR-3: PIN 필요 + 잠금이면 앱 안 수신 화면은 잠금 위에 그려지지 않고, 그 받기(`acceptInAppCall`)는 잠금 중 버린다. DR-8: 플러그인 ENDED는 `CallKitAction.ended` — 울리던 창의 ENDED(백그라운드 취소 푸시)는 거절이 아니다(call_end 없음), 사용자가 받은 창의 ENDED만 사용자 종료. 문서 `Documentation/TO-DO/2026-12-13-security-delta-review.md`. |
| 2026-12-14 | §9.6 신설 — 후보 모으기 라운드는 Complete·settle(relay 후보가 있고 500 ms 새 후보 없음)·5초 중 먼저 오는 것에서 끝난다. 응답 없는 TURN UDP 할당이 모든 SDP를 5초 붙잡던 것(측정: 쓸 만한 후보 0.4초, Complete 30초 넘게 안 옴). 라운드 진단 로그(주소 없음) 추가. 시험 `call_ice_gather_settle_test.dart` |
| 2026-12-15 | §3.3.2 신설 — 연결이 없을 때의 신호. 잠긴 아이폰이 PushKit으로 깨어나 받으면 `call_answer`·`rtc_answer`가 5초 재연결 공백에 `NOT_CONNECTED`로 버려져 거는 쪽이 30초 울리던 것(2026-12-15 실기 3회, `log collect`로 확정). 망 끊김은 바로 재연결, 핸드셰이크 단일화, 수신 창에서 미리 연결, 봉인 전 연결 대기, 수신자별 순서, 같은 봉투 한 번 재전송(invite·end 제외), 통화 취소·20초 창, 받기 한 번·먼저 connecting, 첫 응답 실패는 `failed`, 큐·거절 비대기. 앱만 바뀜(서버·전송 형식 그대로). |
| 2026-12-17 | **통화 중 끊김과 복구**(§9.5 재작성, §3.3에 `ice_candidate`) — 12-16 실사용 통화가 소리 없이 "통화 중"으로 남은 것.
- 원인(실기 로그로 확인):
  - 복구가 16초 뒤에야 시작하고 그동안 표시가 없었다.
  - 망을 보지 않는 재시도였다.
  - `iceRestart` 제약이 전달되지 않아 오프라인 재시작이 옛 자격을 냈다.
  - 망이 바뀐 쪽의 새 경로를 보낼 길이 없었다.
  - 망이 바뀌어도 소켓이 죽은 연결에 남았다.
- 바꾼 것:
  - 경로 계속 모으기와 통화 중 경로 보내기(양쪽 새 빌드만).
  - `restartIce()`, 자격이 그대로인 offer는 보내지 않음.
  - 신호 연결이 있을 때만 시도하고, 연결이 돌아오면 바로 시도.
  - 양쪽 75초 끝.
  - "Reconnecting…" 화면·CallKit 줄·알림음.
  - 소켓 확인(주소 비교 + 빈 `gv2_ack`).
- 전송 형식: 새 신호 종류와 선택 필드만. 옛 빌드는 무시한다(오너에게 보고, 수용).
- 설계 `Documentation/TO-DO/2026-12-17-call-reconnect-design.md`. |
| 2026-12-17 | **답이 오지 않은 재시작 offer**(§9.5, 설계 §6.4a) — 실기 시험: 받는 쪽 Wi-Fi가 꺼진 동안 보낸 재시작 offer가 서버의 죽은 소켓 중계로 사라졌다. ICE가 옛 자격으로 다시 붙은 뒤 거는 쪽 Wi-Fi를 끄자 한쪽만 들렸고, 받는 쪽이 75초에 끝냈다. 이제 거는 쪽은 그 offer를 answer가 올 때까지 바꾸지 않고 다시 보낸다(연결된 동안도). answer 적용 조건과 받는 쪽의 같은 answer 재전송도 추가했다. 전송 형식은 그대로다. |
| 2026-12-17 | **안드로이드 통화 서비스**(§9.7) — 실기 시험에서 갤럭시가 통화 중 설정 앱으로 나가자 약 5초 뒤 audioserver가 마이크를 무음으로 바꿨다(`App op 27 missing, silencing record`). 상대는 무음 패킷만 받았고 ICE는 연결된 채였다. 플러그인 서비스는 `phoneCall` 타입뿐(받는 쪽만)이었고 거는 쪽엔 서비스가 없었다. 앱의 `OngoingCallService`(`phoneCall\|microphone`)를 마이크를 연 뒤 시작하고 정리 때 멈춘다(보일 때만 시작, 아니면 다음 `onResume`). 플러그인의 통화 중 알림은 끈다. 전송 형식·서버·iOS는 그대로다. |
| 2026-11-23 | **`includesCallsInRecents` 위반 수정**(§7.1·§7.3·§10) — iOS의 어느 경로도 값을 넘기지 않았고 포크 기본값이 `true`여서 통화가 Phone 앱 최근 기록에 남았다. PushKit dict·모든 `IOSParams`에 `false` 명시, 포크 `Call.swift` 기본값 `false`, 포크 Dart `IOSParams`에 필드 추가. **시스템 통화 화면의 이름 설정**(§2.6.1, 오너 결정, 기본 켜짐) — 모든 창은 익명으로 띄우고, 메인 isolate가 복호한 뒤 켜져 있으면 기기의 이름으로 `updateCallerName`(포크 새 메서드: iOS `CXCallUpdate.localizedCallerName`, Android Telecom 표시 이름·알림·전체 화면, 이름은 메모리에만). 꺼지면 "SnowChat Call"만(Android 메인 isolate 경로 포함). iOS 발신 창도 설정을 따르고 handle은 비운다(snowId 없음). 포크의 Telecom 로그에서 이름 제거. |
