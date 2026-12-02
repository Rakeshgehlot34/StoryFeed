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
