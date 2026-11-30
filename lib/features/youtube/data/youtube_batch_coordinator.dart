import '../../../core/errors/error_mapper.dart';
import '../domain/models/youtube_publish_models.dart';
import 'gemini_metadata_service.dart';
import 'youtube_oauth_service.dart';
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
    );
  }

  /// Sequentially generates SEO metadata for all selected unpublished items.
  Future<void> generateBatch({
    required List<YouTubePublishItem> items,
    required String geminiApiKey,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    YouTubeAiSettings? aiSettings,
    required Future<void> Function(int index, YouTubePublishItem next)
        onItemUpdated,
  }) async {
    var previousTitle = '';
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (!item.selected || item.status == YouTubeItemStatus.published) {
        continue;
      }
      final res = await geminiService.generateForClip(
        geminiApiKey: geminiApiKey,
        aiSettings: aiSettings,
        item: item,
        cadence: cadence,
        playlistUrl: playlistUrl,
        previousTitle: previousTitle,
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
          status: YouTubeItemStatus.aiReady,
        ),
      );
    }
  }

  /// Ensures optional series playlist creation, uploads selected clips sequentially,
  /// applies optional custom thumbnails, and halts cleanly on failure for easy resume.
  Future<({bool completedAll, int? failedPartIndex, String? errorMessage})>
      publishBatch({
    required List<YouTubePublishItem> items,
    required ScheduleCadenceConfig cadence,
    required String playlistId,
    required String playlistUrl,
    required int startFromPos,
    required Future<void> Function(String pid, String purl) onPlaylistReady,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdated,
    required void Function(int partIndex, double progress) onUploadProgress,
  }) async {
    final token = await oauthService.ensureValidAccessToken();
    var activePid = playlistId;
    var activePurl = playlistUrl;

    if (cadence.autoCreatePlaylist && activePid.isEmpty) {
      try {
        final pl = await uploadService.createPlaylist(
          accessToken: token,
          title: '${cadence.seriesTitle} — Full Series',
          description: 'Complete ${cadence.seriesTitle} series.',
        );
        activePid = pl.playlistId;
        activePurl = pl.playlistUrl;
        await onPlaylistReady(activePid, activePurl);
      } catch (_) {}
    }

    for (var i = startFromPos; i < items.length; i++) {
      final item = items[i];
      if (!item.selected || item.status == YouTubeItemStatus.published) {
        continue;
      }

      await onItemUpdated(
        i,
        item.copyWith(status: YouTubeItemStatus.uploading, errorMessage: ''),
      );
      onUploadProgress(item.partIndex, 0.02);

      try {
        final freshToken = await oauthService.ensureValidAccessToken();
        final res = await uploadService.uploadClipResumable(
          accessToken: freshToken,
          item: item,
          cadence: cadence,
          playlistId: activePid,
          playlistUrl: activePurl,
          onProgress: (p) => onUploadProgress(item.partIndex, p),
        );

        var thumbNote = '';
        if (item.customThumbnailPath.isNotEmpty) {
          try {
            await thumbnailService.uploadCustomThumbnail(
              accessToken: freshToken,
              videoId: res.videoId,
              thumbnailPath: item.customThumbnailPath,
            );
          } catch (thumbErr) {
            thumbNote =
                'Video uploaded, custom thumbnail skipped: ${ErrorMapper.mapToUserMessage(thumbErr)}';
          }
        }

        await onItemUpdated(
          i,
          item.copyWith(
            selected: false,
            status: YouTubeItemStatus.published,
            videoId: res.videoId,
            studioUrl: res.studioUrl,
            publishAtUtc: res.publishAtUtc,
            errorMessage: thumbNote,
          ),
        );
      } catch (err) {
        final msg = ErrorMapper.mapToUserMessage(err);
        await onItemUpdated(
          i,
          item.copyWith(status: YouTubeItemStatus.failed, errorMessage: msg),
        );
        return (
          completedAll: false,
          failedPartIndex: item.partIndex,
          errorMessage: msg,
        );
      }
    }

    return (completedAll: true, failedPartIndex: null, errorMessage: null);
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
