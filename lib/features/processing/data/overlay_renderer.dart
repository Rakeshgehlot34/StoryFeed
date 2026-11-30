import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../split_config/domain/models/overlay_spec.dart';

/// Renders styled text overlays into crisp, transparent PNGs using Flutter's native 2D canvas.
/// Guarantees universal Unicode, emoji, and script support without host font dependencies.
class OverlayRenderer {
  OverlayRenderer._();

  /// Renders [text] and optional [secondaryText] onto a transparent canvas of
  /// size [width] x [height] and writes the composite PNG to [outputPath].
  static Future<String> renderToPngFile({
    required String text,
    String? secondaryText,
    OverlayPosition? secondaryPosition,
    required int width,
    required int height,
    required OverlaySpec overlaySpec,
    required String outputPath,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    if (text.trim().isNotEmpty) {
      _drawPill(
        canvas: canvas,
        text: text.trim(),
        width: width,
        height: height,
        position: overlaySpec.position,
        overlaySpec: overlaySpec,
      );
    }

    if (secondaryText != null && secondaryText.trim().isNotEmpty) {
      _drawPill(
        canvas: canvas,
        text: secondaryText.trim(),
        width: width,
        height: height,
        position:
            secondaryPosition ?? overlaySpec.position.oppositeVerticalPosition,
        overlaySpec: overlaySpec,
      );
    }

    // Convert picture to image and encode to PNG
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);

    if (byteData == null) {
      throw StateError('Failed to encode overlay image to PNG byte data.');
    }

    final Uint8List pngBytes = byteData.buffer.asUint8List();
    final file = File(outputPath);
    await file.writeAsBytes(pngBytes, flush: true);
    return outputPath;
  }

  static void _drawPill({
    required ui.Canvas canvas,
    required String text,
    required int width,
    required int height,
    required OverlayPosition position,
    required OverlaySpec overlaySpec,
  }) {
    final paragraphStyle = ui.ParagraphStyle(
      textAlign: ui.TextAlign.center,
      textDirection: ui.TextDirection.ltr,
      maxLines: 3,
    );

    final textStyle = ui.TextStyle(
      color: overlaySpec.textColor,
      fontSize: overlaySpec.fontSize,
      fontWeight: ui.FontWeight.bold,
      shadows: const [
        ui.Shadow(
          color: ui.Color(0x80000000),
          offset: ui.Offset(2, 2),
          blurRadius: 4,
        ),
      ],
    );

    final builder = ui.ParagraphBuilder(paragraphStyle)
      ..pushStyle(textStyle)
      ..addText(text);

    final maxTextWidth = width * 0.82;
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: maxTextWidth));

    // When text wraps to multiple lines, constrain box width to maxTextWidth.
    final textWidth =
        paragraph.maxIntrinsicWidth.clamp(1.0, maxTextWidth).toDouble();
    final textHeight = paragraph.height;

    // Relayout paragraph tightly so centered multi-line glyphs align inside box.
    final alignedBuilder = ui.ParagraphBuilder(paragraphStyle)
      ..pushStyle(textStyle)
      ..addText(text);
    final alignedParagraph = alignedBuilder.build()
      ..layout(ui.ParagraphConstraints(width: textWidth));

    const horizontalPadding = 32.0;
    const verticalPadding = 16.0;

    final targetY = (height * position.yOffsetFraction).clamp(
      verticalPadding + 16.0,
      height - textHeight - verticalPadding - 16.0,
    );

    final double targetX;
    if (position == OverlayPosition.topLeft ||
        position == OverlayPosition.bottomLeft) {
      targetX = horizontalPadding + 16.0;
    } else if (position == OverlayPosition.topRight ||
        position == OverlayPosition.bottomRight) {
      targetX = width - textWidth - horizontalPadding - 16.0;
    } else {
      targetX = (width - textWidth) / 2.0;
    }

    final boxRect = ui.Rect.fromLTWH(
      targetX - horizontalPadding,
      targetY - verticalPadding,
      textWidth + (horizontalPadding * 2),
      textHeight + (verticalPadding * 2),
    );

    final boxPaint = ui.Paint()
      ..color = overlaySpec.boxColor
      ..style = ui.PaintingStyle.fill;

    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        boxRect,
        ui.Radius.circular((verticalPadding * 2).clamp(16.0, 28.0)),
      ),
      boxPaint,
    );

    canvas.drawParagraph(alignedParagraph, ui.Offset(targetX, targetY));
  }
}
