import '../../../core/errors/error_mapper.dart';
import '../domain/models/youtube_publish_models.dart';
import 'gemini_metadata_service.dart';
import 'youtube_batch_upload_helper.dart';
import 'youtube_oauth_service.dart';
import 'youtube_seo_cache_repository.dart';
import 'youtube_thumbnail_service.dart';
import 'youtube_upload_service.dart';

/// Orchestrates batch AI metadata generation and fault-tolerant one-by-one
/// uploading + thumbnail setting with clean recovery checkpoints on partial failures.
class YouTubeBatchCoordinator {
  final GeminiMetadataService geminiService;
  final YouTubeOAuthService oauthService;
  final YouTubeUploadService uploadService;
  final YouTubeThumbnailService thumbnailService;

  const YouTubeBatchCoordinator({
    required this.geminiService,
    required this.oauthService,
    required this.uploadService,
    this.thumbnailService = const YouTubeThumbnailService(),
  });

  /// Verifies the active standalone AI provider connection & key pool cleanly.
  Future<({bool ok, String message, Map<String, GeminiKeyState> keyStates})>
      testAiConnectionPool(YouTubeAiSettings settings) =>
          geminiService.testConnectionPool(settings);

  /// Verifies the active standalone AI provider connection cleanly.
  Future<({bool ok, String message})> testAiConnection(
    YouTubeAiSettings settings,
  ) =>
      geminiService.testConnection(settings);

  /// Regenerates SEO metadata for a single clip part with optional format override.
  Future<YouTubeMetadataResult?> generateSingleItem({
    required List<YouTubePublishItem> items,
    required int partIndex,
    required String geminiApiKey,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    YouTubeAiSettings? aiSettings,
    YouTubeVideoFormat? overrideFormat,
    void Function(Map<String, GeminiKeyState> updatedStates)?
        onKeyStatesUpdated,
  }) async {
    final idx = items.indexWhere((e) => e.partIndex == partIndex);
    if (idx < 0) return null;
    final target = items[idx].copyWith(
      videoFormatOverride: () => overrideFormat,
    );
    final prevTitle = idx > 0 ? items[idx - 1].title : '';
    return geminiService.generateForClip(
      geminiApiKey: geminiApiKey,
      aiSettings: aiSettings,
      item: target,
      cadence: cadence,
      playlistUrl: playlistUrl,
      previousTitle: prevTitle,
      onKeyStatesUpdated: onKeyStatesUpdated,
    );
  }

  /// Sequentially generates SEO metadata for selected unpublished items, skipping
  /// items that already have cached/ready AI SEO unless [forceRegenerate] is true.
  Future<void> generateBatch({
    required List<YouTubePublishItem> items,
    required String geminiApiKey,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    YouTubeAiSettings? aiSettings,
    bool forceRegenerate = false,
    required Future<void> Function(int index, YouTubePublishItem next)
        onItemUpdated,
    Future<void> Function(Map<String, GeminiKeyState> updatedStates)?
        onKeyStatesUpdated,
  }) async {
    var activeSettings = aiSettings ?? const YouTubeAiSettings();
    var previousTitle = '';
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (!item.selected || item.status == YouTubeItemStatus.published) {
        continue;
      }
      if (!forceRegenerate && YouTubeSeoCacheRepository.hasReusableSeo(item)) {
        previousTitle = item.title;
        continue;
      }
      final res = await geminiService.generateForClip(
        geminiApiKey: geminiApiKey,
        aiSettings: activeSettings,
        item: item,
        cadence: cadence,
        playlistUrl: playlistUrl,
        previousTitle: previousTitle,
        onKeyStatesUpdated: (nextStates) {
          activeSettings = activeSettings.copyWith(geminiKeyStates: nextStates);
          if (onKeyStatesUpdated != null) {
            onKeyStatesUpdated(nextStates);
          }
        },
      );
      previousTitle = res.title;
      await onItemUpdated(
        i,
        item.copyWith(
          title: res.title,
          description: res.description,
          tags: res.tags,
          categoryId: res.categoryId,
          defaultLanguage: res.defaultLanguage.isNotEmpty
              ? res.defaultLanguage
              : item.defaultLanguage,
          defaultAudioLanguage: res.defaultAudioLanguage.isNotEmpty
              ? res.defaultAudioLanguage
              : item.defaultAudioLanguage,
          pinnedComment: res.pinnedComment.isNotEmpty
              ? res.pinnedComment
              : item.pinnedComment,
          containsSyntheticMedia: () =>
              res.containsSyntheticMedia ? true : item.containsSyntheticMedia,
          aiSource: res.source,
          blockedTerms:
              {...item.blockedTerms, ...res.detectedMediaNames}.toList(),
          status: YouTubeItemStatus.aiReady,
        ),
      );
    }
  }

  /// Ensures optional series playlist creation, uploads selected clips sequentially,
  /// supports cooperative pause/resume, and halts cleanly on failure.
  Future<
      ({
        bool completedAll,
        bool paused,
        int? pausedListIndex,
        int? pausedPartIndex,
        int? failedPartIndex,
        String? errorMessage
      })> publishBatch({
    required List<YouTubePublishItem> items,
    required ScheduleCadenceConfig cadence,
    required String playlistId,
    required String playlistUrl,
    required int startFromPos,
    bool Function()? isPaused,
    required Future<void> Function(String pid, String purl) onPlaylistReady,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdated,
    required void Function(int partIndex, double progress) onUploadProgress,
  }) async {
    final token = await oauthService.ensureValidAccessToken();
    final plRes = await YouTubeBatchUploadHelper.ensurePlaylist(
      uploadService: uploadService,
      accessToken: token,
      cadence: cadence,
      playlistId: playlistId,
      playlistUrl: playlistUrl,
      onPlaylistReady: onPlaylistReady,
    );
    final activePid = plRes.playlistId;
    final activePurl = plRes.playlistUrl;

    final seenPaths = <String>{};
    for (var i = startFromPos; i < items.length; i++) {
      final item = items[i];
      if (!item.selected ||
          item.status == YouTubeItemStatus.published ||
          item.status == YouTubeItemStatus.uploading ||
          item.videoId.isNotEmpty ||
          !seenPaths.add(item.clipPath)) {
        continue;
      }
      if (isPaused?.call() == true) {
        return (
          completedAll: false,
          paused: true,
          pausedListIndex: i,
          pausedPartIndex: item.partIndex,
          failedPartIndex: null,
          errorMessage: null,
        );
      }

      await onItemUpdated(
        i,
        item.copyWith(status: YouTubeItemStatus.uploading, errorMessage: ''),
      );
      onUploadProgress(item.partIndex, 0.02);

      try {
        final freshToken = await oauthService.ensureValidAccessToken();
        final doneItem = await YouTubeBatchUploadHelper.uploadSingleClip(
          accessToken: freshToken,
          item: item,
          cadence: cadence,
          playlistId: activePid,
          playlistUrl: activePurl,
          videoProcessor: geminiService.videoProcessor,
          uploadService: uploadService,
          thumbnailService: thumbnailService,
          onProgress: (p) => onUploadProgress(item.partIndex, p),
          isPaused: isPaused,
        );
        await onItemUpdated(i, doneItem);
      } on YouTubeUploadPausedException {
        await onItemUpdated(
          i,
          item.copyWith(status: item.status, errorMessage: ''),
        );
        return (
          completedAll: false,
          paused: true,
          pausedListIndex: i,
          pausedPartIndex: item.partIndex,
          failedPartIndex: null,
          errorMessage: null,
        );
      } catch (err) {
        final msg = ErrorMapper.mapToUserMessage(err);
        await onItemUpdated(
          i,
          item.copyWith(status: YouTubeItemStatus.failed, errorMessage: msg),
        );
        return (
          completedAll: false,
          paused: false,
          pausedListIndex: null,
          pausedPartIndex: null,
          failedPartIndex: item.partIndex,
          errorMessage: msg,
        );
      }
    }

    return (
      completedAll: true,
      paused: false,
      pausedListIndex: null,
      pausedPartIndex: null,
      failedPartIndex: null,
      errorMessage: null,
    );
  }

  /// Extracts a high-clarity thumbnail frame for the part matching [partIndex].
  Future<String?> extractThumbnailForPart(
    List<YouTubePublishItem> items,
    int partIndex,
  ) async {
    final idx = items.indexWhere((e) => e.partIndex == partIndex);
    if (idx < 0) return null;
    final item = items[idx];
    return thumbnailService.extractAutoThumbnail(
      clipPath: item.clipPath,
      durationSeconds: item.durationSeconds,
    );
  }
}
