/// @file        gv2_avatar_blob.dart
/// @description The group avatar blob — design 2026-12-08-enterprise-admin-hidden-communities §3.6 and appendix
///              A.5. The image is padded to a fixed size step and sealed with K_avatar; the title carries the hash
///              of the stored bytes, so a server that rolls the blob back or a former member who re-seals another
///              image cannot make members show it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - Gv2AvatarMime / Gv2Avatar: the decoded image
///  - gv2EncodeAvatarPlain / gv2DecodeAvatarPlain: the padded plaintext
///  - gv2SealAvatar / gv2OpenAvatar: with K_avatar
///  - gv2AvatarHash: SHA-256("SnowChat_GV2_AvatarHash_v1" ‖ groupId ‖ stored blob)
///
/// Notes:
///  - Plaintext: kind 0x03 ‖ version 0x01 ‖ mime (1 JPEG / 2 PNG / 3 WebP) ‖ imageLen (u32) ‖ image ‖ zeros, of the
///    smallest step in {4,096, 16,384, 65,536} that fits. Stored = nonce (24) ‖ SecretBox → step + 40 bytes.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:pinenacl/x25519.dart' as nacl;

import 'gv2_codec.dart';
import 'gv2_keys.dart';

const List<int> gv2AvatarSteps = [4096, 16384, 65536];
const int _header = 7;
const int _nonceLen = 24;
final Uint8List _labelHash = ascii.encode('SnowChat_GV2_AvatarHash_v1');

enum Gv2AvatarMime { jpeg, png, webp }

class Gv2Avatar {
  final Gv2AvatarMime mime;
  final Uint8List image;

  const Gv2Avatar({required this.mime, required this.image});
}

int _mimeByte(Gv2AvatarMime mime) => switch (mime) {
      Gv2AvatarMime.jpeg => 1,
      Gv2AvatarMime.png => 2,
      Gv2AvatarMime.webp => 3,
    };

/// The padded plaintext. Throws [ArgumentError] when the image does not fit the largest step.
Uint8List gv2EncodeAvatarPlain(Gv2Avatar avatar) {
  final need = _header + avatar.image.length;
  final step = gv2AvatarSteps.firstWhere((s) => s >= need, orElse: () => -1);
  if (step < 0) throw ArgumentError('gv2 avatar: image too large');
  final out = Uint8List(step);
  out[0] = 0x03;
  out[1] = 0x01;
  out[2] = _mimeByte(avatar.mime);
  ByteData.sublistView(out).setUint32(3, avatar.image.length, Endian.big);
  out.setAll(_header, avatar.image);
  return out;
}

/// Null unless [plain] is exactly one encoded avatar.
Gv2Avatar? gv2DecodeAvatarPlain(Uint8List plain) {
  if (!gv2AvatarSteps.contains(plain.length) || plain[0] != 0x03 || plain[1] != 0x01) return null;
  final Gv2AvatarMime mime;
  switch (plain[2]) {
    case 1:
      mime = Gv2AvatarMime.jpeg;
    case 2:
      mime = Gv2AvatarMime.png;
    case 3:
      mime = Gv2AvatarMime.webp;
    default:
      return null;
  }
  final length = ByteData.sublistView(plain).getUint32(3, Endian.big);
  if (_header + length > plain.length) return null;
  // The smallest step that fits, and zeros after the image: one encoding only.
  if (gv2AvatarSteps.firstWhere((s) => s >= _header + length) != plain.length) return null;
  for (var i = _header + length; i < plain.length; i++) {
    if (plain[i] != 0) return null;
  }
  return Gv2Avatar(mime: mime, image: Uint8List.fromList(plain.sublist(_header, _header + length)));
}

/// The stored blob: nonce ‖ SecretBox(K_avatar, plaintext).
Uint8List gv2SealAvatar(Uint8List avatarKey, Gv2Avatar avatar) {
  if (avatarKey.length != gv2SymmetricKeyLen) throw ArgumentError('gv2 avatar: key');
  final random = Random.secure();
  final nonce = Uint8List.fromList(List<int>.generate(_nonceLen, (_) => random.nextInt(256)));
  final box = nacl.SecretBox(avatarKey).encrypt(gv2EncodeAvatarPlain(avatar), nonce: nonce);
  return (BytesBuilder(copy: false)
        ..add(nonce)
        ..add(box.cipherText))
      .takeBytes();
}

/// The avatar in a stored blob, or null. Never throws.
Gv2Avatar? gv2OpenAvatar(Uint8List avatarKey, Uint8List stored) {
  if (avatarKey.length != gv2SymmetricKeyLen) return null;
  if (!gv2AvatarSteps.map((s) => s + 40).contains(stored.length)) return null;
  try {
    final plain = nacl.SecretBox(avatarKey).decrypt(nacl.EncryptedMessage(
      nonce: Uint8List.fromList(stored.sublist(0, _nonceLen)),
      cipherText: Uint8List.fromList(stored.sublist(_nonceLen)),
    ));
    return gv2DecodeAvatarPlain(Uint8List.fromList(plain));
  } catch (_) {
    return null;
  }
}

/// What the title's avatarHash holds for the stored blob [stored] of [groupId].
Uint8List gv2AvatarHash(Uint8List groupId, Uint8List stored) {
  if (groupId.length != gv2GroupIdLen) throw ArgumentError('gv2 avatar: groupId');
  return Uint8List.fromList(hash.sha256.convert([..._labelHash, ...groupId, ...stored]).bytes);
}
