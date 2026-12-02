import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import '../../../core/utils/storage_bridge.dart';
import '../../../core/utils/storage_utils.dart';
import '../../output/domain/models/exported_clip.dart';
import 'youtube_clip_source_helpers.dart';

export 'youtube_clip_source_helpers.dart' show DeviceVideoFolderSummary;

/// Loads split clips or regular video files from picked folders, SAF URIs,
/// Android MediaStore folders, or multi-file video selection cleanly.
class YouTubeClipSourceLoader {
  const YouTubeClipSourceLoader();

  /// Parses `_part_NNN` sequence numbers so split clips always sort in watch order.
  static int parsePartIndex(String fileName, {int fallback = 1}) =>
      YouTubeClipSourceHelpers.parsePartIndex(fileName, fallback: fallback);

  /// Derives a clean series name from a folder or first clip filename.
  static String deriveSeriesTitle({
    String? folderTitle,
    required List<ExportedClip> clips,
  }) =>
      YouTubeClipSourceHelpers.deriveSeriesTitle(
        folderTitle: folderTitle,
        clips: clips,
      );

  /// Opens the system folder picker and loads all videos inside the selected folder/SAF URI.
  Future<({List<ExportedClip> clips, String folderTitle})?>
      pickFolderAndLoadClips() async {
    final dirOrUri = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose folder containing videos / split Shorts',
    );
    if (dirOrUri == null || dirOrUri.trim().isEmpty) return null;
    return loadFromFolderOrUri(dirOrUri.trim());
  }

  /// Opens multi-file video picker so users can choose all/multiple clips at once.
  Future<({List<ExportedClip> clips, String folderTitle})?>
      pickMultipleVideos() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: true,
    );
    if (res == null || res.files.isEmpty) return null;

    final rawClips = <ExportedClip>[];
    String? inferredFolder;
    for (var i = 0; i < res.files.length; i++) {
      final f = res.files[i];
      final path = f.path;
      if (path == null || path.isEmpty) continue;
      final resolvedName = await StorageBridge.resolveMediaDisplayName(
        pathOrUri: path,
        preferredName: f.name,
      );
      final name = (resolvedName != null && resolvedName.isNotEmpty)
          ? resolvedName
          : (f.name.isNotEmpty ? f.name : p.basename(path));
      if (inferredFolder == null && !path.startsWith('content://')) {
        inferredFolder = p.basename(p.dirname(path));
      }
      final hdr = Platform.isAndroid
          ? await StorageBridge.probeMediaHeader(path)
          : null;
      final durMs = hdr?.durationMs ?? 0;
      rawClips.add(
        _makeClip(
          path: path,
          fileName: name,
          fallbackIndex: i + 1,
          totalParts: res.files.length,
          sizeInBytes: f.size,
          duration: durMs > 0 ? Duration(milliseconds: durMs) : Duration.zero,
        ),
      );
    }
    final sorted = YouTubeClipSourceHelpers.normalizeAndSortClips(rawClips);
    return (
      clips: sorted,
      folderTitle:
          deriveSeriesTitle(folderTitle: inferredFolder, clips: sorted),
    );
  }

  /// Loads clips from a filesystem path, `content://` SAF URI, or MediaStore relative path.
  Future<({List<ExportedClip> clips, String folderTitle})> loadFromFolderOrUri(
    String folderPathOrRel, {
    String? folderTitle,
  }) async {
    if (folderPathOrRel.startsWith('content://')) {
      final safRows = await StorageBridge.listSafVideos(folderPathOrRel);
      return _clipsFromNativeRows(
        rows: safRows,
        fallbackTitle: folderTitle,
        useFolderNameFromRow: true,
      );
    }

    final resolvedFsDir = Platform.isAndroid && !folderPathOrRel.startsWith('/')
        ? '/storage/emulated/0/$folderPathOrRel'
        : folderPathOrRel;
    final byName = <String, ExportedClip>{};
    final dir = Directory(resolvedFsDir);
    if (await dir.exists()) {
      for (final c in YouTubeClipSourceHelpers.scanDirectorySync(dir)) {
        byName[c.fileName.toLowerCase()] = c;
      }
    }

    if (Platform.isAndroid || byName.isEmpty) {
      final relPath = folderPathOrRel.startsWith('/storage/emulated/0/')
          ? folderPathOrRel.substring('/storage/emulated/0/'.length)
          : folderPathOrRel;
      final msRows = await StorageBridge.listMediaStoreVideosInFolder(relPath);
      final msResult = _clipsFromNativeRows(
        rows: msRows,
        fallbackTitle: folderTitle ?? p.basename(folderPathOrRel),
        useFolderNameFromRow: false,
      );
      for (final mc in msResult.clips) {
        final key = mc.fileName.toLowerCase();
        final existing = byName[key];
        if (existing == null ||
            (existing.duration.inMilliseconds <= 0 &&
                mc.duration.inMilliseconds > 0)) {
          byName[key] = mc;
        }
      }
    }

    final sorted =
        YouTubeClipSourceHelpers.normalizeAndSortClips(byName.values.toList());
    return (
      clips: sorted,
      folderTitle: deriveSeriesTitle(
        folderTitle: folderTitle ?? p.basename(resolvedFsDir),
        clips: sorted,
      ),
    );
  }

  ({List<ExportedClip> clips, String folderTitle}) _clipsFromNativeRows({
    required List<Map<String, Object?>> rows,
    required String? fallbackTitle,
    required bool useFolderNameFromRow,
  }) {
    final clips = <ExportedClip>[];
    var title = fallbackTitle;
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final uri = row['uri'] as String? ?? '';
      if (uri.isEmpty) continue;
      final name = row['name'] as String? ?? 'clip_${i + 1}.mp4';
      if (useFolderNameFromRow) title ??= row['folderName'] as String?;
      final durMs = (row['durationMs'] as num?)?.toInt() ?? 0;
      clips.add(
        _makeClip(
          path: uri,
          fileName: name,
          fallbackIndex: i + 1,
          totalParts: rows.length,
          sizeInBytes: (row['sizeBytes'] as num?)?.toInt() ?? 0,
          duration: Duration(milliseconds: durMs),
          createdAtMs: (row['lastModifiedMs'] as num?)?.toInt(),
        ),
      );
    }
    final sorted = YouTubeClipSourceHelpers.normalizeAndSortClips(clips);
    return (
      clips: sorted,
      folderTitle: deriveSeriesTitle(folderTitle: title, clips: sorted),
    );
  }

  ExportedClip _makeClip({
    required String path,
    required String fileName,
    required int fallbackIndex,
    int totalParts = 0,
    int sizeInBytes = 0,
    Duration duration = Duration.zero,
    int? createdAtMs,
  }) =>
      ExportedClip(
        path: path,
        fileName: fileName,
        partIndex: parsePartIndex(fileName, fallback: fallbackIndex),
        totalParts: totalParts,
        duration: duration,
        sizeInBytes: sizeInBytes,
        createdAt: createdAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(createdAtMs)
            : DateTime.now(),
      );

  /// Discovers available device video folders (MediaStore + app default outputs).
  Future<List<DeviceVideoFolderSummary>> listDeviceFolders() async {
    final seen = <String, DeviceVideoFolderSummary>{};
    final msFolders = await StorageBridge.listMediaStoreVideoFolders();
    for (final row in msFolders) {
      final rel = (row['relativePath'] as String? ?? '').trim();
      final name = (row['displayName'] as String? ?? rel).trim();
      final count = (row['clipCount'] as num?)?.toInt() ?? 0;
      if (rel.isNotEmpty && count > 0) {
        seen[rel] = DeviceVideoFolderSummary(
          pathOrRelPath: rel,
          displayName: name,
          clipCount: count,
        );
      }
    }

    // Also include local app-specific output subfolders for API 28 / desktop tests.
    try {
      final appOut = await StorageUtils.getAppDefaultOutputDirectory();
      if (await appOut.exists()) {
        for (final ent in appOut.listSync()) {
          if (ent is Directory) {
            final count =
                YouTubeClipSourceHelpers.scanDirectorySync(ent).length;
            if (count > 0) {
              seen.putIfAbsent(
                ent.path,
                () => DeviceVideoFolderSummary(
                  pathOrRelPath: ent.path,
                  displayName: p.basename(ent.path),
                  clipCount: count,
                ),
              );
            }
          }
        }
      }
    } catch (_) {}

    final list = seen.values.toList();
    list.sort((a, b) {
      final aStory = a.pathOrRelPath.toLowerCase().contains('storyfeed') ||
              a.pathOrRelPath.toLowerCase().contains('shortssplitter')
          ? 0
          : 1;
      final bStory = b.pathOrRelPath.toLowerCase().contains('storyfeed') ||
              b.pathOrRelPath.toLowerCase().contains('shortssplitter')
          ? 0
          : 1;
      if (aStory != bStory) return aStory.compareTo(bStory);
      return b.clipCount.compareTo(a.clipCount);
    });
    return list;
  }
}
