/// @file        pdf_viewer_screen.dart
/// @description In-app PDF viewer (pdfx PdfViewPinch). Used in place of
///              OpenFilex when a received PDF is in a disappearing-mode
///              conversation, so the file never reaches an external system
///              viewer where the recipient could Save / Share it. Same Tier 1
///              pattern as image_viewer_screen: Share button hidden when
///              message.expiresAt != null.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-05-11
/// @lastUpdated 2026-12-20 (the close and share buttons are in an opaque app bar above the document, the file name its title — white icons drawn over a white page could not be seen; openDocument test seam). Earlier 2026-11-29 (SC-22: the share copy is a ShareTempFiles copy — own folder, attachment
///              protection class, deleted when the share returns)
///
/// @functions
///  - PdfViewerScreen: full-screen PDF viewer StatefulWidget
///  - _PdfViewerScreenState: manages PdfControllerPinch lifecycle and share

library;

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/storage/local_file_protection.dart';
import '../models/message.dart';

class PdfViewerScreen extends StatefulWidget {
  /// The chat message backing this PDF — used to gate Share/Save on
  /// `expiresAt`. May be null for non-chat openings (currently no such
  /// callers, kept optional for symmetry with ImageViewerScreen).
  final Message? message;

  /// Absolute path to the decrypted PDF file on disk.
  final String pdfPath;

  /// Display name shown at the bottom.
  final String fileName;

  const PdfViewerScreen({
    super.key,
    this.message,
    required this.pdfPath,
    required this.fileName,
    @visibleForTesting this.openDocument,
  });

  /// Opens the document at a path; null = [PdfDocument.openFile]. A test
  /// passes its own so no platform plugin is needed.
  final Future<PdfDocument> Function(String path)? openDocument;

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  late final PdfControllerPinch _controller;

  @override
  void initState() {
    super.initState();
    _controller = PdfControllerPinch(
      document: (widget.openDocument ?? PdfDocument.openFile)(widget.pdfPath),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _share() async {
    // Same temp-file pattern as image_viewer_screen so iOS UIActivityViewController
    // exposes PDF-aware share targets ("Save to Files", "Print", etc.) based
    // on extension. Our stored attachments live at snowchat_attachments/{uuid}
    // with no .pdf extension after decryption — iOS would refuse to present
    // PDF actions otherwise.
    final cleanName =
        ShareTempFiles.safeName(widget.fileName, requiredExtension: '.pdf');

    Rect? origin;
    final box = context.findRenderObject() as RenderBox?;
    if (box != null) {
      final size = box.size;
      origin = Rect.fromLTWH(size.width - 64, 32, 48, 48);
    }

    try {
      // SC-22: the copy lives only while the share runs (ShareTempFiles).
      await ShareTempFiles.share(
        name: cleanName,
        sourcePath: widget.pdfPath,
        share: (path) => SharePlus.instance.share(ShareParams(
          files: [XFile(path, name: cleanName, mimeType: 'application/pdf')],
          sharePositionOrigin: origin,
        )),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to share PDF: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // The controls sit in an opaque bar above the document, never on top of
    // it: a PDF page is usually white, and white icons drawn over it could
    // not be seen (2026-12-20, iPad — the close button was there but
    // invisible, so the viewer looked like it had no way out).
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close_rounded, size: 28),
          tooltip: 'Close',
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          widget.fileName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 15),
        ),
        actions: [
          // Tier 1 disappearing protection: hide Share when the backing
          // message has an expiry. Save → permanent copy would defeat the
          // TTL promise.
          if (widget.message?.expiresAt == null)
            IconButton(
              icon: const Icon(Icons.ios_share_rounded, size: 24),
              tooltip: 'Share / Save',
              onPressed: _share,
            ),
        ],
      ),
      body: PdfViewPinch(
        controller: _controller,
        backgroundDecoration: const BoxDecoration(color: Colors.black),
      ),
    );
  }
}
