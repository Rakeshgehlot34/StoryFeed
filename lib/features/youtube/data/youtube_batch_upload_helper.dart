import 'dart:io';

import '../../../core/errors/error_mapper.dart';
import '../../processing/domain/video_processor.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_hooks.dart';
import 'youtube_thumbnail_service.dart';
import 'youtube_upload_service.dart';

/// Stateless helper executing playlist setup, pre-upload Shorts safety trim,
/// single-part resumable transfer, temp cleanup, and custom thumbnail upload.
class YouTubeBatchUploadHelper {
  const YouTubeBatchUploadHelper._();

  static Future<({String playlistId, String playlistUrl})> ensurePlaylist({
    required YouTubeUploadService uploadService,
    required String accessToken,
    required ScheduleCadenceConfig cadence,
    required String playlistId,
    required String playlistUrl,
    required Future<void> Function(String pid, String purl) onPlaylistReady,
  }) async {
    if (!cadence.autoCreatePlaylist || playlistId.isNotEmpty) {
      return (playlistId: playlistId, playlistUrl: playlistUrl);
    }
    try {
      final plTitle = YouTubeMetadataHooks.deriveSafePlaylistTitle(
        seriesTitle: cadence.seriesTitle,
        niche: cadence.niche,
        excludeMovieNames: cadence.excludeMovieNames,
      );
      final plDesc = cadence.excludeMovieNames
          ? 'Watch all parts in sequence! Subscribe for more updates.'
          : 'Complete ${cadence.seriesTitle} series.';
      final pl = await uploadService.createPlaylist(
        accessToken: accessToken,
        title: plTitle,
        description: plDesc,
      );
      await onPlaylistReady(pl.playlistId, pl.playlistUrl);
      return (playlistId: pl.playlistId, playlistUrl: pl.playlistUrl);
    } catch (_) {
      return (playlistId: playlistId, playlistUrl: playlistUrl);
    }
  }

  static Future<YouTubePublishItem> uploadSingleClip({
    required String accessToken,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    required String playlistId,
    required String playlistUrl,
    required VideoProcessor videoProcessor,
    required YouTubeUploadService uploadService,
    required YouTubeThumbnailService thumbnailService,
    required void Function(double progress) onProgress,
    bool Function()? isPaused,
  }) async {
    var uploadItem = item;
    String? safeTempPath;
    if (item.resolveIsShort(cadence) && item.durationSeconds <= 182.0) {
      safeTempPath = await videoProcessor.prepareShortsSafeClip(item.clipPath);
      if (safeTempPath != null) {
        uploadItem = item.copyWith(clipPath: safeTempPath);
      }
    }
    final YouTubeUploadResult res;
    try {
      res = await uploadService.uploadClipResumable(
        accessToken: accessToken,
        item: uploadItem,
        cadence: cadence,
        playlistId: playlistId,
        playlistUrl: playlistUrl,
        onProgress: onProgress,
        isPaused: isPaused,
      );
    } finally {
      if (safeTempPath != null) {
        try {
          final f = File(safeTempPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }

    var thumbNote = '';
    if (item.customThumbnailPath.isNotEmpty) {
      try {
        await thumbnailService.uploadCustomThumbnail(
          accessToken: accessToken,
          videoId: res.videoId,
          thumbnailPath: item.customThumbnailPath,
        );
      } catch (thumbErr) {
        thumbNote =
            'Video uploaded, custom thumbnail skipped: ${ErrorMapper.mapToUserMessage(thumbErr)}';
      }
    }

    return item.copyWith(
      selected: false,
      status: YouTubeItemStatus.published,
      videoId: res.videoId,
      studioUrl: res.studioUrl,
      publishAtUtc: res.publishAtUtc,
      errorMessage: thumbNote,
    );
  }
}
