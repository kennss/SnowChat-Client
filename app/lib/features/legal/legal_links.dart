/// @file        legal_links.dart
/// @description The operator's Terms of Use, privacy notice and contact address, as this build's server profile
///              names them (TERMS_URL, PRIVACY_URL, SUPPORT_EMAIL — design 2026-12-15-app-review-1028 §4.4): open a
///              page in the browser, show the contact address with a copy button.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - openTermsOfUse() / openPrivacyPolicy(): open the page in the browser (a snack bar when it cannot)
///  - showSupportContact(): a dialog with the contact address, Copy and Write an email
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/server_profile.dart';
import '../../shared/constants/colors.dart';

Future<void> openTermsOfUse(BuildContext context) => _open(context, activeServerProfile.termsUrl);

Future<void> openPrivacyPolicy(BuildContext context) => _open(context, activeServerProfile.privacyUrl);

Future<void> _open(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  var opened = false;
  if (uri != null && uri.scheme == 'https') {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(url.isEmpty ? 'This build names no page for it.' : 'Could not open $url'),
      behavior: SnackBarBehavior.floating,
    ));
  }
}

/// The address users reach the server's operator at: shown as text (a mail app may be missing), with Copy and
/// "Write an email".
Future<void> showSupportContact(BuildContext context) {
  final email = activeServerProfile.supportEmail;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: SnowColors.surface,
      title: const Text('Contact', style: TextStyle(color: SnowColors.textPrimary)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Questions, problems or a report that needs more than the in-app Report: write to the operator of '
            'this server.',
            style: TextStyle(color: SnowColors.textSecondary),
          ),
          const SizedBox(height: 12),
          SelectableText(
            email.isEmpty ? 'This build names no contact address.' : email,
            style: const TextStyle(color: SnowColors.textPrimary, fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      actions: [
        if (email.isNotEmpty)
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: email));
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Address copied'),
                  behavior: SnackBarBehavior.floating,
                ));
              }
            },
            child: const Text('Copy'),
          ),
        if (email.isNotEmpty)
          TextButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              try {
                await launchUrl(Uri(scheme: 'mailto', path: email), mode: LaunchMode.externalApplication);
              } catch (_) {
                // No mail app: the address is on screen to copy.
              }
            },
            child: const Text('Write an email'),
          ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Close', style: TextStyle(color: SnowColors.textSecondary)),
        ),
      ],
    ),
  );
}
