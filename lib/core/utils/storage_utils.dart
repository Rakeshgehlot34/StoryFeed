import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../logger/app_logger.dart';

/// Helper to handle scoped storage, folder fallback paths, and write testing.
class StorageUtils {
  StorageUtils._();

  static const String appFolderName = 'StoryFeed';

  /// Resolves the default persistent folder for saving clips.
  /// Uses app-specific external storage on Android (accessible across Android 10-15+ without broad permissions)
  /// and standard ApplicationDocumentsDirectory on iOS / desktop.
  static Future<Directory> getAppDefaultOutputDirectory() async {
    Directory baseDir;
    try {
      if (Platform.isAndroid) {
        final extDir = await getExternalStorageDirectory();
        baseDir = extDir ?? await getApplicationDocumentsDirectory();
      } else {
        baseDir = await getApplicationDocumentsDirectory();
      }
    } catch (_) {
      baseDir = await getApplicationDocumentsDirectory();
    }

    final targetDir = Directory(p.join(baseDir.path, appFolderName));
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    return targetDir;
  }

  /// Tests whether a given directory path is directly writable by the application.
  static Future<bool> testDirectoryWritable(String directoryPath) async {
    try {
      final dir = Directory(directoryPath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final testFile = File(
        p.join(dir.path, '.probe_${DateTime.now().millisecondsSinceEpoch}.tmp'),
      );
      await testFile.writeAsString('probe', flush: true);
      if (await testFile.exists()) {
        await testFile.delete();
        return true;
      }
      return false;
    } catch (e) {
      AppLogger.warning(
        'Directory $directoryPath is not directly writable: $e',
      );
      return false;
    }
  }

  /// Removes any dangling temporary files from the target directory.
  static Future<void> cleanTempFiles(String directoryPath) async {
    try {
      final dir = Directory(directoryPath);
      if (!await dir.exists()) return;
      final entities = dir.listSync();
      for (final entity in entities) {
        if (entity is File &&
            (entity.path.endsWith('.tmp') || entity.path.contains('.probe_'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (e) {
      AppLogger.warning('Error cleaning temp files in $directoryPath: $e');
    }
  }

  static final RegExp _uuidDirRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static const List<String> _staleTempPrefixes = [
    'probe_stream_',
    'source_stream_',
    'source_custom_split_',
    'source_editor_',
    'temp_',
    'custom_',
    'overlay_',
    'clamped_',
    'edit_overlay_',
    'editor_export_',
  ];

  /// Purges multi-GB stale picker copies (`file_picker`, `image_picker` UUID folders)
  /// and old FFmpeg temp media files in app temporary cache, preserving [preservePaths].
  static Future<int> purgeStaleTempMediaCache({
    Set<String> preservePaths = const {},
    Directory? overrideTempDir,
  }) async {
    if (overrideTempDir == null &&
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return 0;
    }

    int reclaimedBytes = 0;
    try {
      final tempDir = overrideTempDir ?? await getTemporaryDirectory();
      if (!await tempDir.exists()) return 0;

      final normalizedPreserved = preservePaths
          .where((e) => e.trim().isNotEmpty)
          .map((e) => p.normalize(File(e).absolute.path))
          .toSet();

      bool isPreserved(String candidatePath) {
        final normCandidate = p.normalize(File(candidatePath).absolute.path);
        for (final keep in normalizedPreserved) {
          if (keep == normCandidate ||
              keep.startsWith('$normCandidate${Platform.pathSeparator}')) {
            return true;
          }
        }
        return false;
      }

      for (final entity in tempDir.listSync()) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (name == 'file_picker' || _uuidDirRegex.hasMatch(name)) {
            reclaimedBytes += _deleteDirectoryPreserving(entity, isPreserved);
          }
        } else if (entity is File) {
          final isManagedTemp = _staleTempPrefixes.any(name.startsWith);
          if (isManagedTemp && !isPreserved(entity.path)) {
            reclaimedBytes += _deleteFileCountingBytes(entity);
          }
        }
      }
    } catch (e) {
      AppLogger.warning('Error purging stale temp cache: $e');
    }

    if (reclaimedBytes > 0) {
      AppLogger.info(
        'Reclaimed ${(reclaimedBytes / (1024 * 1024)).toStringAsFixed(1)} MB from stale temp media cache.',
      );
    }
    return reclaimedBytes;
  }

  static int _deleteDirectoryPreserving(
    Directory dir,
    bool Function(String path) isPreserved,
  ) {
    int freed = 0;
    try {
      for (final child in dir.listSync(recursive: false)) {
        if (child is File) {
          if (!isPreserved(child.path)) {
            freed += _deleteFileCountingBytes(child);
          }
        } else if (child is Directory) {
          freed += _deleteDirectoryPreserving(child, isPreserved);
        }
      }
      if (!isPreserved(dir.path) && dir.listSync(recursive: false).isEmpty) {
        dir.deleteSync();
      }
    } catch (_) {}
    return freed;
  }

  static int _deleteFileCountingBytes(File file) {
    try {
      final len = file.lengthSync();
      file.deleteSync();
      return len;
    } catch (_) {
      return 0;
    }
  }
}
