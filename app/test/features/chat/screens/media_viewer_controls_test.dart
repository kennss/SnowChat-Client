/// @file        media_viewer_controls_test.dart
/// @description The PDF and image viewers' close button can be seen and used whatever the content: the PDF
///              viewer's controls are in an app bar outside the document, the image viewer's sit on a dark disc
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - main(): the PDF viewer's close / share do not overlap the document and close pops it; the image viewer's
///    close button has an opaque backdrop
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfx/pdfx.dart';
import 'package:snowchat/features/chat/screens/image_viewer_screen.dart';
import 'package:snowchat/features/chat/screens/pdf_viewer_screen.dart';

void main() {
  Future<void> openOver(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => screen)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('the PDF viewer\'s buttons sit outside the document and close pops it', (tester) async {
    // A document that never finishes opening: no platform plugin needed.
    final never = Completer<PdfDocument>();
    await openOver(
      tester,
      PdfViewerScreen(
        pdfPath: 'unused.pdf',
        fileName: 'Letter.pdf',
        openDocument: (_) => never.future,
      ),
    );

    final document = tester.getRect(find.byType(PdfViewPinch));
    final close = tester.getRect(find.byTooltip('Close'));
    final share = tester.getRect(find.byTooltip('Share / Save'));
    expect(close.overlaps(document), isFalse);
    expect(share.overlaps(document), isFalse);
    expect(find.text('Letter.pdf'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(PdfViewerScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('the image viewer\'s close button has an opaque backdrop and closes it', (tester) async {
    await openOver(tester, const ImageViewerScreen(heroTag: 'img', fileName: 'photo.jpg'));

    final button = tester.widget<IconButton>(
      find.ancestor(of: find.byIcon(Icons.close_rounded), matching: find.byType(IconButton)),
    );
    final background = button.style?.backgroundColor?.resolve(<WidgetState>{});
    expect(background, isNotNull);
    expect(background!.a, greaterThan(0.3));

    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ImageViewerScreen), findsNothing);
  });
}
