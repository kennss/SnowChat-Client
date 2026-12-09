/// @file        gv2_group_avatar.dart
/// @description The avatar of a group protocol v2 group (a chat group or a community): the image its valid
///              title names by hash (design 2026-12-08-enterprise-admin-hidden-communities §3.6), else the
///              initials of its name. Also picking a new image and making it fit the largest avatar size.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - Gv2GroupAvatar: the avatar widget
///  - pickGv2Avatar(): an image from the gallery as a JPEG that fits the largest avatar size, or null
///
/// Notes:
///  - The image is fetched only when the title names one (gv2AvatarProvider keeps it while the app runs);
///    while it loads, or when the server holds none or another one, the initials are shown.
///  - Picking re-encodes the image (no EXIF — no place, no camera, no time travels with it).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/group_v2/gv2_avatar_blob.dart';
import '../../../core/group_v2/gv2_codec.dart';
import '../../../core/network/link_preview_service.dart' show FlutterThumbnailer;
import '../../../shared/widgets/snow_avatar.dart';
import '../providers/gv2_group_provider.dart';

/// The largest image that fits an avatar blob (the 64 KiB step less its 7-byte header).
const int gv2AvatarMaxImageBytes = 65536 - 7;

class Gv2GroupAvatar extends ConsumerWidget {
  final String groupId;
  final String? name;
  final double size;

  /// The avatar hash of the group's valid title; null or all zero: none.
  final List<int>? avatarHash;

  const Gv2GroupAvatar({
    super.key,
    required this.groupId,
    required this.name,
    required this.avatarHash,
    this.size = 48,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hash = avatarHash;
    final named = hash != null && hash.any((b) => b != 0);
    final avatar = named
        ? ref.watch(gv2AvatarProvider((groupId: groupId, hash: gv2Hex(hash)))).valueOrNull
        : null;
    return SnowAvatar(
      snowId: groupId,
      size: size,
      displayName: name,
      imageBytes: avatar?.image,
    );
  }
}

/// An image the user picks from the gallery, re-encoded as a JPEG small enough for the largest avatar size;
/// null when nothing was picked or it cannot be made to fit.
Future<Gv2Avatar?> pickGv2Avatar() async {
  final picked = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    maxWidth: 1024,
    maxHeight: 1024,
  );
  if (picked == null) return null;
  final jpeg = await const FlutterThumbnailer().thumbnail(
    await picked.readAsBytes(),
    gv2AvatarMaxImageBytes,
  );
  return jpeg == null ? null : Gv2Avatar(mime: Gv2AvatarMime.jpeg, image: jpeg);
}
