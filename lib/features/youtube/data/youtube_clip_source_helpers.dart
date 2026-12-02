import 'dart:io';

import 'package:path/path.dart' as p;

import '../../output/domain/models/exported_clip.dart';

/// Represents a discovered video folder on the device (Movies/StoryFeed, Download, etc.).
class DeviceVideoFolderSummary {
  final String pathOrRelPath;
  final String displayName;
  final int clipCount;

  const DeviceVideoFolderSummary({
    required this.pathOrRelPath,
    required this.displayName,
    required this.clipCount,
  });
}

/// Pure file-scanning and clip-ordering helpers for [YouTubeClipSourceLoader].
class YouTubeClipSourceHelpers {
  const YouTubeClipSourceHelpers._();

  static const Set<String> videoExtensions = {
    '.mp4',
    '.mov',
    '.mkv',
    '.webm',
    '.avi',
    '.m4v',
  };

  /// Parses `_part_NNN` sequence numbers so split clips always sort in watch order.
  static int parsePartIndex(String fileName, {int fallback = 1}) {
    final m = RegExp(
      r'_part_(\d+)(?:_short)?(?:_\d+)?\.[a-z0-9]+$',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (m != null) {
      return int.tryParse(m.group(1)!) ?? fallback; // safe: matched \d+ group
    }
    return fallback;
  }

  /// Derives a clean series name from a folder or first clip filename.
  static String deriveSeriesTitle({
    String? folderTitle,
    required List<ExportedClip> clips,
  }) {
    final folderClean = (folderTitle ?? '').trim();
    if (folderClean.isNotEmpty) {
      return folderClean.replaceAll(RegExp(r'[_-]+'), ' ').trim();
    }
    if (clips.isNotEmpty) {
      final stem = p.basenameWithoutExtension(clips.first.fileName);
      final stripped = stem.replaceFirst(RegExp(r'_part_\d+.*$'), '');
      final pretty = stripped.replaceAll(RegExp(r'[_-]+'), ' ').trim();
      if (pretty.isNotEmpty) return pretty;
    }
    return 'ShortsSeries';
  }

  static List<ExportedClip> scanDirectorySync(Directory dir) {
    final out = <ExportedClip>[];
    try {
      final files = dir.listSync(recursive: true).whereType<File>();
      for (final file in files) {
        final ext = p.extension(file.path).toLowerCase();
        if (!videoExtensions.contains(ext)) continue;
        final name = p.basename(file.path);
        if (name.startsWith('.')) continue;
        final stat = file.statSync();
        if (stat.size <= 2048) continue;
        out.add(
          ExportedClip(
            path: file.path,
            fileName: name,
            partIndex: parsePartIndex(name, fallback: out.length + 1),
            totalParts: 0,
            duration: Duration.zero,
            sizeInBytes: stat.size,
            createdAt: stat.modified,
          ),
        );
      }
    } catch (_) {}
    return out;
  }

  static List<ExportedClip> normalizeAndSortClips(List<ExportedClip> raw) {
    final sorted = List<ExportedClip>.from(raw)
      ..sort((a, b) {
        final cmp = a.partIndex.compareTo(b.partIndex);
        return cmp != 0 ? cmp : a.fileName.compareTo(b.fileName);
      });
    final total = sorted.length;
    return [
      for (var i = 0; i < sorted.length; i++)
        ExportedClip(
          path: sorted[i].path,
          fileName: sorted[i].fileName,
          partIndex: i + 1,
          totalParts: total,
          duration: sorted[i].duration,
          sizeInBytes: sorted[i].sizeInBytes,
          createdAt: sorted[i].createdAt,
        ),
    ];
  }
}
