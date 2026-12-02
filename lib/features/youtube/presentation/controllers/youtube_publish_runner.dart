import 'dart:async';

import '../../../output/domain/models/exported_clip.dart';
import '../../../processing/domain/video_processor.dart';
import '../../../../core/errors/error_mapper.dart';
import '../../data/gemini_metadata_service.dart';
import '../../data/youtube_batch_coordinator.dart';
import '../../data/youtube_oauth_service.dart';
import '../../data/youtube_published_ledger.dart';
import '../../data/youtube_queue_persistence.dart';
import '../../data/youtube_thumbnail_service.dart';
import '../../data/youtube_upload_service.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_publish_state.dart';

/// Encapsulates async OAuth, AI batching, source picking, and upload transitions
/// so [YouTubePublishController] stays concise and strictly below 300 lines.
class YouTubePublishRunner {
  const YouTubePublishRunner._();

  static YouTubeBatchCoordinator buildCoordinator({
    required YouTubeOAuthService oauth,
    required VideoProcessor videoProcessor,
  }) =>
      YouTubeBatchCoordinator(
        geminiService: GeminiMetadataService(videoProcessor: videoProcessor),
        oauthService: oauth,
        uploadService: const YouTubeUploadService(),
        thumbnailService:
            YouTubeThumbnailService(videoProcessor: videoProcessor),
      );

  static Future<YouTubePublishState> prepareQueue({
    required YouTubeQueuePersistence persistence,
    required VideoProcessor videoProcessor,
    required YouTubePublishState state,
    required List<ExportedClip> clips,
    String? seriesBaseName,
    String? statusBanner,
    required void Function(List<YouTubePublishItem> updated) onDimensionsProbed,
  }) async {
    final prep = await persistence.prepareInitialQueue(
      clips: clips,
      cadence: state.cadence,
      playlistUrl: state.playlistUrl,
      seriesBaseName: seriesBaseName,
      channelId: state.channelInfo?.channelId ?? '',
    );
    final updatedCadence =
        state.cadence.copyWith(seriesTitle: prep.seriesTitle);
    unawaited(
      persistence
          .hydrateFromDatabase(
        items: prep.items,
        cadence: updatedCadence,
        playlistUrl: state.playlistUrl,
        sourceTitle: prep.sourceTitle,
        channelId: state.channelInfo?.channelId ?? '',
      )
          .then((hydrated) {
        if (hydrated != null) onDimensionsProbed(hydrated);
      }),
    );
    unawaited(
      persistence.probeMissingDimensions(prep.items, videoProcessor).then((u) {
        if (u.isNotEmpty) onDimensionsProbed(u);
      }),
    );
    final alreadyUploaded =
        prep.items.where((e) => e.status == YouTubeItemStatus.published).length;
    final banner = (alreadyUploaded > 0 && statusBanner != null)
        ? '$statusBanner ($alreadyUploaded already uploaded — unchecked)'
        : statusBanner;
    return state.copyWith(
      isLoadingSource: false,
      cadence: state.cadence.copyWith(seriesTitle: prep.seriesTitle),
      loadedSourceTitle: prep.sourceTitle,
      items: prep.items,
      failedPartIndex: () => null,
      lastErrorMessage: () => null,
      statusBanner: banner != null ? () => banner : null,
    );
  }

  static Future<YouTubePublishState> loadSourceClips({
    required YouTubeQueuePersistence persistence,
    required VideoProcessor videoProcessor,
    required YouTubePublishState state,
    required Future<({List<ExportedClip> clips, String folderTitle})?>
            Function()
        loader,
    required void Function(List<YouTubePublishItem> updated) onDimensionsProbed,
    required String emptyMessage,
  }) async {
    try {
      final res = await loader();
      if (res == null) return state.copyWith(isLoadingSource: false);
      if (res.clips.isEmpty) {
        return state.copyWith(
          isLoadingSource: false,
          statusBanner: () => emptyMessage,
        );
      }
      return await prepareQueue(
        persistence: persistence,
        videoProcessor: videoProcessor,
        state: state,
        clips: res.clips,
        seriesBaseName: res.folderTitle,
        statusBanner:
            'Loaded ${res.clips.length} video(s) from ${res.folderTitle}.',
        onDimensionsProbed: onDimensionsProbed,
      );
    } catch (err) {
      return state.copyWith(
        isLoadingSource: false,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
  }

  static Future<YouTubePublishState> runAiBatch({
    required YouTubeBatchCoordinator coordinator,
    required YouTubePublishState Function() readState,
    bool forceRegenerate = false,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdated,
    required Future<void> Function(Map<String, GeminiKeyState> nextStates)
        onKeyStatesUpdated,
    required Future<void> Function() saveCheckpoint,
  }) async {
    final s = readState();
    try {
      await coordinator.generateBatch(
        items: s.items,
        geminiApiKey: s.geminiApiKey,
        aiSettings: s.aiSettings,
        cadence: s.cadence,
        playlistUrl: s.playlistUrl,
        forceRegenerate: forceRegenerate,
        onItemUpdated: onItemUpdated,
        onKeyStatesUpdated: onKeyStatesUpdated,
      );
      await saveCheckpoint();
      final after = readState();
      final allBlocked =
          after.aiSettings.provider == YouTubeAiProvider.gemini &&
              after.aiSettings.configuredKeys.isNotEmpty &&
              after.aiSettings.availableKeys.isEmpty;
      return after.copyWith(
        isGeneratingAi: false,
        statusBanner: () => allBlocked
            ? 'All Gemini keys expired/exhausted — Offline SEO fallback applied until reset.'
            : 'AI YouTube Studio SEO metadata saved to database!',
      );
    } catch (err) {
      return readState().copyWith(
        isGeneratingAi: false,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
  }

  static YouTubePublishState applySchedule({
    required YouTubeQueuePersistence persistence,
    required YouTubePublishState state,
  }) {
    try {
      final scrubbed = YouTubePublishedLedger.sanitizeQueueItems(
        items: state.items,
        cadence: state.cadence,
        playlistUrl: state.playlistUrl,
        sourceTitle: state.loadedSourceTitle,
      );
      return state.copyWith(
        items: persistence.applyScheduleToItems(
          items: scrubbed,
          cadence: state.cadence,
        ),
      );
    } on ArgumentError catch (e) {
      return state.copyWith(statusBanner: () => e.message.toString());
    }
  }

  static Future<({String? path, String? errorBanner})> extractThumbnail({
    required YouTubeBatchCoordinator coordinator,
    required List<YouTubePublishItem> items,
    required int partIndex,
  }) async {
    try {
      final path = await coordinator.extractThumbnailForPart(items, partIndex);
      return (path: path, errorBanner: null);
    } catch (err) {
      return (path: null, errorBanner: ErrorMapper.mapToUserMessage(err));
    }
  }

  static Future<void> skipFailedPart({
    required YouTubePublishState state,
    required int failedPartIndex,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdated,
    required Future<void> Function(int startFromListIndex) startUploadQueue,
  }) async {
    final idx = state.items.indexWhere((e) => e.partIndex == failedPartIndex);
    if (idx < 0) return;
    await onItemUpdated(
      idx,
      state.items[idx]
          .copyWith(selected: false, status: YouTubeItemStatus.pending),
    );
    if (idx + 1 < state.items.length) {
      await startUploadQueue(idx + 1);
    }
  }

  static Future<YouTubePublishState> runUploadBatch({
    required YouTubeBatchCoordinator coordinator,
    required YouTubePublishState Function() readState,
    required int startFromListIndex,
    required Future<void> Function(String pid, String purl) onPlaylistReady,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdated,
    required void Function(int partIdx, double progress) onUploadProgress,
  }) async {
    final s = readState();
    try {
      final res = await coordinator.publishBatch(
        items: s.items,
        cadence: s.cadence,
        playlistId: s.playlistId,
        playlistUrl: s.playlistUrl,
        startFromPos: startFromListIndex,
        isPaused: () => readState().pauseRequested,
        onPlaylistReady: onPlaylistReady,
        onItemUpdated: onItemUpdated,
        onUploadProgress: onUploadProgress,
      );
      if (res.paused) {
        return readState().copyWith(
          isUploading: false,
          isPaused: true,
          pauseRequested: false,
          pausedListIndex: () => res.pausedListIndex,
          activeUploadPartIndex: () => null,
          statusBanner: () =>
              'Upload paused cleanly at Part ${res.pausedPartIndex ?? ''}. Tap Resume anytime!',
        );
      }
      return readState().copyWith(
        isUploading: false,
        isPaused: false,
        pauseRequested: false,
        pausedListIndex: () => null,
        activeUploadPartIndex: () => null,
        activeUploadProgress: res.completedAll ? 1.0 : 0.0,
        failedPartIndex: () => res.failedPartIndex,
        lastErrorMessage: () => res.errorMessage,
        statusBanner: res.completedAll
            ? () => 'All selected clips uploaded to YouTube Studio!'
            : null,
      );
    } catch (err) {
      return readState().copyWith(
        isUploading: false,
        pauseRequested: false,
        activeUploadPartIndex: () => null,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
  }
}
