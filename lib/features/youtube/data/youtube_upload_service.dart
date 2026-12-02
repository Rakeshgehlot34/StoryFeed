import 'dart:convert';
import 'dart:io';

import '../../../core/errors/app_exception.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_publish_payload_builder.dart';
import 'youtube_clip_file_helper.dart';

/// Exception thrown cleanly when the creator pauses an in-flight upload queue.
class YouTubeUploadPausedException implements Exception {
  const YouTubeUploadPausedException();
}

/// Result returned once a clip completes resumable upload to YouTube Studio.
class YouTubeUploadResult {
  final String videoId;
  final String studioUrl;
  final String publishAtUtc;
  final String playlistId;
  final bool thumbnailUploaded;

  const YouTubeUploadResult({
    required this.videoId,
    required this.studioUrl,
    this.publishAtUtc = '',
    this.playlistId = '',
    this.thumbnailUploaded = false,
  });
}

/// Streams videos to YouTube Data API v3 (`videos.insert` + playlists) with full
/// Studio privacy, scheduling, AI disclosure, paid promo, and language properties.
class YouTubeUploadService {
  static const int defaultChunkSizeBytes = 4 * 1024 * 1024;

  final String apiBaseUrl;
  final String uploadUrl;
  final int chunkSizeBytes;

  const YouTubeUploadService({
    this.apiBaseUrl = 'https://www.googleapis.com/youtube/v3',
    this.uploadUrl = 'https://www.googleapis.com/upload/youtube/v3/videos',
    this.chunkSizeBytes = defaultChunkSizeBytes,
  });

  /// Creates a YouTube Series Playlist so parts 1..N link cleanly for binge watching.
  Future<({String playlistId, String playlistUrl})> createPlaylist({
    required String accessToken,
    required String title,
    String description = '',
    String privacyStatus = 'public',
  }) async {
    final uri = Uri.parse(
      '$apiBaseUrl/playlists',
    ).replace(queryParameters: {'part': 'snippet,status'});
    final client = HttpClient();
    try {
      final req = await client.postUrl(uri);
      req.headers.set('Authorization', 'Bearer $accessToken');
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode({
          'snippet': {'title': title.trim(), 'description': description.trim()},
          'status': {'privacyStatus': privacyStatus},
        }),
      );
      final res = await req.close().timeout(const Duration(seconds: 25));
      final body = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (res.statusCode >= 200 && res.statusCode < 300 && decoded is Map) {
        final pid = decoded['id'] as String? ?? '';
        return (
          playlistId: pid,
          playlistUrl:
              pid.isEmpty ? '' : 'https://www.youtube.com/playlist?list=$pid',
        );
      }
      throw YouTubePublishException(
        'Could not create YouTube playlist (HTTP ${res.statusCode}): $body',
        statusCode: res.statusCode,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Appends [videoId] into [playlistId] so series viewers advance automatically.
  Future<void> addVideoToPlaylist({
    required String accessToken,
    required String playlistId,
    required String videoId,
  }) async {
    final uri = Uri.parse(
      '$apiBaseUrl/playlistItems',
    ).replace(queryParameters: {'part': 'snippet'});
    final client = HttpClient();
    try {
      final req = await client.postUrl(uri);
      req.headers.set('Authorization', 'Bearer $accessToken');
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode({
          'snippet': {
            'playlistId': playlistId,
            'resourceId': {'kind': 'youtube#video', 'videoId': videoId},
          },
        }),
      );
      final res = await req.close().timeout(const Duration(seconds: 25));
      await res.drain<void>();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw YouTubePublishException(
          'Failed adding video to playlist (HTTP ${res.statusCode}).',
          statusCode: res.statusCode,
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Uploads [item] via chunked resumable HTTP transfer supporting all Studio options.
  Future<YouTubeUploadResult> uploadClipResumable({
    required String accessToken,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    String playlistId = '',
    String playlistUrl = '',
    void Function(double progress)? onProgress,
    bool Function()? isPaused,
  }) async {
    if (isPaused?.call() == true) {
      throw const YouTubeUploadPausedException();
    }
    return YouTubeClipFileHelper.withLocalClipFile(item.clipPath,
        (localPath) async {
      final file = File(localPath);
      if (!await file.exists()) {
        throw YouTubePublishException('Video file not found: ${item.clipPath}');
      }
      final totalSize = await file.length();
      if (totalSize <= 0) {
        throw const YouTubePublishException('Cannot upload empty video file.');
      }

      final built = YouTubePublishPayloadBuilder.buildVideoInsertPayload(
        item: item,
        cadence: cadence,
        playlistUrl: playlistUrl,
      );

      final sessionUri = await _initResumableSession(
        accessToken: accessToken,
        totalSize: totalSize,
        queryParams: built.queryParams,
        metadata: built.resourceBody,
      );

      final videoId = await _streamChunksToSession(
        sessionUri: sessionUri,
        file: file,
        totalSize: totalSize,
        onProgress: onProgress,
        isPaused: isPaused,
      );

      if (playlistId.isNotEmpty) {
        await addVideoToPlaylist(
          accessToken: accessToken,
          playlistId: playlistId,
          videoId: videoId,
        );
      }

      return YouTubeUploadResult(
        videoId: videoId,
        studioUrl: 'https://studio.youtube.com/video/$videoId/edit',
        publishAtUtc: built.effectivePublishAt,
        playlistId: playlistId,
      );
    });
  }

  Future<Uri> _initResumableSession({
    required String accessToken,
    required int totalSize,
    required Map<String, String> queryParams,
    required Map<String, Object?> metadata,
  }) async {
    final uri = Uri.parse(uploadUrl).replace(queryParameters: queryParams);
    final payloadBytes = utf8.encode(jsonEncode(metadata));
    final client = HttpClient();
    try {
      final req = await client.postUrl(uri);
      req.headers.set('Authorization', 'Bearer $accessToken');
      req.headers.set('Content-Type', 'application/json; charset=UTF-8');
      req.headers.set('X-Upload-Content-Length', totalSize.toString());
      req.headers.set('X-Upload-Content-Type', 'video/mp4');
      req.headers.set('Content-Length', payloadBytes.length.toString());
      req.add(payloadBytes);
      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await res.transform(utf8.decoder).join();
      final location = res.headers.value('location');
      if (res.statusCode >= 200 && res.statusCode < 300 && location != null) {
        return Uri.parse(location);
      }
      final low = body.toLowerCase();
      if (low.contains('uploadlimitexceeded') ||
          low.contains('exceeded the number of videos')) {
        throw YouTubePublishException(
          'YouTube daily upload limit reached for this channel (HTTP ${res.statusCode} uploadLimitExceeded). Wait 24h for quota reset or verify channel in YouTube Studio.',
          statusCode: res.statusCode,
        );
      }
      throw YouTubePublishException(
        'Could not start resumable upload (HTTP ${res.statusCode}): $body',
        statusCode: res.statusCode,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _streamChunksToSession({
    required Uri sessionUri,
    required File file,
    required int totalSize,
    void Function(double progress)? onProgress,
    bool Function()? isPaused,
  }) async {
    final raf = await file.open();
    final client = HttpClient();
    try {
      var offset = 0;
      while (offset < totalSize) {
        if (isPaused?.call() == true) {
          throw const YouTubeUploadPausedException();
        }
        final remaining = totalSize - offset;
        final chunkLen =
            remaining < chunkSizeBytes ? remaining : chunkSizeBytes;
        final chunk = await raf.read(chunkLen);
        final endByte = offset + chunk.length - 1;

        final req = await client.putUrl(sessionUri);
        req.headers.set('Content-Type', 'video/mp4');
        req.headers.set('Content-Length', chunk.length.toString());
        req.headers.set('Content-Range', 'bytes $offset-$endByte/$totalSize');
        req.add(chunk);
        final res = await req.close().timeout(const Duration(minutes: 4));
        final body = await res.transform(utf8.decoder).join();

        if (res.statusCode == 308) {
          offset += chunk.length;
          onProgress?.call((offset / totalSize).clamp(0.0, 0.99));
          continue;
        }
        if (res.statusCode == 200 || res.statusCode == 201) {
          final decoded = jsonDecode(body);
          final vid = decoded is Map ? decoded['id'] as String? : null;
          if (vid == null || vid.isEmpty) {
            throw const YouTubePublishException(
              'Upload succeeded without video ID.',
            );
          }
          onProgress?.call(1.0);
          return vid;
        }
        throw YouTubePublishException(
          'Upload interrupted at byte $offset (HTTP ${res.statusCode}): $body',
          statusCode: res.statusCode,
        );
      }
      throw const YouTubePublishException(
        'Resumable upload ended without response.',
      );
    } finally {
      await raf.close();
      client.close(force: true);
    }
  }
}
