import 'dart:ui' show Color;

import 'overlay_spec_types.dart';

export 'overlay_spec_types.dart';

/// Specification for text overlay / part messages on exported clips.
class OverlaySpec {
  final PartLabelMode partLabelMode;
  final String template;
  final String? allPartsMessage;
  final OverlayPosition position;
  final double fontSize;
  final int textColorValue;
  final int boxColorValue;
  final bool displayWholeClip;
  final double displayDurationSeconds;
  final bool firstPartMessageEnabled;
  final String firstPartMessage;
  final bool midPartsMessageEnabled;
  final String midPartsMessage;
  final bool lastPartMessageEnabled;
  final String lastPartMessage;
  final OverlayCombineMode combineMode;

  const OverlaySpec({
    PartLabelMode? partLabelMode,
    bool? autoLabel,
    this.template = 'Part {n}/{total}',
    this.allPartsMessage,
    this.position = OverlayPosition.topCenter,
    this.fontSize = 50.0,
    this.textColorValue = 0xFFFFFFFF,
    this.boxColorValue = 0x99000000, // ~60% black
    this.displayWholeClip = true,
    this.displayDurationSeconds = 3.0,
    this.firstPartMessageEnabled = false,
    this.firstPartMessage = 'Watch Till The End!',
    this.midPartsMessageEnabled = false,
    this.midPartsMessage = 'To Be Continued...',
    this.lastPartMessageEnabled = false,
    this.lastPartMessage = 'The End',
    this.combineMode = OverlayCombineMode.together,
  }) : partLabelMode = partLabelMode ??
            (autoLabel != null
                ? (autoLabel ? PartLabelMode.auto : PartLabelMode.never)
                : PartLabelMode.auto);

  /// Backward compatibility getter for legacy boolean autoLabel check.
  bool get autoLabel => partLabelMode != PartLabelMode.never;

  bool get hasAnyProjectOverlay =>
      autoLabel ||
      (allPartsMessage != null && allPartsMessage!.trim().isNotEmpty) ||
      (firstPartMessageEnabled && firstPartMessage.trim().isNotEmpty) ||
      (midPartsMessageEnabled && midPartsMessage.trim().isNotEmpty) ||
      (lastPartMessageEnabled && lastPartMessage.trim().isNotEmpty);

  Color get textColor => Color(textColorValue);
  Color get boxColor => Color(boxColorValue);

  /// Resolves both primary and optional secondary badge text for [partIndex].
  ResolvedOverlayText resolveStructured({
    required int partIndex,
    required int totalParts,
    required String baseName,
    String? specificPartOverride,
    PartLabelOverride perPartOverride = PartLabelOverride.useProjectDefault,
  }) {
    if (perPartOverride == PartLabelOverride.hide) {
      return ResolvedOverlayText.empty;
    }

    // 1. Specific part custom override (highest precedence)
    if (specificPartOverride != null &&
        specificPartOverride.trim().isNotEmpty) {
      return ResolvedOverlayText(
        primaryText: _substituteTokens(
          specificPartOverride.trim(),
          partIndex,
          totalParts,
          baseName,
        ),
      );
    }

    // 2. All parts custom message
    if (allPartsMessage != null && allPartsMessage!.trim().isNotEmpty) {
      return ResolvedOverlayText(
        primaryText: _substituteTokens(
          allPartsMessage!.trim(),
          partIndex,
          totalParts,
          baseName,
        ),
      );
    }

    // 3. Project-level part label vs Part 1..second-last & Last Part messages
    final shouldShowPartLabel = perPartOverride == PartLabelOverride.show ||
        partLabelMode == PartLabelMode.always ||
        (partLabelMode == PartLabelMode.auto && totalParts > 1);
    final partLabelText = (shouldShowPartLabel && template.trim().isNotEmpty)
        ? _substituteTokens(template.trim(), partIndex, totalParts, baseName)
        : null;

    final isFirst = partIndex == 1;
    final isLast = partIndex == totalParts;
    final isMid = !isLast && totalParts >= 2;
    String? sectionRaw;
    if (isLast && lastPartMessageEnabled && lastPartMessage.trim().isNotEmpty) {
      sectionRaw = lastPartMessage.trim();
    } else if (isFirst &&
        firstPartMessageEnabled &&
        firstPartMessage.trim().isNotEmpty) {
      sectionRaw = firstPartMessage.trim();
    } else if (isMid &&
        midPartsMessageEnabled &&
        midPartsMessage.trim().isNotEmpty) {
      sectionRaw = midPartsMessage.trim();
    }
    final sectionText = sectionRaw != null
        ? _substituteTokens(sectionRaw, partIndex, totalParts, baseName)
        : null;

    if (sectionText != null) {
      if (partLabelText != null && combineMode == OverlayCombineMode.together) {
        return ResolvedOverlayText(
          primaryText: partLabelText,
          secondaryText: sectionText,
        );
      }
      return ResolvedOverlayText(primaryText: sectionText);
    }

    if (partLabelText != null) {
      return ResolvedOverlayText(primaryText: partLabelText);
    }
    return ResolvedOverlayText.empty;
  }

  /// Resolves the final primary text for a specific clip part.
  String? resolveText({
    required int partIndex,
    required int totalParts,
    required String baseName,
    String? specificPartOverride,
    PartLabelOverride perPartOverride = PartLabelOverride.useProjectDefault,
  }) {
    return resolveStructured(
      partIndex: partIndex,
      totalParts: totalParts,
      baseName: baseName,
      specificPartOverride: specificPartOverride,
      perPartOverride: perPartOverride,
    ).primaryText;
  }

  static String _substituteTokens(
    String raw,
    int partIndex,
    int totalParts,
    String baseName,
  ) {
    return raw
        .replaceAll('{n}', partIndex.toString())
        .replaceAll('{total}', totalParts.toString())
        .replaceAll('{name}', baseName);
  }

  OverlaySpec copyWith({
    PartLabelMode? partLabelMode,
    bool? autoLabel,
    String? template,
    String? allPartsMessage,
    OverlayPosition? position,
    double? fontSize,
    int? textColorValue,
    int? boxColorValue,
    bool? displayWholeClip,
    double? displayDurationSeconds,
    bool? firstPartMessageEnabled,
    String? firstPartMessage,
    bool? midPartsMessageEnabled,
    String? midPartsMessage,
    bool? lastPartMessageEnabled,
    String? lastPartMessage,
    OverlayCombineMode? combineMode,
  }) {
    PartLabelMode resolvedMode = partLabelMode ?? this.partLabelMode;
    if (partLabelMode == null && autoLabel != null) {
      resolvedMode = autoLabel ? PartLabelMode.auto : PartLabelMode.never;
    }

    return OverlaySpec(
      partLabelMode: resolvedMode,
      template: template ?? this.template,
      allPartsMessage: allPartsMessage ?? this.allPartsMessage,
      position: position ?? this.position,
      fontSize: fontSize ?? this.fontSize,
      textColorValue: textColorValue ?? this.textColorValue,
      boxColorValue: boxColorValue ?? this.boxColorValue,
      displayWholeClip: displayWholeClip ?? this.displayWholeClip,
      displayDurationSeconds:
          displayDurationSeconds ?? this.displayDurationSeconds,
      firstPartMessageEnabled:
          firstPartMessageEnabled ?? this.firstPartMessageEnabled,
      firstPartMessage: firstPartMessage ?? this.firstPartMessage,
      midPartsMessageEnabled:
          midPartsMessageEnabled ?? this.midPartsMessageEnabled,
      midPartsMessage: midPartsMessage ?? this.midPartsMessage,
      lastPartMessageEnabled:
          lastPartMessageEnabled ?? this.lastPartMessageEnabled,
      lastPartMessage: lastPartMessage ?? this.lastPartMessage,
      combineMode: combineMode ?? this.combineMode,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OverlaySpec &&
          runtimeType == other.runtimeType &&
          partLabelMode == other.partLabelMode &&
          template == other.template &&
          allPartsMessage == other.allPartsMessage &&
          position == other.position &&
          fontSize == other.fontSize &&
          textColorValue == other.textColorValue &&
          boxColorValue == other.boxColorValue &&
          displayWholeClip == other.displayWholeClip &&
          displayDurationSeconds == other.displayDurationSeconds &&
          firstPartMessageEnabled == other.firstPartMessageEnabled &&
          firstPartMessage == other.firstPartMessage &&
          midPartsMessageEnabled == other.midPartsMessageEnabled &&
          midPartsMessage == other.midPartsMessage &&
          lastPartMessageEnabled == other.lastPartMessageEnabled &&
          lastPartMessage == other.lastPartMessage &&
          combineMode == other.combineMode;

  @override
  int get hashCode => Object.hash(
        partLabelMode,
        template,
        allPartsMessage,
        position,
        fontSize,
        textColorValue,
        boxColorValue,
        displayWholeClip,
        displayDurationSeconds,
        firstPartMessageEnabled,
        firstPartMessage,
        midPartsMessageEnabled,
        midPartsMessage,
        lastPartMessageEnabled,
        lastPartMessage,
        combineMode,
      );
}
