import '../../split_config/domain/models/background_spec.dart';
import '../../split_config/domain/models/canvas_spec.dart';
import '../../split_config/domain/models/clip_plan.dart';
import '../../split_config/domain/models/fit_layout.dart';
import '../../split_config/domain/models/overlay_spec.dart';
import '../../split_config/domain/models/split_config.dart';
import '../../split_config/domain/models/trim_range.dart';

/// Pure Dart JSON codec for [SplitConfig] and [ClipPlan] so resumed or retried
/// export jobs restore resolution, canvas, background, trim, and dual overlays faithfully.
class ExportConfigSerializer {
  ExportConfigSerializer._();

  static Map<String, Object?> splitConfigToJson(SplitConfig config) => {
        'targetDurationSeconds': config.targetDurationSeconds,
        'mode': config.mode.name,
        'canvasFormat': config.canvasSpec.format.name,
        'canvasResolution': config.canvasSpec.resolution.name,
        'bgType': config.backgroundSpec.type.name,
        'bgColorValue': config.backgroundSpec is SolidColorBackgroundSpec
            ? (config.backgroundSpec as SolidColorBackgroundSpec).colorValue
            : null,
        'bgImagePath': config.backgroundSpec is ImageBackgroundSpec
            ? (config.backgroundSpec as ImageBackgroundSpec).imagePath
            : null,
        'overlaySpec': overlaySpecToJson(config.overlaySpec),
        'cropToFill': config.cropToFill,
        'mergeShortTrailingClip': config.mergeShortTrailingClip,
        'trimStartSeconds': config.trimRange?.startSeconds,
        'trimEndSeconds': config.trimRange?.endSeconds,
        'customBaseName': config.customBaseName,
        'verticalPosition': config.verticalPosition.name,
        'verticalOffsetFraction': config.verticalOffsetFraction,
        'singlePartFileNameMode': config.singlePartFileNameMode.name,
      };

  static SplitConfig splitConfigFromJson(Map<String, Object?> json) {
    final mode = SplitMode.values.firstWhere(
      (e) => e.name == json['mode'],
      orElse: () => SplitMode.precise,
    );
    final canvasFormat = CanvasFormat.values.firstWhere(
      (e) => e.name == json['canvasFormat'],
      orElse: () => CanvasFormat.shorts916,
    );
    final canvasResolution = CanvasResolution.values.firstWhere(
      (e) => e.name == json['canvasResolution'],
      orElse: () => CanvasResolution.standard1080p,
    );
    final bgSpec = _backgroundFromJson(json);
    final overlayRaw = json['overlaySpec'];
    final overlaySpec = overlayRaw is Map<String, Object?>
        ? overlaySpecFromJson(overlayRaw)
        : (overlayRaw is Map
            ? overlaySpecFromJson(Map<String, Object?>.from(overlayRaw))
            : const OverlaySpec());

    final trimStart = (json['trimStartSeconds'] as num?)?.toDouble();
    final trimEnd = (json['trimEndSeconds'] as num?)?.toDouble();
    final trimRange =
        (trimStart != null && trimEnd != null && trimEnd > trimStart)
            ? TrimRange(startSeconds: trimStart, endSeconds: trimEnd)
            : null;

    final vertPos = VerticalPosition.values.firstWhere(
      (e) => e.name == json['verticalPosition'],
      orElse: () => VerticalPosition.center,
    );
    final fileNameMode = SinglePartFileNameMode.values.firstWhere(
      (e) => e.name == json['singlePartFileNameMode'],
      orElse: () => SinglePartFileNameMode.keepPartSuffix,
    );

    return SplitConfig(
      targetDurationSeconds:
          (json['targetDurationSeconds'] as num?)?.toInt() ?? 60,
      mode: mode,
      canvasSpec:
          CanvasSpec(format: canvasFormat, resolution: canvasResolution),
      backgroundSpec: bgSpec,
      overlaySpec: overlaySpec,
      cropToFill: json['cropToFill'] as bool? ?? false,
      mergeShortTrailingClip: json['mergeShortTrailingClip'] as bool? ?? true,
      trimRange: trimRange,
      customBaseName: json['customBaseName'] as String?,
      verticalPosition: vertPos,
      verticalOffsetFraction:
          (json['verticalOffsetFraction'] as num?)?.toDouble() ?? 0.0,
      singlePartFileNameMode: fileNameMode,
    );
  }

  static Map<String, Object?> overlaySpecToJson(OverlaySpec spec) => {
        'partLabelMode': spec.partLabelMode.name,
        'template': spec.template,
        'allPartsMessage': spec.allPartsMessage,
        'position': spec.position.name,
        'fontSize': spec.fontSize,
        'textColorValue': spec.textColorValue,
        'boxColorValue': spec.boxColorValue,
        'displayWholeClip': spec.displayWholeClip,
        'displayDurationSeconds': spec.displayDurationSeconds,
        'firstPartMessageEnabled': spec.firstPartMessageEnabled,
        'firstPartMessage': spec.firstPartMessage,
        'midPartsMessageEnabled': spec.midPartsMessageEnabled,
        'midPartsMessage': spec.midPartsMessage,
        'lastPartMessageEnabled': spec.lastPartMessageEnabled,
        'lastPartMessage': spec.lastPartMessage,
        'combineMode': spec.combineMode.name,
      };

  static OverlaySpec overlaySpecFromJson(Map<String, Object?> json) {
    final partLabelMode = PartLabelMode.values.firstWhere(
      (e) => e.name == json['partLabelMode'],
      orElse: () => PartLabelMode.auto,
    );
    final pos = OverlayPosition.values.firstWhere(
      (e) => e.name == json['position'],
      orElse: () => OverlayPosition.topCenter,
    );
    final combine = OverlayCombineMode.values.firstWhere(
      (e) => e.name == json['combineMode'],
      orElse: () => OverlayCombineMode.together,
    );
    return OverlaySpec(
      partLabelMode: partLabelMode,
      template: json['template'] as String? ?? 'Part {n}/{total}',
      allPartsMessage: json['allPartsMessage'] as String?,
      position: pos,
      fontSize: (json['fontSize'] as num?)?.toDouble() ?? 50.0,
      textColorValue: (json['textColorValue'] as num?)?.toInt() ?? 0xFFFFFFFF,
      boxColorValue: (json['boxColorValue'] as num?)?.toInt() ?? 0x99000000,
      displayWholeClip: json['displayWholeClip'] as bool? ?? true,
      displayDurationSeconds:
          (json['displayDurationSeconds'] as num?)?.toDouble() ?? 3.0,
      firstPartMessageEnabled:
          json['firstPartMessageEnabled'] as bool? ?? false,
      firstPartMessage:
          json['firstPartMessage'] as String? ?? 'Watch Till The End!',
      midPartsMessageEnabled: json['midPartsMessageEnabled'] as bool? ?? false,
      midPartsMessage:
          json['midPartsMessage'] as String? ?? 'To Be Continued...',
      lastPartMessageEnabled: json['lastPartMessageEnabled'] as bool? ?? false,
      lastPartMessage: json['lastPartMessage'] as String? ?? 'The End',
      combineMode: combine,
    );
  }

  static Map<String, Object?> clipPlanToJson(ClipPlan plan) => {
        'baseName': plan.baseName,
        'sourceDurationSeconds': plan.sourceDurationSeconds,
        'cropToFill': plan.cropToFill,
        'canvasFormat': plan.canvasSpec.format.name,
        'canvasResolution': plan.canvasSpec.resolution.name,
        'bgType': plan.backgroundSpec.type.name,
        'bgColorValue': plan.backgroundSpec is SolidColorBackgroundSpec
            ? (plan.backgroundSpec as SolidColorBackgroundSpec).colorValue
            : null,
        'bgImagePath': plan.backgroundSpec is ImageBackgroundSpec
            ? (plan.backgroundSpec as ImageBackgroundSpec).imagePath
            : null,
        'overlaySpec': overlaySpecToJson(plan.overlaySpec),
        'trimStartSeconds': plan.trimRange.startSeconds,
        'trimEndSeconds': plan.trimRange.endSeconds,
        'verticalPosition': plan.verticalPosition.name,
        'verticalOffsetFraction': plan.verticalOffsetFraction,
        'singlePartFileNameMode': plan.singlePartFileNameMode.name,
        'items': plan.items.map(_planItemToJson).toList(),
      };

  static ClipPlan? clipPlanFromJson(Map<String, Object?>? json) {
    if (json == null) return null;
    final rawItems = json['items'];
    if (rawItems is! List) return null;

    final items = <ClipPlanItem>[];
    for (final entry in rawItems) {
      if (entry is Map) {
        items.add(_planItemFromJson(Map<String, Object?>.from(entry)));
      }
    }
    if (items.isEmpty) return null;

    final canvasFormat = CanvasFormat.values.firstWhere(
      (e) => e.name == json['canvasFormat'],
      orElse: () => CanvasFormat.shorts916,
    );
    final canvasResolution = CanvasResolution.values.firstWhere(
      (e) => e.name == json['canvasResolution'],
      orElse: () => CanvasResolution.standard1080p,
    );
    final overlayRaw = json['overlaySpec'];
    final overlaySpec = overlayRaw is Map
        ? overlaySpecFromJson(Map<String, Object?>.from(overlayRaw))
        : const OverlaySpec();
    final trimStart = (json['trimStartSeconds'] as num?)?.toDouble() ?? 0.0;
    final trimEnd =
        (json['trimEndSeconds'] as num?)?.toDouble() ?? items.last.endSeconds;
    final vertPos = VerticalPosition.values.firstWhere(
      (e) => e.name == json['verticalPosition'],
      orElse: () => VerticalPosition.center,
    );
    final fileNameMode = SinglePartFileNameMode.values.firstWhere(
      (e) => e.name == json['singlePartFileNameMode'],
      orElse: () => SinglePartFileNameMode.keepPartSuffix,
    );

    return ClipPlan(
      items: items,
      canvasSpec:
          CanvasSpec(format: canvasFormat, resolution: canvasResolution),
      backgroundSpec: _backgroundFromJson(json),
      overlaySpec: overlaySpec,
      cropToFill: json['cropToFill'] as bool? ?? false,
      baseName: json['baseName'] as String? ?? 'short',
      sourceDurationSeconds:
          (json['sourceDurationSeconds'] as num?)?.toDouble() ?? trimEnd,
      trimRange: TrimRange(
        startSeconds: trimStart,
        endSeconds: trimEnd > trimStart ? trimEnd : trimStart + 1.0,
      ),
      verticalPosition: vertPos,
      verticalOffsetFraction:
          (json['verticalOffsetFraction'] as num?)?.toDouble() ?? 0.0,
      singlePartFileNameMode: fileNameMode,
    );
  }

  static Map<String, Object?> _planItemToJson(ClipPlanItem item) => {
        'index': item.index,
        'startSeconds': item.startSeconds,
        'endSeconds': item.endSeconds,
        'formattedName': item.formattedName,
        'customMessage': item.customMessage,
        'resolvedMessage': item.resolvedMessage,
        'resolvedSecondaryMessage': item.resolvedSecondaryMessage,
        'isMergedTrailing': item.isMergedTrailing,
        'partLabelOverride': item.partLabelOverride.name,
      };

  static ClipPlanItem _planItemFromJson(Map<String, Object?> json) {
    final override = PartLabelOverride.values.firstWhere(
      (e) => e.name == json['partLabelOverride'],
      orElse: () => PartLabelOverride.useProjectDefault,
    );
    return ClipPlanItem(
      index: (json['index'] as num).toInt(),
      startSeconds: (json['startSeconds'] as num).toDouble(),
      endSeconds: (json['endSeconds'] as num).toDouble(),
      formattedName: json['formattedName'] as String? ?? 'clip.mp4',
      customMessage: json['customMessage'] as String?,
      resolvedMessage: json['resolvedMessage'] as String?,
      resolvedSecondaryMessage: json['resolvedSecondaryMessage'] as String?,
      isMergedTrailing: json['isMergedTrailing'] as bool? ?? false,
      partLabelOverride: override,
    );
  }

  static BackgroundSpec _backgroundFromJson(Map<String, Object?> json) {
    final bgType = json['bgType'] as String?;
    if (bgType == BackgroundType.blur.name) {
      return const BlurBackgroundSpec();
    }
    if (bgType == BackgroundType.image.name) {
      final path = json['bgImagePath'] as String?;
      if (path != null && path.isNotEmpty) {
        return ImageBackgroundSpec(imagePath: path);
      }
    }
    final color = (json['bgColorValue'] as num?)?.toInt() ?? 0xFFFFFFFF;
    return SolidColorBackgroundSpec(colorValue: color);
  }
}
