/// @file        voip_policy_dialog.dart
/// @description Zero-Trace policy dialog shown once on the first call (Phase 8.2 §23.6).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-17
/// @lastUpdated 2026-12-11 (QA-12: Cancel and Call — showIfNeeded() says whether the call may go ahead; Cancel keeps nothing). Earlier 2026-11-20 (comment: the GMK store it cites is gone). Earlier 2026-08-05 (secure-storage backend aligned to the app-wide config — AndroidOptions(encryptedSharedPreferences: true) + IOSOptions(first_unlock_this_device) — replacing the bare FlutterSecureStorage() legacy backend that loses the ack flag on reload and risks collateral prefs-file sharing, same class as the GMK loss fixed in b413dee). Earlier 2026-04-26 (header + inline English translation; UI: English)
///
/// @functions
///  - VoipPolicyDialog.showIfNeeded(): show once after checking flutter_secure_storage flag; true when the
///    call may go ahead (QA-12: Cancel goes back without calling, and the dialog shows again next time)

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const _storageKey = 'voip_policy_acknowledged';

class VoipPolicyDialog extends StatelessWidget {
  const VoipPolicyDialog({super.key});

  /// Call this on the first call attempt in the app. True at once when the
  /// policy was acknowledged before; otherwise the dialog decides — "Call"
  /// (acknowledged, kept) or "Cancel" (no call, nothing kept).
  static Future<bool> showIfNeeded(BuildContext context) async {
    // Use the app-wide secure-storage backend (encryptedSharedPreferences on
    // Android, first_unlock_this_device on iOS). A bare FlutterSecureStorage()
    // falls back to the legacy Android backend, which loses values across
    // reload/reinstall AND shares the default prefs file with the AndroidX
    // store — risking collateral loss of other keys. Same class of bug that
    // wiped the v1 group name keys (commit b413dee).
    const storage = FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
    final acknowledged = await storage.read(key: _storageKey);
    if (acknowledged == 'true') return true;
    if (!context.mounted) return false;
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const VoipPolicyDialog(),
    );
    if (go != true) return false;
    await storage.write(key: _storageKey, value: 'true');
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('SnowChat Call Policy'),
      content: const Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Bullet('Call content is end-to-end encrypted (DTLS-SRTP)'),
          SizedBox(height: 8),
          _Bullet('Voice data never traverses the server'),
          SizedBox(height: 8),
          _Bullet('Call history is never stored anywhere'),
          SizedBox(height: 8),
          _Bullet('Missed calls are not recorded'),
          SizedBox(height: 8),
          _Bullet('Call recording is not provided'),
          SizedBox(height: 16),
          Text(
            '※ If you need to follow up after a call,\nplease message the contact directly.',
            style: TextStyle(color: Colors.grey),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('voip_policy_cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const Key('voip_policy_call'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Call'),
        ),
      ],
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('✓ ', style: TextStyle(color: Colors.green)),
        Expanded(child: Text(text)),
      ],
    );
  }
}
