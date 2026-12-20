/// @file        org_enroll_screen.dart
/// @description Joining an organisation (design 2026-12-08-enterprise-admin-hidden-communities §6.3, stage 3-2) —
///              shown on an organisation build before a new account signs up: scan (or paste) the invite the
///              administrator hands over, or enrol in person (show this account's code, scan the administrator's
///              answer). The code is checked against the organisation keys of this build before it is kept; the
///              sign-up then uses it (AuthService.register).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-20 (the in-person enrolment marks its new identity as an unfinished sign-up's — SignupPending —
///              before creating it). Earlier 2026-12-20 (in person, the identity made here is told to the app lock at once — DeviceAccount's
///              identityPresent, account-switch isolation §4.7, code review F6). Earlier 2026-12-09 (the organisation
///              keys in force are refreshed when the screen opens — stage 3-5)
///
/// @functions
///  - OrgEnrollScreen: the screen; [restore] — after a recovery phrase whose account this server does not know
///  - _useInvite(code): check an invite code and keep it
///  - _startInPerson(): the account key (made now on a new sign-up, and told to the app lock), shown as a code
///  - _useAnswer(code): check the administrator's answer against this account and keep it
///  - initState: an enrolment kept by an earlier visit is offered first ("Continue with it")
///
/// Notes:
///  - An invite code IS the invite: it is never logged or shown back.
///  - In person, the account key must exist first: on a new sign-up it is made here (the onboarding then uses it,
///    never a second one — OnboardingNotifier.createIdentity reuses the identity on the device).
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../app/device_account.dart';
import '../../../app/providers.dart';
import '../../../core/org/org_enrollment.dart';
import '../../../core/org/org_keys_sync.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/toast.dart';
import '../../contacts/screens/my_qr_screen.dart' show QrScanScreen;
import '../signup_pending.dart';

class OrgEnrollScreen extends ConsumerStatefulWidget {
  final bool restore;
  const OrgEnrollScreen({super.key, this.restore = false});

  @override
  ConsumerState<OrgEnrollScreen> createState() => _OrgEnrollScreenState();
}

class _OrgEnrollScreenState extends ConsumerState<OrgEnrollScreen> {
  final _code = TextEditingController();
  final _answer = TextEditingController();
  bool _busy = false;

  /// The account key once "In person" started, and the code it shows.
  Uint8List? _accountPub;
  String? _requestCode;

  /// An enrolment kept by an earlier visit (the app was closed before the sign-up): offered first.
  PendingEnrollment? _kept;

  @override
  void initState() {
    super.initState();
    final storage = ref.read(secureStorageProvider);
    OrgEnrollmentStore(storage).pending().then((kept) {
      if (mounted && kept != null) setState(() => _kept = kept);
    });
    _loadPins();
  }

  /// Stage 3-5: the key statements first (an invite signed with a rotated-in key verifies only after), then the pins.
  Future<void> _loadPins() async {
    final storage = ref.read(secureStorageProvider);
    try {
      await syncOrgKeys(ref.read(apiClientProvider), storage);
    } on Object catch (e) {
      debugPrint('[OrgEnroll] organisation keys not refreshed: ${e.runtimeType}');
    }
    final pins = await OrgPins.current(storage);
    if (mounted) setState(() => _pins = pins);
  }

  /// The organisation and the keys in force on this device (refreshed from the server when the screen opens).
  OrgPins? _pins;

  @override
  void dispose() {
    _code.dispose();
    _answer.dispose();
    super.dispose();
  }

  void _next() => context.go(widget.restore ? '/setup-profile?restore=true' : '/setup-profile');

  Future<String?> _scan(String title) =>
      Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => QrScanScreen(title: title)));

  Future<void> _useInvite(String code) async {
    final pins = _pins;
    if (pins == null) return;
    final checked = parseInviteCode(code, pins, DateTime.now().millisecondsSinceEpoch);
    final invite = checked.invite;
    if (invite == null) {
      SnowToast.show(context,
          message: switch (checked.problem!) {
            InviteCodeProblem.expired => 'This invite has expired. Ask your administrator for a new one.',
            InviteCodeProblem.otherOrganisation => 'This invite is not one of this organisation.',
            InviteCodeProblem.notACode => 'This is not an invite code.',
          },
          type: ToastType.error);
      return;
    }
    setState(() => _busy = true);
    await OrgEnrollmentStore(ref.read(secureStorageProvider)).keep(PendingInvite(invite));
    if (!mounted) return;
    setState(() => _busy = false);
    _next();
  }

  Future<void> _startInPerson() async {
    setState(() => _busy = true);
    final identity = ref.read(identityManagerProvider);
    if (!await identity.hasIdentity()) {
      if (widget.restore) {
        // A restore has its identity already; none here means the restore did not finish.
        if (mounted) setState(() => _busy = false);
        return;
      }
      // Read before the await: the screen may be gone when it returns.
      final deviceAccount = ref.read(deviceAccountProvider.notifier);
      final storage = ref.read(secureStorageProvider);
      // An unfinished sign-up's identity from here on (SignupPending): a
      // Create or an enrolment started again takes it up, the onboarding
      // clears the mark when it finishes.
      await SignupPending.mark(storage);
      await identity.createIdentity();
      // §4.7: an identity is on the phone now — with the passcode Set Up
      // Profile stored, the app locks on return from here on.
      deviceAccount.setIdentityPresent(true);
    }
    final pub = await identity.getPublicKey();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _accountPub = pub;
      _requestCode = pub == null ? null : directRequestCode(pub);
    });
  }

  Future<void> _useAnswer(String code) async {
    final pub = _accountPub;
    final pins = _pins;
    if (pub == null || pins == null) return;
    final sig = parseDirectReply(code, pub, pins);
    if (sig == null) {
      SnowToast.show(context,
          message: 'This is not your administrator\'s answer for this account.', type: ToastType.error);
      return;
    }
    setState(() => _busy = true);
    await OrgEnrollmentStore(ref.read(secureStorageProvider)).keep(PendingDirect(sig));
    if (!mounted) return;
    setState(() => _busy = false);
    _next();
  }

  Widget _pasteRow(TextEditingController controller, String hint, Future<void> Function(String) use, Key key) => Row(
        children: [
          Expanded(
            child: TextField(
              key: key,
              controller: controller,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              // W-16: codes are secrets — the keyboard must not learn them.
              enableIMEPersonalizedLearning: false,
              style: const TextStyle(color: SnowColors.textPrimary, fontSize: 13),
              decoration: InputDecoration(hintText: hint),
            ),
          ),
          const SizedBox(width: SnowSizes.sm),
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    final text = controller.text.trim();
                    if (text.isNotEmpty) use(text);
                  },
            child: const Text('Use'),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final request = _requestCode;
    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        title: const Text('Join your organisation'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.go(widget.restore ? '/restore' : '/welcome'),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(SnowSizes.lg),
          children: [
            const Text(
              'This SnowChat belongs to an organisation. To join it, scan the invite your administrator gives you.',
              style: TextStyle(color: SnowColors.textSecondary, fontSize: 15, height: 1.5),
            ),
            if (_kept != null) ...[
              const SizedBox(height: SnowSizes.lg),
              Text(
                _kept is PendingInvite
                    ? 'An invite you scanned earlier is ready.'
                    : 'Your administrator\'s answer from earlier is ready.',
                style: const TextStyle(color: SnowColors.textPrimary, fontSize: 15),
              ),
              const SizedBox(height: SnowSizes.sm),
              ElevatedButton(
                key: const Key('org_continue_kept'),
                onPressed: _busy ? null : _next,
                child: const Text('Continue with it'),
              ),
              const SizedBox(height: SnowSizes.sm),
              const Text('Or use another one:', style: TextStyle(color: SnowColors.textSecondary, fontSize: 14)),
            ],
            const SizedBox(height: SnowSizes.lg),
            ElevatedButton.icon(
              key: const Key('org_scan_invite'),
              onPressed: _busy
                  ? null
                  : () async {
                      final code = await _scan('Scan Invite');
                      if (code != null && mounted) await _useInvite(code);
                    },
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan invite'),
            ),
            const SizedBox(height: SnowSizes.md),
            _pasteRow(_code, 'Or paste the invite code', _useInvite, const Key('org_invite_code')),
            const SizedBox(height: SnowSizes.xl),
            const Divider(),
            const SizedBox(height: SnowSizes.md),
            const Text('Enrol in person',
                style: TextStyle(color: SnowColors.textPrimary, fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: SnowSizes.sm),
            const Text(
              'No invite? Show your code to your administrator, then scan their answer.',
              style: TextStyle(color: SnowColors.textSecondary, fontSize: 14, height: 1.5),
            ),
            const SizedBox(height: SnowSizes.md),
            if (request == null)
              OutlinedButton(
                key: const Key('org_in_person'),
                onPressed: _busy ? null : _startInPerson,
                child: const Text('Show my code'),
              )
            else ...[
              Center(
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(SnowSizes.md),
                  child: QrImageView(data: request, size: 220),
                ),
              ),
              const SizedBox(height: SnowSizes.sm),
              SelectableText(request,
                  key: const Key('org_request_code'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: SnowColors.textSecondary, fontSize: 12)),
              const SizedBox(height: SnowSizes.md),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        final code = await _scan('Scan Answer');
                        if (code != null && mounted) await _useAnswer(code);
                      },
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan the answer'),
              ),
              const SizedBox(height: SnowSizes.md),
              _pasteRow(_answer, 'Or paste the answer', _useAnswer, const Key('org_answer_code')),
            ],
          ],
        ),
      ),
    );
  }
}
