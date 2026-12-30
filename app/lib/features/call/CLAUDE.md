# VoIP UI 계층 — Claude 가이드

본 문서는 VoIP 통화 UI 계층(`features/call/`)에 대한 **AI 코딩 보조 규칙**이다.

## 0. 종속 관계

본 문서는 다음 두 문서에 종속된다:

1. 프로젝트 루트 `CLAUDE.md` (전체 정책)
2. **`app/lib/core/call/CLAUDE.md`** (VoIP 핵심 정책 — 본 문서의 모든 규칙은 여기서 파생)

본 문서는 **UI/Provider 계층 특화 규칙**만 다룬다. 정책/암호/보안 관련 규칙은 모두 `core/call/CLAUDE.md`를 참조한다.

---

## 1. 디렉토리 구조

```
features/call/
├── providers/
│   └── call_provider.dart       # CallNotifier (Riverpod 상태 머신)
└── screens/
    ├── outgoing_call_screen.dart  # 발신 중
    ├── incoming_call_screen.dart  # 수신 알림
    ├── active_call_screen.dart    # 통화 중 (SAS 표시)
    └── call_screen_for.dart       # 상태 → 화면 매핑 (/call 라우트와 앱 잠금이 공유)
```

`models/`와 `widgets/` 폴더는 **만들지 않는다**. 이유:
- **models**: `CallState`만 존재하며 `call_provider.dart` 내부에 정의 (별도 파일 불필요)
- **widgets**: 화면 간 공유 위젯이 없음 (각 screen 내 private 위젯으로 충분)

향후 위젯 분리 기준(80줄 초과)에 도달하면 `widgets/` 폴더 생성 가능.

---

## 2. CallNotifier 패턴

### 2.1 단일 인스턴스 (family 사용 금지)

```dart
// ✓ 좋음 — 전역 단일 인스턴스
final callProvider = StateNotifierProvider<CallNotifier, CallState>((ref) {
  return CallNotifier(
    callService: ref.read(callServiceProvider),
    callSignaling: ref.read(callSignalingProvider),
    callKitManager: ref.read(callKitManagerProvider),
  );
});

// ❌ 나쁨 — family 사용 금지 (동시 통화 차단 정책)
final callProvider = StateNotifierProvider.family<...>(...); // ❌
```

**이유**: SnowChat은 동시 통화를 정책적으로 차단한다 (정책 23절). family 사용 시 여러 통화 인스턴스가 가능해져 정책 위반 위험.

### 2.2 상태 머신 전이 규칙

```dart
enum CallStatus { idle, outgoing, incoming, connecting, active, ended }
```

허용된 전이만 수행:

| 현재 | → | 다음 | 트리거 |
|------|:-:|------|--------|
| idle | → | outgoing | `startCall()` |
| idle | → | incoming | `handleIncomingCall()` |
| outgoing | → | connecting | `call_answer` 수신 |
| incoming | → | connecting | `acceptCall()` |
| connecting | → | active | ICE 연결 완료 |
| outgoing | → | ended | 거절/타임아웃/취소 |
| incoming | → | ended | 거절/타임아웃 |
| active | → | ended | 종료 |
| ended | → | idle | `_cleanup()` 완료 |

**금지된 전이**: `active → outgoing`, `idle → active`, `ended → active` 등.

### 2.3 종료 후 메타데이터 보관 금지

```dart
// ❌ 절대 금지 — core/call/CLAUDE.md 참조
class CallState {
  final CallStatus status;
  final String? lastRemoteId;        // ❌
  final Duration? lastDuration;      // ❌
  final DateTime? lastEndedAt;       // ❌
  final List<MissedCall> missedCalls; // ❌
}

// ✓ 좋음 — 활성 통화 정보만
class CallState {
  final CallStatus status;
  final String? callId;              // active 시에만
  final String? remoteSnowchatId;    // active 시에만
  final String? remoteDisplayName;   // active 시에만
  final Duration elapsed;            // active 시에만
  final bool isMuted;
  final bool isSpeakerOn;
  final String? sas;                 // 4자리 안전번호
}
```

### 2.4 cleanup 시 모든 필드 wipe

```dart
Future<void> _cleanup() async {
  await _callService.cleanup();
  // 모든 활성 통화 필드를 idle 상태로 reset
  state = const CallState.idle();
  // assert로 검증 (debug 빌드)
  assert(state.callId == null);
  assert(state.remoteSnowchatId == null);
}
```

---

## 3. UI 구현 규칙

### 3.1 ActiveCallScreen 필수 요소

```
┌─────────────────────────────────┐
│  🔒 E2EE              03:42     │ ← 보안 표시 + 통화 시간 (필수)
│                                 │
│         [Avatar]                │
│        "B-User"                 │
│                                 │
│   ── 안전 번호 ──                │
│       1 2 3 4                   │ ← SAS 4자리 (필수, 정책 24.3)
│   음성으로 확인하세요             │
│                                 │
│   [🔇]    [🔊]    [📞]          │ ← 음소거 / 스피커 / 종료
└─────────────────────────────────┘
```

**필수 요소**:
- 🔒 E2EE 보안 표시 (우상단)
- 통화 시간 (실시간 갱신) — 연결된 통화가 경로를 잃은 동안(`CallState.reconnecting`)은 그 자리에 "Reconnecting…"(`kReconnectingCallMark`). 상태(`CallStatus`)는 바뀌지 않는다
- 안전 번호 4자리 (SAS)
- 음소거 / 스피커 / 종료 버튼
- 상대방 이름 + 아바타

**금지 요소**:
- 통화 녹음 버튼 (정책 위반)
- 통화 기록 보기 버튼 (정책 위반)
- "최근 통화" 링크 (정책 위반)

### 3.2 IncomingCallScreen 필수 요소

```
┌─────────────────────────────────┐
│                                 │
│         [Avatar]                │
│        "A-User"                 │
│      음성 통화 수신중             │
│                                 │
│      🔒 E2EE 보호 중              │
│                                 │
│   [거절]              [수락]    │
└─────────────────────────────────┘
```

**iOS / Android 시스템 통화 UI(CallKit / core-telecom)가 수신 화면을 맡는다** — 둘을 함께 띄우지 않는다(v211 되돌림). 예외(V3, 2026-12-19 개정): CallKit이 보고를 거절한 통화(`CallKitManager.showIncoming`이 `SystemIncomingResult.noSystemUi`, 기록의 `systemUi` false — 푸시가 먼저 보고했든 앱이 먼저 보고했든, 울리는 동안 읽은 통화(take)도, 시스템 UI 없는 기록을 미리 읽은 통화도 마찬가지)만 `CallState.inAppIncoming`이 켜지고 본 화면이 유일한 수신 UI가 된다 — 3초 타이머는 없어졌다. 이 화면은 앞에 있는 동안 앱 벨(`ringback.wav`)과 진동으로 울린다(`InAppRinger`, `core/call/CLAUDE.md` §2.7 예외). 플러그인이 다른 통화를 잡고 있으면(`busy`) busy로 답하고, 이미 끝난 id(`alreadyEnded`)이거나 기록 없이 실패한 보고(`failed` — 앱이 보여도, 시스템 통화 없이는 통화가 아니다, P4 리뷰 2차 N-1)는 울림 시한 규칙으로 끝낸다 — 아무것도 보이지 않는 "incoming"은 남지 않는다(P4 리뷰 M-1). 늦게 뜬 시스템 창이 넘겨받으면 본 화면은 닫힌다(`_CallRouteHost`). 본 화면의 Accept는 벨을 멈춘 뒤 `CallKitManager.answer`로 시스템 통화와 맞추고, 플러그인이 거절하면 통화를 `failed`로 끝낸다(앱 혼자 받지 않는다). Android에서 앱이 보이는 동안 울리는 통화는 플러그인의 수신 화면을 연다(`showIncomingScreen`, D-11).

### 3.3 OutgoingCallScreen 필수 요소

```
┌─────────────────────────────────┐
│         [Avatar]                │
│        "B-User"                 │
│       Calling...                │
│       🔒 E2EE                    │
│                                 │
│           [📞]                  │ ← 취소 버튼
└─────────────────────────────────┘
```

**Audio UX — Ringback Tone (Phase J, §26)**:

- `outgoing` 또는 `connecting` 상태에서는 **ringback tone 루프 재생 필수** (`assets/audio/ringback.wav`)
- `active` 진입 시 즉시 중단 (WebRTC `voiceChat` 세션이 오디오 인수)
- `ended` 시 즉시 중단 (reason=busy면 busy tone으로 전환)
- 재생 주체: `CallService._startRingback()` / `_stopRingback()` → 플러그인 `CallKitManager.playTone(callId, CallKitTone.ringback)` / `stopTone` (2026-12-19 — `assets/audio/ringback.wav`·audioplayers·`audio_session`은 통화 코드에서 쓰지 않는다). UI(screen)는 소리를 소유하지 않는다
- iOS는 CallKit이 오디오 세션을 올린 뒤 플러그인이 재생한다(`core/call/CLAUDE.md` §2.7)

### 3.4 첫 통화 시 정책 다이얼로그 (1회만)

```dart
final acknowledged = await _secureStorage.read('voip_policy_acknowledged');
if (acknowledged != 'true') {
  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => const VoipPolicyDialog(),
  );
  await _secureStorage.write('voip_policy_acknowledged', 'true');
}
```

다이얼로그 내용 (`core/call/CLAUDE.md` 23.6절 참조):
- ✓ 통화 내용 종단간 암호화
- ✓ 서버는 음성 데이터 미경유
- ✓ 통화 기록 미저장
- ✓ 부재중 통화 미기록
- ✓ 통화 녹음 미제공
- ※ 통화 후 다시 연락이 필요하면 메시지로 알려주세요

### 3.5 종료 사유별 표시

| reason | 표시 메시지 | Audio |
|--------|------------|-------|
| `ended` | "통화 종료" (시간 표시 X — 정책상 통화 시간 미보관) | 무음 |
| `declined` | "B-User 님이 통화를 거절했습니다" | 무음 |
| `busy` | "B-User 님이 다른 통화 중입니다" | **busy tone 2~3초 재생** (§26) |
| `timeout` / `no_answer` | "응답 없음" | 무음 |
| `failed` | "통화 연결 실패" | 무음 |
| `permission_denied` | "B-User 님이 마이크 권한을 허용하지 않았습니다" | 무음 |
| `offline` | "B-User 님이 오프라인입니다" | 무음 |

이 메시지는 **2~3초 후 자동 dismiss**되며, 어떤 데이터도 저장되지 않는다. `busy` 경로(D-25, 2026-12-19): 플러그인이 아직 살아 있는 통화 기록에서 busy tone을 내고(`CallKitManager.playTone(busy)`), 그 기록은 `CallService.busyToneDuration`(3초) 뒤에 끝난다(`CallServiceEvent.systemEndDelay`).

---

## 4. Provider 의존성

```dart
// app/lib/app/providers.dart에 등록
final callServiceProvider = Provider<CallService>((ref) {
  return CallService(
    e2eeHandler: ref.read(encryptedMessageHandlerProvider),
    socketManager: ref.read(socketManagerProvider),
  );
});

final callSignalingProvider = Provider<CallSignaling>((ref) {
  return CallSignaling(
    e2eeHandler: ref.read(encryptedMessageHandlerProvider),
    socketManager: ref.read(socketManagerProvider),
  );
});

final callKitManagerProvider = Provider<CallKitManager>((ref) {
  return CallKitManager();
});

final turnCredentialManagerProvider = Provider<TurnCredentialManager>((ref) {
  return TurnCredentialManager(
    apiClient: ref.read(apiClientProvider),
  );
});
```

---

## 5. 라우트 등록

```dart
// app/lib/app/router.dart
GoRoute(
  path: '/call',
  builder: (context, state) {
    final status = ref.watch(callProvider).status;
    switch (status) {
      case CallStatus.outgoing:
        return const OutgoingCallScreen();
      case CallStatus.incoming:
        return const IncomingCallScreen();
      case CallStatus.connecting:
      case CallStatus.active:
        return const ActiveCallScreen();
      default:
        return const SizedBox.shrink();
    }
  },
),
```

`/call` 라우트는 통화 상태에 따라 다른 화면을 표시한다. 별도 `/call/outgoing`, `/call/incoming` 라우트는 만들지 않는다.

상태 → 화면 매핑은 `screens/call_screen_for.dart`의 `callScreenFor()` 하나뿐이다 (위 예시는 개념도). `/call` 라우트(`_CallRouteHost`)와 앱 잠금(`app/app_lock_gate.dart`)이 같은 함수를 쓴다.

**앱 잠금 중 통화 (SC-19, 2026-11-22)**: 통화는 앱 잠금을 풀지 않는다. 잠금이 걸려 있으면 앱이 직접 그리는 통화 화면(`appDrawnCallScreen()`)만 잠금 위에 올라가고, 나머지 앱은 패스코드 전까지 잠긴 채로 남는다. CallKit/ConnectionService가 수신 UI를 맡는 동안(`inAppIncoming` false)은 앱이 아무것도 그리지 않으므로 잠금만 보인다. 통화 상태가 idle이 아니라는 이유로 잠금을 걷어내지 말 것 — 그렇게 하면 시스템 배너가 울리는 동안 앱 전체가 열린다.

---

## 6. 보안 검증 체크리스트 (UI 계층 PR)

VoIP UI 관련 PR 시 다음을 모두 확인:

- [ ] `CallState`에 종료된 통화 메타데이터 필드 없음
- [ ] `family` Provider 사용 안 함 (단일 인스턴스)
- [ ] ActiveCallScreen에 🔒 E2EE 표시 + SAS 4자리
- [ ] 통화 녹음 / 통화 기록 / 부재중 표시 UI 없음
- [ ] 첫 통화 시 정책 다이얼로그 표시 로직
- [ ] 권한 거부 시 fallback 다이얼로그
- [ ] 종료 사유별 메시지 (자동 dismiss)
- [ ] 헤더 주석 존재 (CLAUDE.md 규칙)
- [ ] Ringback tone: `outgoing`/`connecting` 재생, `active` 진입 시 즉시 중단 (Phase J, §26)
- [ ] Busy tone: `ended` + `reason=='busy'` 2~3초 재생 후 dismiss
- [ ] 통화 소리는 플러그인(`playTone`/`stopTone`) — screen·provider에 AudioPlayer·`audio_session` 없음 (2026-12-19)
- [ ] `_cleanup()`이 연결음을 멈추고 `_ringbackCallId` null assert

---

## 7. 참조

- **상위 정책**: `app/lib/core/call/CLAUDE.md`
- **프로젝트 정책**: 프로젝트 루트 `CLAUDE.md`
- **구현 사양**: `Documentation/Dev-plan2/Phase8.2-VoIP-Voice-Call.md`
- **코딩 컨벤션**: `Documentation/CONVENTION.md`

---

## 8. 변경 이력

| 날짜 | 변경 |
|------|------|
| 2026-04-07 | 초판 작성 |
| 2026-04-21 | Phase J (Audio UX) 반영 — §3.3 OutgoingCallScreen에 Ringback tone 필수 요소, §3.5 종료 사유 표에 Audio 컬럼 + busy tone 재생 규칙, §6 PR 체크리스트에 AudioPlayer 소유/wipe 4항목 추가. 상세 Phase 8.2 §26. |
| 2026-11-21 | V3 — iOS 앱 안 수신 화면 예외(§3.2): CallKit 창이 안 뜬 통화만. 설계 `Documentation/TO-DO/2026-11-21-voip-ring-end-design.md`. |
| 2026-11-22 | 수신 화면·통화 화면의 상대 이름은 거는 쪽이 보낸 값을 쓰지 않는다 — 기기의 이름(연락처 → 이름 증명서 캐시 → 짧은 snowId, `CallService`의 `peerName`). `startCall`은 `senderDisplayName`을 받지 않는다. |
| 2026-11-22 | SC-19 — 통화 중에도 앱 잠금 유지, 통화 화면만 잠금 위에(§5). 상태 → 화면 매핑을 `call_screen_for.dart`로 분리. |
| 2026-12-06 | iOS CallKit 화면 이름 줄에 안전번호(오너 결정 A): `"4781 · 이름"`, 이름 설정 꺼짐이면 `"SnowChat Call · 4781"`. `_nameSystemCallWindow` → `_labelSystemCallWindow`(창마다 마지막 줄을 기억하고 바뀔 때만 보냄), `CallNotifier.systemCallLabel`. 정책: `core/call/CLAUDE.md` §2.6.1. |
| 2026-12-09 | 발신 시작이 `outgoing` 뒤에 실패하면(통화 중계 자격증명 거절, 마이크 없음, 신호 전송 실패) `CallService.startCall`이 그 자리에서 끝낸다 — 마이크 해제·타이머 취소, `ended`(`failed` / `permission_denied`)로 OutgoingCallScreen이 "Call failed" 등을 3초 보이고, 초대가 나간 뒤였으면 상대에 call_end. 전에는 서비스가 30초 동안 `outgoing`·마이크 켜짐으로 남고 화면은 말없이 idle로 돌아가, 그 사이 다시 걸면 "already in progress"로 막혔다. 시작 전 실패는 `callStartFailureText`의 문구로 스낵바(예외 원문은 보이지 않는다). |
| 2026-12-09 | 조직 빌드(ORG_UNPROVEN_POLICY warn): 조직이 확인하지 않은 계정의 전화는 시스템 통화 줄 앞에 `⚠ Unconfirmed`(`kUnconfirmedCallMark`) — `CallNotifier.systemCallLabel(unconfirmed:)`, 판정은 `orgUnconfirmed` 콜백(providers.dart). 부재중 통화 줄은 오늘이 아니면 날짜를 보인다(`missedCallLabel`, F-25). 정책: `core/call/CLAUDE.md` §2.6.1. |
| 2026-12-11 | QA-12 — 첫 통화 정책 대화상자에 "Cancel" / "Call"(`showIfNeeded`가 `Future<bool>`, Cancel이면 발신하지 않고 표시를 남기지 않는다). 거는 쪽은 상대가 응답할 때까지 `outgoing`("Calling…")에 머문다 — 전에는 자기 offer를 보내자마자 `connecting`으로 넘어가 상대가 울리는 동안 통화 화면 "00:00"이 보였다(§2.2와 어긋남). `connecting`은 `_handleRemoteAnswer`에서. `ActiveCallScreen`은 `callStartedAt` 전에는 "Connecting…", `ended`에는 §3.5 문구(`callEndedText`, 두 화면 공용 — ended는 통화 화면이 그리므로 발신 화면의 문구가 보인 적이 없었다). |
| 2026-12-13 | I-1 — 시스템 창이 초대를 읽지 않은 채 울리면, 소켓이 붙어 있을 때 `CallNotifier`가 받기 전에 초대를 가져와 읽는다(`_maybePrefetch`/`_take`). 그러면 울리는 동안 창에 이름이 붙는다. 가져오기는 창마다 한 번이고, 받기·거절이 같은 결과를 기다린다. 시스템 창의 받기는 모두 `_acceptWhenUnlocked`(`CallAcceptGate`, SC-37)를 지난다. take로 묶인 통화에는 V3 앱 안 수신 화면이 뜨지 않는다. 정책: `core/call/CLAUDE.md` §2.6.1. |
| 2026-12-14 | 보안 변경분 검토 DR-1·DR-3·DR-8 — 미룬 받기를 창에 묶음(`_DeferredAccept`, `deferredAcceptLimit`), 앱 안 수신 화면은 PIN 필요 + 잠금이면 잠금 위에 그리지 않음(`app_lock_gate.dart`, `acceptInAppCall`), `CallKitAction.ended`(울리던 창의 ENDED는 거절 아님). 정책: `core/call/CLAUDE.md` 2026-12-14. |
| 2026-12-17 | 통화 중 끊김 표시:
- `CallState.reconnecting`(`CallService.reconnectingEvents`), `ActiveCallScreen`은 시간 자리에 "Reconnecting…".
- iOS CallKit 줄은 `CallNotifier.systemCallLabel(reconnecting:)` — `"Reconnecting… · 4781 · 이름"`.
- 알림음은 `CallService`가 네이티브로 재생한다(`core/call/call_cue.dart`, 화면은 소유하지 않음).
- 정책: `core/call/CLAUDE.md` §9.5. 설계 `Documentation/TO-DO/2026-12-17-call-reconnect-design.md`. |
| 2026-12-18 | iOS 음소거: `CallNotifier.toggleMute`는 비동기 — CallKit 창이 있으면 `requestMute`만 하고 `isMuted`는 CallKit 이벤트로 바뀐다. 정책: `core/call/CLAUDE.md` §9.8. |
| 2026-12-19 | P4 통합 리뷰 2차 반영: 앱 안 수신 화면은 V3(`noSystemUi`)만 — `failed`는 울림 시한 규칙, Accept를 플러그인이 거절하면 `failed`로 끝냄(N-1); 울리는 기록의 플러그인 끝은 통화를 한 번 끝냄(N-2); 시스템 UI 없는 기록도 미리 읽기(N-3); V3 화면의 벨·진동(`InAppRinger`, N-4). 정책: `core/call/CLAUDE.md` 2026-12-19 "2차". |
| 2026-12-19 | P4 통합 리뷰 반영: V3는 시스템 UI 없는 기록(어느 경로가 먼저 보고했든) 또는 앱이 보일 때의 `failed` — take로 읽은 통화도(§3.2), `showIncoming`의 busy·alreadyEnded·failed 처리(M-1), 창 id = callId(F-1), DR-8은 기록의 `answered`(F-2), D-22 한 규칙(F-3), 강제 음소거(F-4), PIN 대기 만료는 통화를 끝냄(L-2). 정책: `core/call/CLAUDE.md` 2026-12-19. |
| 2026-12-19 | P4 — `flutter_native_callkit`: V3는 CallKit이 거절한 보고만(§3.2, 타이머 없음), 앱 안 Accept는 `answer` 먼저, 연결음·busy tone은 플러그인(§3.3·§3.5, D-25), 음소거·스피커는 양 플랫폼 기록 경유(seq, D-20), 시스템 기록의 끝은 처리 뒤 확인·D-22 리셋은 call_end, `setCallOverKeyguard` 호출 삭제(Android 콜드 거절 뒤 `moveTaskToBack`). 정책: `core/call/CLAUDE.md` 2026-12-19. |
| 2026-11-23 | 설정 "Show caller name on calls"(Privacy, 기본 켜짐, `call_show_caller_name`) — 시스템 통화 화면(CallKit/Telecom/알림)에 이 기기가 아는 이름을 붙일지. `CallNotifier`가 결정한다: 모든 창은 익명으로 뜨고, 초대 복호 뒤 켜져 있으면 그 통화의 창(PushKit nonce, FCM/소켓 callId)마다 `CallKitManager.updateCallerName` 한 번(`_nameSystemCallWindow`); 꺼지면 아무것도 보내지 않는다. 설정은 `SettingsNotifier.callShowCallerNameForCall`로 통화마다 읽는다(저장값을 기다림, 못 읽으면 꺼짐). iOS 발신 창 이름도 같은 결정(`CallService.startCall(systemCallName:)`). 앱 안 화면은 늘 이름을 보인다. 정책: `core/call/CLAUDE.md` §2.6.1. |
| 2026-12-30 | F-33 — 화면은 중계 설정을 넘기지 않는다: `startCall`·`acceptInAppCall`에 인자가 없고 `CallState.alwaysRelay`는 없어졌다. `CallNotifier`가 걸거나 받을 때 `SettingsNotifier.callAlwaysRelayForCall`을 읽는다. 정책: `core/call/CLAUDE.md` §8.1. |
