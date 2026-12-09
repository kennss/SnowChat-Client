/// @file        community_details_dialog.dart
/// @description The name, description and category of a community, edited together (they are one title,
///              design 2026-12-08-enterprise-admin-hidden-communities §3.2), and the category picker the
///              create screen shares.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - CommunityDetailsDialog: the dialog; pops (name, description, category) or nothing
///  - CommunityCategoryField: a dropdown of gv2Categories with "None"
///  - communityTextFits(): whether a text fits a title field (UTF-8 bytes)
///
/// Notes:
///  - Limits are in UTF-8 bytes, as the title stores them (name 256, description 384): an over-long text is
///    refused, never cut.
///  - The fields ask the keyboard not to learn what is typed (W-16).
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/group_v2/gv2_payloads_v2.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';

/// Whether [text] fits a title field of [maxBytes] UTF-8 bytes.
bool communityTextFits(String text, int maxBytes) => utf8.encode(text).length <= maxBytes;

/// A dropdown of the community categories (value 0 = none).
class CommunityCategoryField extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;

  const CommunityCategoryField({super.key, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    // A value this build does not know is shown as none and kept unless changed.
    final known = value >= 0 && value <= gv2Categories.length ? value : 0;
    return DropdownButtonFormField<int>(
      initialValue: known,
      dropdownColor: SnowColors.surface,
      style: const TextStyle(color: SnowColors.textPrimary),
      decoration: const InputDecoration(labelText: 'Category'),
      items: [
        const DropdownMenuItem(value: 0, child: Text('None')),
        for (var i = 0; i < gv2Categories.length; i++)
          DropdownMenuItem(value: i + 1, child: Text(gv2Categories[i])),
      ],
      onChanged: (v) => onChanged(v ?? 0),
    );
  }
}

class CommunityDetailsDialog extends StatefulWidget {
  final String name;
  final String description;
  final int category;

  const CommunityDetailsDialog({
    super.key,
    required this.name,
    required this.description,
    required this.category,
  });

  @override
  State<CommunityDetailsDialog> createState() => _CommunityDetailsDialogState();
}

class _CommunityDetailsDialogState extends State<CommunityDetailsDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.name);
  late final TextEditingController _description = TextEditingController(text: widget.description);
  late int _category = widget.category;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final description = _description.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'A community needs a name.');
      return;
    }
    if (!communityTextFits(name, gv2TitleV2NameBytes)) {
      setState(() => _error = 'The name is too long.');
      return;
    }
    if (!communityTextFits(description, gv2TitleV2DescriptionBytes)) {
      setState(() => _error = 'The description is too long.');
      return;
    }
    Navigator.of(context).pop((name: name, description: description, category: _category));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: SnowColors.surface,
      title: const Text('Community details', style: TextStyle(color: SnowColors.textPrimary)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              enableIMEPersonalizedLearning: false,
              controller: _name,
              autofocus: true,
              style: const TextStyle(color: SnowColors.textPrimary),
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: SnowSizes.sm),
            TextField(
              enableIMEPersonalizedLearning: false,
              controller: _description,
              minLines: 2,
              maxLines: 5,
              style: const TextStyle(color: SnowColors.textPrimary),
              decoration: const InputDecoration(labelText: 'Description'),
            ),
            const SizedBox(height: SnowSizes.sm),
            CommunityCategoryField(
              value: _category,
              onChanged: (v) => setState(() => _category = v),
            ),
            if (_error != null) ...[
              const SizedBox(height: SnowSizes.sm),
              Text(_error!, style: const TextStyle(color: SnowColors.error, fontSize: 13)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel', style: TextStyle(color: SnowColors.textSecondary)),
        ),
        TextButton(
          onPressed: _save,
          child: const Text('Save', style: TextStyle(color: SnowColors.primary)),
        ),
      ],
    );
  }
}
