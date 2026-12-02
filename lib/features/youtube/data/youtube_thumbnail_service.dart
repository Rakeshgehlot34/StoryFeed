import 'dart:convert';
import 'dart:io';

import '../../../core/errors/app_exception.dart';
import '../../processing/domain/video_processor.dart';
import '../../screenshot/domain/models/screenshot_config.dart';
import 'youtube_clip_file_helper.dart';

/// Handles auto frame thumbnail capture via [VideoProcessor] and uploading
/// custom JPEG/PNG thumbnails via the YouTube Data API v3 `thumbnails.set` endpoint.
class YouTubeThumbnailService {
  static const int maxThumbnailBytes = 2 * 1024 * 1024;

  final VideoProcessor? videoProcessor;
  final String thumbnailUploadUrl;

  const YouTubeThumbnailService({
    this.videoProcessor,
    this.thumbnailUploadUrl =
        'https://www.googleapis.com/upload/youtube/v3/thumbnails/set',
  });

  /// Extracts a high-clarity JPEG frame around 35% of [durationSeconds] via FFmpeg.
  Future<String> extractAutoThumbnail({
    required String clipPath,
    required double durationSeconds,
  }) async {
    final processor = videoProcessor;
    if (processor == null) {
      throw const YouTubePublishException(
        'Video processor unavailable for frame capture.',
      );
    }
    if (clipPath.isEmpty ||
        (!clipPath.startsWith('content://') &&
            !await File(clipPath).exists())) {
      throw const YouTubePublishException(
        'Source clip file missing for thumbnail extraction.',
      );
    }
    final safeDur = durationSeconds > 1.0 ? durationSeconds : 4.0;
    final targetSec = (safeDur * 0.35).clamp(0.4, safeDur - 0.3);
    final dir = await Directory.systemTemp.createTemp('yt_thumb_');
    final outPath =
        '${dir.path}/thumb_${DateTime.now().millisecondsSinceEpoch}.jpg';
    return YouTubeClipFileHelper.withLocalClipFile(
      clipPath,
      (localPath) => processor.captureSingleFrame(
        inputPath: localPath,
        timestampSeconds: targetSec,
        format: ScreenshotImageFormat.jpeg,
        jpegQuality: 92,
        outputFilePath: outPath,
      ),
    );
  }

  /// Uploads a custom JPEG or PNG thumbnail image to YouTube for [videoId].
  Future<bool> uploadCustomThumbnail({
    required String accessToken,
    required String videoId,
    required String thumbnailPath,
  }) async {
    final file = File(thumbnailPath);
    if (thumbnailPath.isEmpty || !await file.exists()) {
      throw const YouTubePublishException(
        'Selected custom thumbnail file was not found on device.',
      );
    }
    final length = await file.length();
    if (length <= 0) {
      throw const YouTubePublishException('Thumbnail image file is empty.');
    }
    if (length > maxThumbnailBytes) {
      throw const YouTubePublishException(
        'YouTube thumbnails must be 2 MB or smaller.',
      );
    }

    final lower = thumbnailPath.toLowerCase();
    final contentType = lower.endsWith('.png') ? 'image/png' : 'image/jpeg';
    final uri = Uri.parse(thumbnailUploadUrl).replace(
      queryParameters: {
        'videoId': videoId,
        'uploadType': 'media',
      },
    );

    final bytes = await file.readAsBytes();
    final client = HttpClient();
    try {
      final req = await client.postUrl(uri);
      req.headers.set('Authorization', 'Bearer $accessToken');
      req.headers.set('Content-Type', contentType);
      req.headers.set('Content-Length', bytes.length.toString());
      req.add(bytes);
      final res = await req.close().timeout(const Duration(seconds: 40));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return true;
      }
      throw YouTubePublishException(
        'Thumbnail upload failed (HTTP ${res.statusCode}): $body',
        statusCode: res.statusCode,
      );
    } finally {
      client.close(force: true);
    }
  }
}
