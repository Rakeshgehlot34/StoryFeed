import 'dart:io';

import '../../../core/utils/storage_bridge.dart';

/// Resolves local filesystem paths or SAF/MediaStore `content://` URIs cleanly
/// for FFmpeg frame capture, thumbnail extraction, and YouTube upload streaming.
class YouTubeClipFileHelper {
  const YouTubeClipFileHelper._();

  /// Executes [action] against a guaranteed local filesystem path, copying a
  /// `content://` URI to an ephemeral temp file when needed and cleaning up afterward.
  static Future<T> withLocalClipFile<T>(
    String pathOrUri,
    Future<T> Function(String localPath) action,
  ) async {
    if (!pathOrUri.startsWith('content://')) {
      return action(pathOrUri);
    }

    final tmpDir = await Directory.systemTemp.createTemp('yt_uri_');
    final tmpPath =
        '${tmpDir.path}/clip_${DateTime.now().millisecondsSinceEpoch}.mp4';
    try {
      final copied = await StorageBridge.copyContentUriToTempFile(
        contentUri: pathOrUri,
        tempDestPath: tmpPath,
      );
      return await action(copied);
    } finally {
      try {
        await tmpDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}
