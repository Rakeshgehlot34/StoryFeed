import '../../../core/errors/error_mapper.dart';
import '../domain/models/youtube_publish_models.dart';
import 'gemini_metadata_service.dart';
import 'youtube_oauth_service.dart';
import 'youtube_upload_service.dart';

/// Stateless batch execution coordinator handling Gemini SEO enrichment and
/// sequential one-by-one resumable YouTube uploads with checkpoint callbacks.
class YouTubeBatchCoordinator {
  final GeminiMetadataService geminiService;
  final YouTubeOAuthService oauthService;
  final YouTubeUploadService uploadService;

  const YouTubeBatchCoordinator({
    required this.geminiService,
    required this.oauthService,
    required this.uploadService,
  });

  /// Populates AI metadata across selected un-published items sequentially for continuity.
  Future<void> generateBatch({
    required List<YouTubePublishItem> items,
    required String geminiApiKey,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    required Future<void> Function(int index, YouTubePublishItem next)
        onItemDone,
  }) async {
    var prevTitle = '';
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      if (!item.selected || item.status == YouTubeItemStatus.published) {
        continue;
      }
      final res = await geminiService.generateForClip(
        geminiApiKey: geminiApiKey,
        item: item,
        cadence: cadence,
        playlistUrl: playlistUrl,
        previousTitle: prevTitle,
      );
      prevTitle = res.title;
      await onItemDone(
        i,
        item.copyWith(
          title: res.title,
          description: res.description,
          tags: res.tags,
          categoryId: res.categoryId,
          aiSource: res.source,
          status: YouTubeItemStatus.aiReady,
        ),
      );
    }
  }

  /// Ensures optional Series Playlist exists and streams clips one-by-one from [startIdx].
  /// Returns `(completedAll, failedPartIndex, errorMessage)`.
  Future<({bool completedAll, int? failedPartIndex, String? errorMessage})>
      uploadBatch({
    required List<YouTubePublishItem> items,
    required int startIdx,
    required ScheduleCadenceConfig cadence,
    required String initialPlaylistId,
    required String initialPlaylistUrl,
    required void Function(String playlistId, String playlistUrl)
        onPlaylistReady,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdate,
    required void Function(int partIndex, double progress) onUploadProgress,
  }) async {
    var playlistId = initialPlaylistId;
    var playlistUrl = initialPlaylistUrl;

    try {
      final accessToken = await oauthService.ensureValidAccessToken();
      if (cadence.createSeriesPlaylist && playlistId.isEmpty) {
        final pl = await uploadService.createPlaylist(
          accessToken: accessToken,
          title: '${cadence.seriesTitle} — Full Series',
          description:
              'Complete ${cadence.seriesTitle} YouTube Shorts series. #Shorts',
        );
        playlistId = pl.playlistId;
        playlistUrl = pl.playlistUrl;
        onPlaylistReady(playlistId, playlistUrl);
      }

      for (int i = startIdx; i < items.length; i++) {
        final item = items[i];
        if (!item.selected || item.status == YouTubeItemStatus.published) {
          continue;
        }
        await onItemUpdate(
          i,
          item.copyWith(status: YouTubeItemStatus.uploading, clearError: true),
        );
        onUploadProgress(item.partIndex, 0.05);

        try {
          final freshToken = await oauthService.ensureValidAccessToken();
          final res = await uploadService.uploadClipResumable(
            accessToken: freshToken,
            item: item,
            cadence: cadence,
            playlistUrl: playlistUrl,
            onProgress: (p) => onUploadProgress(item.partIndex, p),
          );
          if (playlistId.isNotEmpty) {
            await uploadService.addVideoToPlaylist(
              accessToken: freshToken,
              playlistId: playlistId,
              videoId: res.videoId,
            );
          }
          await onItemUpdate(
            i,
            item.copyWith(
              status: YouTubeItemStatus.published,
              selected: false,
              videoId: res.videoId,
              studioUrl: res.studioUrl,
              clearError: true,
            ),
          );
        } catch (err) {
          final msg = ErrorMapper.mapToUserMessage(err);
          await onItemUpdate(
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
    } catch (e) {
      return (
        completedAll: false,
        failedPartIndex: null,
        errorMessage: ErrorMapper.mapToUserMessage(e),
      );
    }
  }
}
