import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/constants.dart';
import '../../output/domain/models/exported_clip.dart';
import '../../processing/domain/video_processor.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';
import '../domain/youtube_schedule_calculator.dart';

/// Persists, restores, schedules, and patches YouTube upload queue items.
class YouTubeQueuePersistence {
  const YouTubeQueuePersistence();

  /// Derives canonical series title, restores saved edits, and applies schedule.
  Future<({String seriesTitle, List<YouTubePublishItem> items})>
      prepareInitialQueue({
    required List<ExportedClip> clips,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    String? seriesBaseName,
  }) async {
    final firstName = clips.isNotEmpty ? clips.first.fileName : 'ShortsSeries';
    final derivedBase = firstName.replaceFirst(RegExp(r'_part_\d+.*$'), '');
    final seriesLabel =
        (seriesBaseName != null && seriesBaseName.trim().isNotEmpty)
            ? seriesBaseName.trim()
            : derivedBase;

    final savedByName = await loadSavedByClipName();
    final nextCadence = cadence.copyWith(seriesTitle: seriesLabel);
    final defaults = buildFallbackItems(
      clips: clips,
      seriesLabel: seriesLabel,
      cadence: nextCadence,
      playlistUrl: playlistUrl,
    );
    final restored =
        defaults.map((it) => savedByName[it.clipName] ?? it).toList();
    final scheduled = applyScheduleToItems(
      items: restored,
      cadence: nextCadence,
    );
    return (seriesTitle: seriesLabel, items: scheduled);
  }

  /// Builds initial publish queue items using format-aware smart SEO defaults cleanly.
  List<YouTubePublishItem> buildFallbackItems({
    required List<ExportedClip> clips,
    required String seriesLabel,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
  }) {
    return clips.map((clip) {
      final durationSec = clip.duration.inMilliseconds / 1000.0;
      final isShort = YouTubeMetadataNormalizer.resolveIsShort(
        cadence.videoFormat,
        durationSeconds: durationSec,
      );
      final fallback = YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: seriesLabel,
        partIndex: clip.partIndex,
        totalParts: clips.length,
        niche: cadence.niche,
        language: cadence.language,
        audioLanguage: cadence.defaultAudioLanguage,
        playlistUrl: playlistUrl,
        isShort: isShort,
      );
      return YouTubePublishItem(
        partIndex: clip.partIndex,
        totalParts: clips.length,
        clipPath: clip.path,
        clipName: clip.fileName,
        durationSeconds: durationSec,
        title: fallback.title,
        description: fallback.description,
        tags: fallback.tags,
        categoryId: cadence.defaultCategoryId.isNotEmpty
            ? cadence.defaultCategoryId
            : fallback.categoryId,
        defaultLanguage: fallback.defaultLanguage,
        defaultAudioLanguage: fallback.defaultAudioLanguage,
        pinnedComment: fallback.pinnedComment,
        aiSource: 'template',
      );
    }).toList();
  }

  /// Applies staggered schedule slots onto unpublished items without manual overrides.
  List<YouTubePublishItem> applyScheduleToItems({
    required List<YouTubePublishItem> items,
    required ScheduleCadenceConfig cadence,
  }) {
    final pendingIndices = <int>[];
    for (var i = 0; i < items.length; i++) {
      if (items[i].status != YouTubeItemStatus.published) {
        pendingIndices.add(i);
      }
    }
    final slots = YouTubeScheduleCalculator.computeTimestamps(
      count: pendingIndices.length,
      config: cadence,
    );
    final updated = List<YouTubePublishItem>.from(items);
    for (var pos = 0; pos < pendingIndices.length; pos++) {
      final item = updated[pendingIndices[pos]];
      if (item.publishModeOverride == null) {
        updated[pendingIndices[pos]] = item.copyWith(publishAtUtc: slots[pos]);
      }
    }
    return updated;
  }

  /// Normalizes and applies an edited [YouTubeItemPatch] onto matching queue entry.
  List<YouTubePublishItem> applyPatchToItems({
    required List<YouTubePublishItem> items,
    required int partIndex,
    required YouTubeItemPatch patch,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
  }) {
    return items.map((it) {
      if (it.partIndex != partIndex) return it;
      final withFmt = it.copyWith(
        videoFormatOverride: () => patch.videoFormatOverride,
      );
      final norm = YouTubeMetadataNormalizer.normalize(
        rawTitle: patch.title,
        rawDescription: patch.description,
        rawTags: patch.tags,
        categoryId: patch.categoryId,
        seriesTitle: cadence.seriesTitle,
        partIndex: it.partIndex,
        totalParts: it.totalParts,
        playlistUrl: playlistUrl,
        isShort: withFmt.resolveIsShort(cadence),
        defaultLanguage: patch.defaultLanguage,
        defaultAudioLanguage: patch.defaultAudioLanguage,
        pinnedComment: patch.pinnedComment,
        containsSyntheticMedia:
            patch.containsSyntheticMedia ?? cadence.containsSyntheticMedia,
        source: it.aiSource,
      );
      return withFmt.copyWith(
        title: norm.title,
        description: norm.description,
        tags: norm.tags,
        categoryId: norm.categoryId,
        defaultLanguage: patch.defaultLanguage,
        defaultAudioLanguage: patch.defaultAudioLanguage,
        publishModeOverride: () => patch.publishModeOverride,
        licenseOverride: () => patch.licenseOverride,
        recordingDate: patch.recordingDate,
        madeForKids: () => patch.madeForKids,
        containsSyntheticMedia: () => patch.containsSyntheticMedia,
        hasPaidPromotion: () => patch.hasPaidPromotion,
        embeddable: () => patch.embeddable,
        publicStatsViewable: () => patch.publicStatsViewable,
        notifySubscribers: () => patch.notifySubscribers,
        customThumbnailPath: patch.customThumbnailPath,
        pinnedComment: patch.pinnedComment,
        publishAtUtc: patch.publishAtUtc.trim(),
      );
    }).toList();
  }

  /// Resolves missing video dimensions on existing local clip paths for Auto format detection.
  Future<List<YouTubePublishItem>> probeMissingDimensions(
    List<YouTubePublishItem> items,
    VideoProcessor processor,
  ) async {
    var changed = false;
    final updated = List<YouTubePublishItem>.from(items);
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.width > 0 && item.height > 0) continue;
      if (item.clipPath.isEmpty || !await File(item.clipPath).exists()) {
        continue;
      }
      try {
        final meta = await processor.getMetadata(item.clipPath);
        if (meta.width > 0 && meta.height > 0) {
          updated[i] = item.copyWith(width: meta.width, height: meta.height);
          changed = true;
        }
      } catch (_) {}
    }
    return changed ? updated : const [];
  }

  Future<void> saveCheckpoint({
    required String seriesTitle,
    required String playlistId,
    required String playlistUrl,
    required List<YouTubePublishItem> items,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        AppConstants.prefKeyYouTubePublishQueue,
        jsonEncode({
          'seriesTitle': seriesTitle,
          'playlistId': playlistId,
          'playlistUrl': playlistUrl,
          'items': items.map((e) => e.toJson()).toList(),
        }),
      );
    } catch (_) {}
  }

  Future<Map<String, YouTubePublishItem>> loadSavedByClipName() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefKeyYouTubePublishQueue);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final rawItems = decoded['items'];
      if (rawItems is! List) return const {};
      final out = <String, YouTubePublishItem>{};
      for (final entry in rawItems) {
        if (entry is Map) {
          final parsed = YouTubePublishItem.fromJson(
            Map<String, Object?>.from(entry),
          );
          out[parsed.clipName] = parsed;
        }
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  List<YouTubePublishItem> setItemSelected(
    List<YouTubePublishItem> items,
    int partIndex,
    bool selected,
  ) =>
      [
        for (final it in items)
          it.partIndex == partIndex ? it.copyWith(selected: selected) : it,
      ];

  List<YouTubePublishItem> selectRemainingPending(
    List<YouTubePublishItem> items,
  ) =>
      [
        for (final it in items)
          it.copyWith(selected: it.status != YouTubeItemStatus.published),
      ];

  List<YouTubePublishItem> replaceAt(
    List<YouTubePublishItem> items,
    int index,
    YouTubePublishItem replacement,
  ) =>
      [
        for (var i = 0; i < items.length; i++)
          i == index ? replacement : items[i],
      ];
}
