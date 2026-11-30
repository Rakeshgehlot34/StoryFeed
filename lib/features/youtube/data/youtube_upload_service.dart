import 'dart:convert';
import 'dart:io';

import '../../../core/errors/app_exception.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';

/// Result returned once a YouTube resumable upload completes cleanly.
class YouTubeUploadResult {
  final String videoId;
  final String studioUrl;
  final String watchUrl;
  final String? publishAtUtc;

  const YouTubeUploadResult({
    required this.videoId,
    required this.studioUrl,
    required this.watchUrl,
    this.publishAtUtc,
  });
}

/// Streams local MP4 clips to YouTube Data API v3 using official resumable chunked uploads
/// (`uploadType=resumable`), never loading entire video files into RAM (Domain Invariant #7).
class YouTubeUploadService {
  static const int defaultChunkSizeBytes =
      512 * 1024; // 512 KB streaming chunks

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
    required String description,
    String privacyStatus = 'public',
  }) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(
        Uri.parse('$apiBaseUrl/playlists?part=snippet,status'),
      );
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode({
          'snippet': {
            'title': title.length > 150 ? title.substring(0, 150) : title,
            'description': description.length > 5000
                ? description.substring(0, 5000)
                : description,
          },
          'status': {'privacyStatus': privacyStatus},
        }),
      );
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw YouTubePublishException(
          'Failed to create series playlist: $body',
          statusCode: res.statusCode,
        );
      }
      final decoded = jsonDecode(body);
      final id = decoded is Map ? (decoded['id'] as String? ?? '') : '';
      return (
        playlistId: id,
        playlistUrl:
            id.isNotEmpty ? 'https://www.youtube.com/playlist?list=$id' : '',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Appends an uploaded video into an existing series playlist in order.
  Future<void> addVideoToPlaylist({
    required String accessToken,
    required String playlistId,
    required String videoId,
  }) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(
        Uri.parse('$apiBaseUrl/playlistItems?part=snippet'),
      );
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode({
          'snippet': {
            'playlistId': playlistId,
            'resourceId': {'kind': 'youtube#video', 'videoId': videoId},
          },
        }),
      );
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw YouTubePublishException(
          'Failed adding $videoId to playlist: $body',
          statusCode: res.statusCode,
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Uploads and optionally schedules one Short clip cleanly via chunked streaming.
  Future<YouTubeUploadResult> uploadClipResumable({
    required String accessToken,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    String playlistUrl = '',
    void Function(double progress)? onProgress,
  }) async {
    final file = File(item.clipPath);
    if (!await file.exists()) {
      throw YouTubePublishException('Clip file not found: ${item.clipPath}');
    }
    final fileSize = await file.length();
    if (fileSize <= 0) {
      throw YouTubePublishException('Clip file is empty: ${item.clipPath}');
    }

    final normalized = YouTubeMetadataNormalizer.normalize(
      rawTitle: item.title,
      rawDescription: item.description,
      rawTags: item.tags,
      categoryId: item.categoryId,
      seriesTitle: cadence.seriesTitle,
      partIndex: item.partIndex,
      totalParts: item.totalParts,
      playlistUrl: playlistUrl,
    );

    final isScheduled =
        cadence.publishMode != YouTubePublishMode.privateDraft &&
            item.publishAtUtc != null &&
            item.publishAtUtc!.isNotEmpty;

    final statusObj = <String, Object?>{
      'privacyStatus': 'private',
      'selfDeclaredMadeForKids': cadence.madeForKids,
      if (isScheduled) 'publishAt': item.publishAtUtc,
    };

    final metaBody = utf8.encode(
      jsonEncode({
        'snippet': {
          'title': normalized.title,
          'description': normalized.description,
          'tags': normalized.tags,
          'categoryId': normalized.categoryId,
          if (cadence.language.trim().isNotEmpty)
            'defaultLanguage': cadence.language.trim(),
        },
        'status': statusObj,
      }),
    );

    final sessionUri = await _initResumableSession(
      accessToken: accessToken,
      fileSize: fileSize,
      metadataBytes: metaBody,
    );

    final videoId = await _streamChunksToSession(
      sessionUri: sessionUri,
      accessToken: accessToken,
      file: file,
      fileSize: fileSize,
      onProgress: onProgress,
    );

    return YouTubeUploadResult(
      videoId: videoId,
      watchUrl: 'https://youtube.com/shorts/$videoId',
      studioUrl: 'https://studio.youtube.com/video/$videoId/edit',
      publishAtUtc: isScheduled ? item.publishAtUtc : null,
    );
  }

  Future<Uri> _initResumableSession({
    required String accessToken,
    required int fileSize,
    required List<int> metadataBytes,
  }) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(
        Uri.parse('$uploadUrl?uploadType=resumable&part=snippet,status'),
      );
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
      req.headers.contentType = ContentType.json;
      req.headers.set('X-Upload-Content-Length', fileSize.toString());
      req.headers.set('X-Upload-Content-Type', 'video/mp4');
      req.headers.contentLength = metadataBytes.length;
      req.add(metadataBytes);

      final res = await req.close();
      final errBody = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw YouTubePublishException(
          'Upload initiation failed: $errBody',
          statusCode: res.statusCode,
        );
      }
      final location = res.headers.value(HttpHeaders.locationHeader);
      if (location == null || location.isEmpty) {
        throw const YouTubePublishException(
          'YouTube upload init did not return resumable Location header.',
        );
      }
      return Uri.parse(location);
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _streamChunksToSession({
    required Uri sessionUri,
    required String accessToken,
    required File file,
    required int fileSize,
    void Function(double progress)? onProgress,
  }) async {
    final raf = await file.open(mode: FileMode.read);
    final client = HttpClient();
    var offset = 0;

    try {
      while (offset < fileSize) {
        await raf.setPosition(offset);
        final toRead = (fileSize - offset) > chunkSizeBytes
            ? chunkSizeBytes
            : (fileSize - offset);
        final chunk = await raf.read(toRead);
        if (chunk.isEmpty) break;
        final endByte = offset + chunk.length - 1;

        final req = await client.putUrl(sessionUri);
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
        req.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.headers.contentLength = chunk.length;
        req.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $offset-$endByte/$fileSize',
        );
        req.add(chunk);

        final res = await req.close();
        final body = await res.transform(utf8.decoder).join();

        if (res.statusCode == 200 || res.statusCode == 201) {
          onProgress?.call(1.0);
          final decoded = jsonDecode(body);
          final id = decoded is Map ? (decoded['id'] as String? ?? '') : '';
          if (id.isEmpty) {
            throw const YouTubePublishException(
              'YouTube upload finished without returning video ID.',
            );
          }
          return id;
        }
        if (res.statusCode == 308) {
          final rangeHdr = res.headers.value('range');
          if (rangeHdr != null && rangeHdr.contains('-')) {
            final parsedEnd = int.tryParse(rangeHdr.split('-').last);
            offset = parsedEnd != null ? parsedEnd + 1 : endByte + 1;
          } else {
            offset = endByte + 1;
          }
          onProgress?.call((offset / fileSize).clamp(0.0, 0.99));
          continue;
        }
        throw YouTubePublishException(
          'Chunk upload failed: $body',
          statusCode: res.statusCode,
        );
      }
      throw const YouTubePublishException(
        'Upload stream ended before server acknowledged completion.',
      );
    } finally {
      await raf.close();
      client.close(force: true);
    }
  }
}
