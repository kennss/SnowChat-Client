/// @file        storage_trouble_banner.dart
/// @description The line above the tabs while messages have waited five minutes for this device's storage (MessageQueue.storageTrouble; design Documentation/TO-DO/2026-12-22-audit-fixes-design.md §3.3).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - StorageTroubleBanner: shown while storageTrouble is true, nothing otherwise
///
/// Notes:
///  - The messages are not lost: they stay on the server, and the queue goes on by itself once the storage works.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';

class StorageTroubleBanner extends ConsumerWidget {
  const StorageTroubleBanner({super.key});

  static const String text =
      "SnowChat can't save new messages. Check your phone's free storage — they will arrive once there is room.";

  @override
  Widget build(BuildContext context, WidgetRef ref) => ValueListenableBuilder<bool>(
        valueListenable: ref.watch(messageQueueProvider).storageTrouble,
        builder: (_, troubled, _) => !troubled
            ? const SizedBox.shrink()
            : Container(
                width: double.infinity,
                color: SnowColors.surface,
                padding: const EdgeInsets.symmetric(horizontal: SnowSizes.md, vertical: 10),
                child: const Row(
                  children: [
                    Icon(Icons.sd_card_alert_rounded, size: 18, color: SnowColors.error),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(text, style: TextStyle(color: SnowColors.textPrimary, fontSize: 13)),
                    ),
                  ],
                ),
              ),
      );
}
