import 'dart:ui' show Color;

/// Mode controlling whether automatic part numbering labels are rendered on clips.
enum PartLabelMode {
  auto,
  always,
  never;

  String get label => switch (this) {
        PartLabelMode.auto => 'Auto',
        PartLabelMode.always => 'Always',
        PartLabelMode.never => 'Never',
      };

  String get description => switch (this) {
        PartLabelMode.auto => 'Show on multi-part videos; hide on 1 short',
        PartLabelMode.always => 'Show on every clip (including single short)',
        PartLabelMode.never => 'Never add auto part label',
      };
}

/// Per-part label override setting allowing individual parts in Plan Review to show/hide.
enum PartLabelOverride {
  useProjectDefault,
  show,
  hide;

  String get label => switch (this) {
        PartLabelOverride.useProjectDefault => 'Use project setting',
        PartLabelOverride.show => 'Show label on this part',
        PartLabelOverride.hide => 'Hide label on this part',
      };
}

/// How project part labels (`Part {n}/{total}`) combine with section messages
/// (`To Be Continued...` / `The End`).
enum OverlayCombineMode {
  together,
  replace;

  String get label => switch (this) {
        OverlayCombineMode.together => 'Show Both (Top + Bottom)',
        OverlayCombineMode.replace => 'Replace Part Label',
      };
}

/// Resolved overlay pill texts for a single clip part.
class ResolvedOverlayText {
  final String? primaryText;
  final String? secondaryText;

  const ResolvedOverlayText({this.primaryText, this.secondaryText});

  static const ResolvedOverlayText empty = ResolvedOverlayText();

  bool get isEmpty =>
      (primaryText == null || primaryText!.isEmpty) &&
      (secondaryText == null || secondaryText!.isEmpty);

  String? get combinedDisplay {
    final p = primaryText?.trim();
    final s = secondaryText?.trim();
    if (p != null && p.isNotEmpty && s != null && s.isNotEmpty) {
      return '$p • $s';
    }
    if (p != null && p.isNotEmpty) return p;
    if (s != null && s.isNotEmpty) return s;
    return null;
  }
}

/// Naming mode for single-part output exports.
enum SinglePartFileNameMode {
  keepPartSuffix,
  originalNameOnly;

  String get label => switch (this) {
        SinglePartFileNameMode.keepPartSuffix => 'Keep _part_001 suffix',
        SinglePartFileNameMode.originalNameOnly => 'Use original name only',
      };
}

/// Position of text overlay on canvas, strictly honoring YouTube Shorts safe zones.
enum OverlayPosition {
  topCenter,
  topLeft,
  topRight,
  center,
  bottomCenter,
  bottomLeft,
  bottomRight;

  // Backward compatibility aliases
  static const OverlayPosition top = OverlayPosition.topCenter;
  static const OverlayPosition bottom = OverlayPosition.bottomCenter;

  String get label => switch (this) {
        OverlayPosition.topCenter => 'Top Center',
        OverlayPosition.topLeft => 'Top Left',
        OverlayPosition.topRight => 'Top Right',
        OverlayPosition.center => 'Center',
        OverlayPosition.bottomCenter => 'Bottom Center',
        OverlayPosition.bottomLeft => 'Bottom Left',
        OverlayPosition.bottomRight => 'Bottom Right',
      };

  /// Vertical fractional offset (0.0 to 1.0) on canvas
  /// 0.14 = Top safe margin (below search/top bar)
  /// 0.50 = Middle of canvas
  /// 0.78 = Bottom safe margin (above title, sound pill, and action buttons)
  double get yOffsetFraction => switch (this) {
        OverlayPosition.topLeft ||
        OverlayPosition.topCenter ||
        OverlayPosition.topRight =>
          0.14,
        OverlayPosition.center => 0.50,
        OverlayPosition.bottomLeft ||
        OverlayPosition.bottomCenter ||
        OverlayPosition.bottomRight =>
          0.78,
      };

  /// Horizontal fractional center offset (0.0 to 1.0) on canvas
  double get xOffsetFraction => switch (this) {
        OverlayPosition.topLeft || OverlayPosition.bottomLeft => 0.10,
        OverlayPosition.topCenter ||
        OverlayPosition.center ||
        OverlayPosition.bottomCenter =>
          0.50,
        OverlayPosition.topRight || OverlayPosition.bottomRight => 0.90,
      };

  /// Opposite vertical safe-zone used when rendering dual primary + secondary badges.
  OverlayPosition get oppositeVerticalPosition => switch (this) {
        OverlayPosition.bottomLeft ||
        OverlayPosition.bottomCenter ||
        OverlayPosition.bottomRight =>
          OverlayPosition.topCenter,
        _ => OverlayPosition.bottomCenter,
      };
}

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

    final isLast = partIndex == totalParts;
    final isMid = !isLast && totalParts >= 2;
    String? sectionRaw;
    if (isLast && lastPartMessageEnabled && lastPartMessage.trim().isNotEmpty) {
      sectionRaw = lastPartMessage.trim();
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
        midPartsMessageEnabled,
        midPartsMessage,
        lastPartMessageEnabled,
        lastPartMessage,
        combineMode,
      );
}
