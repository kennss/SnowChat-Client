/// @file        peer_name_sheet.dart
/// @description "Edit name" — the name this user gives an account on this device (design
///              2026-12-07-nickname-rename-notice-alias §4, §5). One sheet shows the three things a
///              name is not: the name this user gives the account (editable, removable), the
///              account's own name (its name certificate — read only), its SnowChat ID, and whether
///              its safety number was verified, with the way to verify it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-07
/// @lastUpdated 2026-12-11 (the Save button has a finite minimum size — the theme's infinite one next to a Spacer left it untappable). Earlier 2026-12-08 (text fields ask the keyboard not to learn what is typed — enableIMEPersonalizedLearning: false, W-16). Earlier 2026-12-07 (the safety number line shows the three trust states — design
///              2026-12-07-peer-trust-shield)
///
/// @functions
///  - showPeerNameSheet(context, peer): open the sheet for [peer]
///  - _PeerNameSheet: the sheet (loads the alias and the account's own name, saves through
///    NameCertService.setAlias)
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/providers.dart' show nameCertServiceProvider, shortSnowId;
import '../../../core/contacts/peer_alias.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../security/peer_trust.dart';

/// Open the "Edit name" sheet for [peer] (a snowId).
Future<void> showPeerNameSheet(BuildContext context, String peer) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SnowColors.surfaceVariant,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _PeerNameSheet(peer: peer),
    );

class _PeerNameSheet extends ConsumerStatefulWidget {
  final String peer;
  const _PeerNameSheet({required this.peer});

  @override
  ConsumerState<_PeerNameSheet> createState() => _PeerNameSheetState();
}

class _PeerNameSheetState extends ConsumerState<_PeerNameSheet> {
  final _controller = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  bool _hasAlias = false;
  String? _ownName;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final names = ref.read(nameCertServiceProvider);
    final alias = await names.aliasOf(widget.peer);
    final own = await names.certifiedNameOf(widget.peer);
    if (!mounted) return;
    setState(() {
      _controller.text = alias ?? '';
      _hasAlias = alias != null;
      _ownName = own;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save(String raw) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final outcome =
          await ref.read(nameCertServiceProvider).setAlias(widget.peer, raw);
      if (!mounted) return;
      if (outcome is PeerAliasRefused) {
        setState(() {
          _saving = false;
          _error = switch (outcome.reason) {
            PeerAliasRefusal.tooLong =>
              'At most $peerAliasMaxChars characters',
            PeerAliasRefusal.notAllowed =>
              'This name contains characters that are not allowed',
          };
        });
        return;
      }
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save the name. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final peer = widget.peer;
    final trust = ref.watch(peerTrustProvider(peer));
    final ownName = _ownName;
    return Padding(
      padding: EdgeInsets.only(
        left: SnowSizes.lg,
        right: SnowSizes.lg,
        top: SnowSizes.md,
        bottom: MediaQuery.of(context).viewInsets.bottom + SnowSizes.lg,
      ),
      child: _loading
          ? const SizedBox(
              height: 120,
              child: Center(child: CircularProgressIndicator()),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Edit name',
                  style: TextStyle(
                    color: SnowColors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: SnowSizes.xs),
                const Text(
                  'Only you see this name. It stays when they change theirs.',
                  style: TextStyle(color: SnowColors.textSecondary, fontSize: 13),
                ),
                const SizedBox(height: SnowSizes.md),
                TextField(
                  enableIMEPersonalizedLearning: false,
                  key: const ValueKey('peer-alias-field'),
                  controller: _controller,
                  autofocus: true,
                  enabled: !_saving,
                  maxLength: peerAliasMaxChars,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _saving ? null : _save,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  style: const TextStyle(color: SnowColors.textPrimary),
                  decoration: InputDecoration(
                    hintText: ownName ?? 'Name',
                    errorText: _error,
                    filled: true,
                    fillColor: SnowColors.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: SnowSizes.sm),
                _fact('Their name', ownName ?? 'No name'),
                _fact('SnowChat ID', shortSnowId(peer), mono: true),
                Row(
                  children: [
                    Icon(
                      TrustShield.iconOf(trust),
                      size: 18,
                      color: TrustShield.colorOf(trust),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        TrustShield.labelOf(trust),
                        style: TextStyle(
                            color: trust == PeerTrust.warning
                                ? SnowColors.error
                                : SnowColors.textSecondary,
                            fontSize: 13),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        final label = _controller.text.trim().isNotEmpty
                            ? _controller.text.trim()
                            : (ownName ?? shortSnowId(peer));
                        Navigator.of(context).pop();
                        context.push(
                            '/safety/$peer?name=${Uri.encodeQueryComponent(label)}');
                      },
                      child: Text(trust == PeerTrust.verified ? 'View' : 'Verify'),
                    ),
                  ],
                ),
                const SizedBox(height: SnowSizes.md),
                Row(
                  children: [
                    if (_hasAlias)
                      TextButton(
                        key: const ValueKey('peer-alias-remove'),
                        onPressed: _saving ? null : () => _save(''),
                        child: const Text('Remove',
                            style: TextStyle(color: SnowColors.error)),
                      ),
                    const Spacer(),
                    ElevatedButton(
                      key: const ValueKey('peer-alias-save'),
                      // The app theme gives ElevatedButton an infinite minimum
                      // width (full-width buttons); next to a Spacer in a Row
                      // that cannot be laid out, and in a release build the
                      // button took no taps — Save did nothing (found
                      // 2026-12-11; Done on the keyboard still saved).
                      style: ElevatedButton.styleFrom(minimumSize: const Size(96, 44)),
                      onPressed:
                          _saving ? null : () => _save(_controller.text),
                      child: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
    );
  }

  Widget _fact(String label, String value, {bool mono = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            SizedBox(
              width: 96,
              child: Text(label,
                  style: const TextStyle(
                      color: SnowColors.textTertiary, fontSize: 13)),
            ),
            Expanded(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: SnowColors.textPrimary,
                  fontSize: 13,
                  fontFamily: mono ? 'monospace' : null,
                ),
              ),
            ),
          ],
        ),
      );
}
