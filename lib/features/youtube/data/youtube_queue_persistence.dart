import '../../output/domain/models/exported_clip.dart';
import '../../processing/domain/video_processor.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';
import '../domain/youtube_metadata_sanitizer.dart';
import '../domain/youtube_schedule_calculator.dart';
import 'youtube_published_ledger.dart';
import 'youtube_seo_cache_repository.dart';

/// Persists, restores, schedules, and patches YouTube upload queue items.
class YouTubeQueuePersistence {
  final _ledger = const YouTubePublishedLedger();
  final YouTubeSeoCacheRepository seoCacheRepo;

  const YouTubeQueuePersistence({
    this.seoCacheRepo = const YouTubeSeoCacheRepository(),
  });

  /// Derives source title & copyright-safe topic, restores saved DB/checkpoint edits
  /// & already-uploaded statuses cleanly, and computes staggered schedule slots.
  Future<
      ({
        String seriesTitle,
        String sourceTitle,
        List<YouTubePublishItem> items
      })> prepareInitialQueue({
    required List<ExportedClip> clips,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    String? seriesBaseName,
    String channelId = '',
  }) async {
    final firstName = clips.isNotEmpty ? clips.first.fileName : 'ShortsSeries';
    final derivedBase = firstName.replaceFirst(RegExp(r'_part_\d+.*$'), '');
    final seriesLabel =
        (seriesBaseName != null && seriesBaseName.trim().isNotEmpty)
            ? seriesBaseName.trim()
            : derivedBase;
    final publicSeriesTitle = cadence.excludeMovieNames ? '' : seriesLabel;

    final checkpointSaved =
        await YouTubeSeoCacheRepository.loadCheckpointByClipName();
    final prefsCached = await seoCacheRepo.loadFromPrefsCache(
      clips.map((c) => c.fileName),
      channelId: channelId,
    );
    final savedByName = <String, YouTubePublishItem>{
      ...checkpointSaved,
      ...prefsCached,
    };
    final ledgerByName = await _ledger.loadByClipName(channelId: channelId);
    final nextCadence = cadence.copyWith(seriesTitle: publicSeriesTitle);
    final defaults = buildFallbackItems(
      clips: clips,
      seriesLabel: seriesLabel,
      cadence: nextCadence,
      playlistUrl: playlistUrl,
    );
    final merged = defaults
        .map(
          (fresh) => YouTubePublishedLedger.mergeSavedState(
            fresh,
            savedByName,
            ledgerByName,
          ),
        )
        .toList();
    final restored = YouTubePublishedLedger.sanitizeQueueItems(
      items: merged,
      cadence: nextCadence,
      playlistUrl: playlistUrl,
      sourceTitle: seriesLabel,
    );
    final scheduled = applyScheduleToItems(
      items: restored,
      cadence: nextCadence,
    );
    return (
      seriesTitle: publicSeriesTitle,
      sourceTitle: seriesLabel,
      items: scheduled,
    );
  }

  /// Hydrates any additional cached SEO entries stored only in SQLite without
  /// blocking initial UI queue rendering.
  Future<List<YouTubePublishItem>?> hydrateFromDatabase({
    required List<YouTubePublishItem> items,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    required String sourceTitle,
    String channelId = '',
  }) async {
    if (items.isEmpty) return null;
    try {
      final dbCached = await seoCacheRepo.loadFromDatabase(
        items.map((e) => e.clipName),
        channelId: channelId,
      );
      if (dbCached.isEmpty) return null;
      final ledgerByName = await _ledger.loadByClipName(channelId: channelId);
      final merged = items
          .map(
            (cur) => YouTubePublishedLedger.mergeSavedState(
              cur,
              dbCached,
              ledgerByName,
            ),
          )
          .toList();
      final sanitized = YouTubePublishedLedger.sanitizeQueueItems(
        items: merged,
        cadence: cadence,
        playlistUrl: playlistUrl,
        sourceTitle: sourceTitle,
      );
      return applyScheduleToItems(items: sanitized, cadence: cadence);
    } catch (_) {
      return null;
    }
  }

  /// Builds initial publish queue items using format-aware smart SEO defaults cleanly.
  List<YouTubePublishItem> buildFallbackItems({
    required List<ExportedClip> clips,
    required String seriesLabel,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
  }) {
    final blocked = cadence.excludeMovieNames
        ? YouTubeMetadataSanitizer.collectBlockedTerms(
            sourceNames: [seriesLabel, ...clips.map((e) => e.fileName)],
          )
        : const <String>[];
    return clips.map((clip) {
      final durationSec = clip.duration.inMilliseconds / 1000.0;
      final isShort = YouTubeMetadataNormalizer.resolveIsShort(
        cadence.videoFormat,
        durationSeconds: durationSec,
      );
      final fallback = YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle:
            cadence.excludeMovieNames ? cadence.seriesTitle : seriesLabel,
        partIndex: clip.partIndex,
        totalParts: clips.length,
        niche: cadence.niche,
        language: cadence.language,
        audioLanguage: cadence.defaultAudioLanguage,
        playlistUrl: playlistUrl,
        isShort: isShort,
        excludeMovieNames: cadence.excludeMovieNames,
        sourceNames: [seriesLabel, clip.fileName],
        blockedTerms: blocked,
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
        blockedTerms: blocked,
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
  }) =>
      [
        for (final it in items)
          it.partIndex == partIndex
              ? YouTubeSeoCacheRepository.patchItem(
                  item: it,
                  patch: patch,
                  cadence: cadence,
                  playlistUrl: playlistUrl,
                )
              : it,
      ];

  /// Resolves missing video dimensions and durations on local paths or content URIs.
  Future<List<YouTubePublishItem>> probeMissingDimensions(
    List<YouTubePublishItem> items,
    VideoProcessor processor,
  ) =>
      YouTubePublishedLedger.probeMissingDimensions(items, processor);

  Future<void> saveCheckpoint({
    required String seriesTitle,
    required String playlistId,
    required String playlistUrl,
    required List<YouTubePublishItem> items,
    String channelId = '',
    String sourceKey = '',
  }) async {
    try {
      await seoCacheRepo.saveQueueSnapshot(
        seriesTitle: seriesTitle,
        playlistId: playlistId,
        playlistUrl: playlistUrl,
        items: items,
        channelId: channelId,
        sourceKey: sourceKey,
      );
      for (final item in items) {
        if (item.status == YouTubeItemStatus.published &&
            item.videoId.isNotEmpty) {
          await _ledger.recordPublished(item, channelId: channelId);
        }
      }
    } catch (_) {}
  }

  Future<Map<String, YouTubePublishItem>> loadSavedByClipName() =>
      YouTubeSeoCacheRepository.loadCheckpointByClipName();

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
