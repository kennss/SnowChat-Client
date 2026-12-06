/// @file        link_preview_widget.dart
/// @description The link preview card (SC-39, design 2026-11-30-audit-1130-fixes §2.1): drawn only from the preview
///              that came inside the message — this device never fetches anything for it. Also the card above the
///              input while a preview is built for the message being written.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-30
/// @lastUpdated 2026-12-01 (SC-39 §2.1: the receiver-side fetch is gone — no http.get of the URL, no Image.network of
///              its og:image; LinkPreviewCard draws a LinkPreview that passed LinkPreview.accept; the host line is the
///              host of the url (never the sender's siteName); the thumbnail's size is read from its header first and
///              it is decoded with a size bound (no decompression bomb), a card without image when there is none;
///              LinkPreviewComposerBar shows the draft above the input). Earlier 2026-04-26 (header English translation;
///              previous: 2026-03-30)
///
/// @functions
///  - LinkPreviewCard: the card of a preview; a tap opens its url (a link written in the message body)
///  - LinkPreviewComposerBar: the preview of the message being written (building / ready, with a close button)
///  - _Thumbnail: the bounded decode of the preview's JPEG
///
/// Notes:
///  - _Thumbnail reads width and height with ui.ImageDescriptor.encoded before decoding; an image over
///    maxThumbnailPixels is not decoded (the card shows without it), and the decode targets at most
///    thumbnailDecodeSide pixels on the longest side.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/link_preview/link_preview.dart';
import '../../../shared/constants/colors.dart';
import '../providers/link_preview_draft.dart';

/// The largest thumbnail decoded (width × height from its header).
const int maxThumbnailPixels = 1024 * 1024;

/// The longest side a thumbnail is decoded to.
const int thumbnailDecodeSide = 320;

class LinkPreviewCard extends StatelessWidget {
  final LinkPreview preview;

  /// Shown at the card's end (the composer's close button).
  final Widget? trailing;

  /// Whether a tap opens the link (not in the composer).
  final bool openOnTap;

  const LinkPreviewCard({
    super.key,
    required this.preview,
    this.trailing,
    this.openOnTap = true,
  });

  Future<void> _open() async {
    final uri = Uri.tryParse(preview.url);
    if (uri == null || uri.scheme != 'https') return;
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = preview.image;
    final card = Container(
      margin: const EdgeInsets.only(top: 6),
      decoration: BoxDecoration(
        color: SnowColors.surfaceLight,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SnowColors.divider, width: 0.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (image != null) _Thumbnail(jpeg: image),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (preview.siteName != null)
                    Text(
                      preview.siteName!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: SnowColors.textSecondary,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  if (preview.title != null)
                    Text(
                      preview.title!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: SnowColors.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  if (preview.description != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      preview.description!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: SnowColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  // The host of the url itself — never the sender's siteName.
                  Text(
                    preview.host,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: SnowColors.textTertiary,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
    if (!openOnTap) return card;
    return GestureDetector(onTap: _open, child: card);
  }
}

/// The preview's JPEG, decoded only after its header said it is small
/// enough, and only to [thumbnailDecodeSide]. Nothing (the card goes on
/// without it) when it cannot be decoded or is too large.
class _Thumbnail extends StatefulWidget {
  final Uint8List jpeg;
  const _Thumbnail({required this.jpeg});

  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  ui.Image? _image;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_decode());
  }

  Future<void> _decode() async {
    ui.Image? image;
    try {
      image = await _boundedDecode(widget.jpeg);
    } catch (_) {
      image = null;
    }
    if (!mounted) {
      image?.dispose();
      return;
    }
    setState(() {
      _image = image;
      _failed = image == null;
    });
  }

  static Future<ui.Image?> _boundedDecode(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width;
      final h = descriptor.height;
      if (w <= 0 || h <= 0 || w * h > maxThumbnailPixels) return null;
      final longest = w > h ? w : h;
      final scale = longest > thumbnailDecodeSide ? thumbnailDecodeSide / longest : 1.0;
      codec = await descriptor.instantiateCodec(
        targetWidth: (w * scale).round().clamp(1, thumbnailDecodeSide),
        targetHeight: (h * scale).round().clamp(1, thumbnailDecodeSide),
      );
      return (await codec.getNextFrame()).image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const SizedBox.shrink();
    return SizedBox(
      width: 64,
      height: 64,
      child: _image == null
          ? const ColoredBox(color: SnowColors.surfaceVariant)
          : RawImage(image: _image, width: 64, height: 64, fit: BoxFit.cover),
    );
  }
}

/// The link preview of the message being written: a thin bar while it is
/// built, the card (with a close button) once it is ready, nothing else.
class LinkPreviewComposerBar extends StatelessWidget {
  final LinkPreviewDraft draft;
  const LinkPreviewComposerBar({super.key, required this.draft});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) {
        final ready = draft.ready;
        if (ready != null) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: LinkPreviewCard(
              preview: ready,
              openOnTap: false,
              trailing: IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                color: SnowColors.textTertiary,
                tooltip: 'Remove link preview',
                onPressed: draft.dismiss,
              ),
            ),
          );
        }
        if (draft.loading) {
          return const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: SizedBox(
              height: 2,
              child: LinearProgressIndicator(
                backgroundColor: SnowColors.surfaceLight,
                color: SnowColors.primaryDim,
              ),
            ),
          );
        }
        return const SizedBox.shrink();
      },
    );
  }
}
