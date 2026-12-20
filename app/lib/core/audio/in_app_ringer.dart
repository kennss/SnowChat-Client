/// @file        in_app_ringer.dart
/// @description The ring of the app's own incoming call screen (iOS V3 — a call CallKit refused to show, design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §6.1; P4 review round 2, N-4). Such a call
///              has no system call and no CallKit audio session, so nothing else rings it: this plays the app's
///              ringback.wav in a loop through audioplayers — the app's non-call audio path, the one the chat's
///              voice messages use — and vibrates (the vibration package's repeating pattern) while the screen is up.
///              Lives outside core/call and features/call: the call code itself never touches a player or the audio
///              session (core/call/CLAUDE.md §2.7, §10); CallNotifier only starts and stops it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-19
///
/// @functions
///  - InAppRinger: start() / stop() — what CallNotifier needs (tests give their own)
///  - AppInAppRinger: the app's ringer — looped asset + vibration; start / stop run one after the other, each once
///  - AppInAppRinger.start(): iOS: the playback category (audioplayers' own default, re-applied — a call may have left
///    the play-and-record category behind, which plays into the earpiece), then the loop and the vibration
///  - AppInAppRinger.stop(): the loop and the vibration stop; the audio session is left as audioplayers leaves it (no
///    deactivation — the call that is answered next activates its own)
library;

import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:vibration/vibration.dart';

/// Rings the app's own incoming call screen. [start] and [stop] are
/// idempotent; [stop] completes once the sound and the vibration are off.
abstract interface class InAppRinger {
  Future<void> start();
  Future<void> stop();
}

class AppInAppRinger implements InAppRinger {
  /// The asset that rings (the same tone the app rang with in the foreground
  /// before the system rang every call — v212, 2026-05-03).
  static const String asset = 'audio/ringback.wav';

  /// The vibration: 1 s on, 2 s off, repeated from the start — the cadence
  /// of [asset].
  static const List<int> vibrationPattern = [0, 1000, 2000];

  AudioPlayer? _player;
  bool _vibrating = false;

  /// The steps run one after the other: a stop waits for the start before it.
  Future<void> _tail = Future<void>.value();

  @override
  Future<void> start() => _run(_start);

  @override
  Future<void> stop() => _run(_stop);

  Future<void> _run(Future<void> Function() step) {
    final next = _tail.then((_) => step()).catchError((Object e) {
      // The type only — nothing about the call is known here.
      debugPrint('[InAppRinger] failed (${e.runtimeType})');
    });
    _tail = next;
    return next;
  }

  Future<void> _start() async {
    if (_player != null) return;
    final player = AudioPlayer();
    _player = player;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // audioplayers' default context (the playback category, no options):
      // iOS keeps one audio session per app, so this is global — and the
      // same value the voice messages play with.
      await AudioPlayer.global.setAudioContext(AudioContext());
    } else {
      await player.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          contentType: AndroidContentType.sonification,
          usageType: AndroidUsageType.notificationRingtone,
          audioFocus: AndroidAudioFocus.gainTransient,
        ),
      ));
    }
    await player.setReleaseMode(ReleaseMode.loop);
    await player.play(AssetSource(asset));
    if (await Vibration.hasVibrator()) {
      _vibrating = true;
      await Vibration.vibrate(pattern: vibrationPattern, repeat: 0);
    }
  }

  Future<void> _stop() async {
    final player = _player;
    _player = null;
    try {
      if (_vibrating) {
        _vibrating = false;
        await Vibration.cancel();
      }
    } finally {
      // The sound stops even when the vibration could not be cancelled.
      if (player != null) {
        await player.stop();
        await player.dispose();
      }
    }
  }
}
