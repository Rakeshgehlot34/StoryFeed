import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../../app/constants.dart';
import '../../../../core/errors/app_exception.dart';
import '../../../../core/logger/app_logger.dart';
import '../../../../core/performance/perf_trace.dart';
import '../../../../core/utils/storage_bridge.dart';
import '../../../../core/utils/storage_utils.dart';
import '../../split_config/domain/models/background_spec.dart';
import '../../split_config/domain/models/canvas_spec.dart';
import '../../audio_studio/domain/audio_studio_compiler.dart';
import '../../audio_studio/domain/models/audio_studio_project.dart';
import '../../convert/domain/convert_filter_compiler.dart';
import '../../convert/domain/models/convert_config.dart';
import '../../custom_split/domain/models/custom_clip_plan.dart';
import '../../custom_split/domain/models/custom_split_config.dart';
import '../../editor/domain/editor_filter_compiler.dart';
import '../../editor/domain/models/edit_project.dart';
import '../../merge/domain/merge_filter_compiler.dart';
import '../../merge/domain/models/merge_project.dart';
import '../../output/data/clip_writer_factory.dart';
import '../../output/domain/clip_writer.dart';
import '../../output/domain/folder_layout_resolver.dart';
import '../../output/domain/models/storage_strategy.dart';
import '../../screenshot/domain/models/screenshot_config.dart';
import '../../screenshot/domain/screenshot_compiler.dart';
import '../../split_config/domain/models/clip_plan.dart';
import '../../split_config/domain/models/clip_segment.dart';
import '../../split_config/domain/models/overlay_spec.dart' as split_overlay;
import '../../split_config/domain/models/split_config.dart';
import '../domain/models/processing_progress.dart';
import '../domain/models/video_metadata.dart';
import '../domain/video_processor.dart';
import 'overlay_renderer.dart';
import 'shorts_safe_trim_helper.dart';
import 'split_command_builder.dart';

/// Production FFmpeg implementation wrapping ffmpeg_kit_flutter_new.
class FFmpegVideoProcessor implements VideoProcessor {
  bool _isCancelled = false;
  int? _activeSessionId;
  final Set<String> _trackedTempFiles = <String>{};

  // Caching to eliminate duplicate streaming of 1GB+ files and repeated probing
  static final Map<String, VideoMetadata> _metadataCache = {};
  static final Map<String, String> _resolvedUriCache = {};

  /// Resolves recommended mobile encoder thread count so in-process JNI
  /// FFmpeg execution does not exhaust Android heap with 8+ concurrent frame pools.
  @visibleForTesting
  static int recommendedMobileThreads({
    required int processorCount,
    required bool isAndroid,
    required bool is4k,
  }) {
    if (!isAndroid) {
      return processorCount.clamp(2, 8);
    }
    if (is4k) {
      return 2;
    }
    return processorCount.clamp(2, 4);
  }

  /// Extracts a concise single-line root error summary from FFmpeg logs.
  @visibleForTesting
  static String? extractErrorSummary(String? rawLogs) {
    if (rawLogs == null || rawLogs.trim().isEmpty) return null;
    final lines = rawLogs
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return null;

    const errorKeywords = <String>[
      'no space left',
      'not enough memory',
      'cannot allocate',
      'error while opening',
      'error configuring',
      'error initializing',
      'error muxing',
      'error parsing',
      'invalid',
      'unsupported',
      'matches no streams',
      'cannot open',
      'no such file',
      'permission denied',
      'nothing was encoded',
      'output file is empty',
      'ended prematurely',
      'conversion failed',
      'failed',
      'error',
    ];

    final candidates = <String>[];
    for (final line in lines) {
      final lower = line.toLowerCase();
      if (lower == 'conversion failed!' || lower == 'conversion failed') {
        continue;
      }
      if (errorKeywords.any(lower.contains)) {
        candidates.add(line);
      }
    }

    final chosen = candidates.isNotEmpty
        ? candidates.last
        : lines.lastWhere(
            (l) => !l.toLowerCase().startsWith('conversion failed'),
            orElse: () => lines.last,
          );
    return chosen.length > 180 ? '${chosen.substring(0, 177)}...' : chosen;
  }

  /// Selects the primary video stream index (skipping embedded `attached_pic` cover art)
  /// and the default/first valid audio stream index (matching Web `server.py`).
  @visibleForTesting
  static ({int videoStreamPos, int defaultAudioIndex}) selectStreamIndices(
    List<Map<String, dynamic>> streamProps,
  ) {
    int videoPos = 0;
    int selectedVideoPos = 0;
    bool foundMainVideo = false;
    bool foundAnyVideo = false;
    int firstVideoPos = 0;

    int audioPos = 0;
    int defaultAudioIdx = 0;
    bool foundDefaultAudio = false;

    for (final stream in streamProps) {
      final type = stream['codec_type']?.toString();
      if (type == 'video') {
        final disp = stream['disposition'];
        final isAttachedPic = disp is Map &&
            (disp['attached_pic'] == 1 ||
                disp['attached_pic'] == true ||
                disp['attached_pic']?.toString() == '1');
        if (!foundAnyVideo) {
          foundAnyVideo = true;
          firstVideoPos = videoPos;
        }
        if (!isAttachedPic && !foundMainVideo) {
          foundMainVideo = true;
          selectedVideoPos = videoPos;
        }
        videoPos++;
      } else if (type == 'audio') {
        final disp = stream['disposition'];
        final isDefault = disp is Map &&
            (disp['default'] == 1 ||
                disp['default'] == true ||
                disp['default']?.toString() == '1');
        if (isDefault && !foundDefaultAudio) {
          foundDefaultAudio = true;
          defaultAudioIdx = audioPos;
        }
        audioPos++;
      }
    }

    if (!foundMainVideo && foundAnyVideo) {
      selectedVideoPos = firstVideoPos;
    }

    return (
      videoStreamPos: selectedVideoPos,
      defaultAudioIndex: defaultAudioIdx,
    );
  }

  static void _evictDeletedCachedEntries() {
    _resolvedUriCache.removeWhere(
      (_, cachedPath) => !File(cachedPath).existsSync(),
    );
    _metadataCache.removeWhere(
      (key, _) => !key.startsWith('content://') && !File(key).existsSync(),
    );
  }

  static Future<String> _resolveLocalMediaPath({
    required String sourcePath,
    required String tempPrefix,
    String defaultExtension = '.mp4',
    bool requireExisting = true,
  }) async {
    _evictDeletedCachedEntries();

    if (!sourcePath.startsWith('content://')) {
      if (requireExisting) {
        final file = File(sourcePath);
        if (!await file.exists()) {
          throw StorageAccessException(
            'Media file does not exist on device',
            path: sourcePath,
          );
        }
      }
      return sourcePath;
    }

    final cachedTemp = _resolvedUriCache[sourcePath];
    if (cachedTemp != null &&
        File(cachedTemp).existsSync() &&
        File(cachedTemp).lengthSync() > 0) {
      return cachedTemp;
    }

    String ext = p.extension(sourcePath).split('?').first;
    if (ext.isEmpty ||
        ext.length > 6 ||
        !RegExp(r'^\.[a-zA-Z0-9]+$').hasMatch(ext)) {
      final displayName = await StorageBridge.resolveMediaDisplayName(
        pathOrUri: sourcePath,
      );
      if (displayName != null) {
        final inferred = p.extension(displayName);
        if (inferred.isNotEmpty &&
            inferred.length <= 6 &&
            RegExp(r'^\.[a-zA-Z0-9]+$').hasMatch(inferred)) {
          ext = inferred;
        }
      }
    }
    if (ext.isEmpty) ext = defaultExtension;

    final tempDir = await getTemporaryDirectory();
    final destPath = p.join(
      tempDir.path,
      '${tempPrefix}_${DateTime.now().millisecondsSinceEpoch}$ext',
    );
    final resolved = await StorageBridge.copyContentUriToTempFile(
      contentUri: sourcePath,
      tempDestPath: destPath,
    );
    _resolvedUriCache[sourcePath] = resolved;
    return resolved;
  }

  @override
  Future<VideoMetadata> getMetadata(String videoPath) async {
    _evictDeletedCachedEntries();

    // Return cached metadata if file is still accessible
    if (_metadataCache.containsKey(videoPath)) {
      final cachedUriFile = _resolvedUriCache[videoPath];
      final stillExists = videoPath.startsWith('content://')
          ? (cachedUriFile == null || File(cachedUriFile).existsSync())
          : File(videoPath).existsSync();
      if (stillExists) {
        return _metadataCache[videoPath]!;
      }
      _metadataCache.remove(videoPath);
    }

    String resolvedPath = videoPath;
    String? tempStreamedFile;

    try {
      if (videoPath.startsWith('content://')) {
        resolvedPath = await _resolveLocalMediaPath(
          sourcePath: videoPath,
          tempPrefix: 'probe_stream',
        );
        if (resolvedPath != videoPath) {
          tempStreamedFile = resolvedPath;
        }
      }

      final file = File(resolvedPath);
      if (!await file.exists()) {
        throw StorageAccessException(
          'Video file does not exist',
          path: resolvedPath,
        );
      }

      final fileSize = await file.length();
      AppLogger.info('Extracting metadata with FFprobe for: $resolvedPath');

      final session = await FFprobeKit.getMediaInformation(resolvedPath);
      final mediaInfo = session.getMediaInformation();

      if (mediaInfo == null) {
        final logs = await session.getAllLogsAsString();
        throw UnsupportedVideoFormatException(
          'Could not read media information from video file.',
          logs,
        );
      }

      final rawDuration = mediaInfo.getDuration();
      double durationSeconds = double.tryParse(rawDuration ?? '0') ?? 0.0;

      int width = 0;
      int height = 0;
      double fps = 30.0;
      final int bitrate = int.tryParse(mediaInfo.getBitrate() ?? '0') ?? 0;
      bool hasAudio = false;
      int rotation = 0;
      double sar = 1.0;

      final streams = mediaInfo.getStreams();
      final streamPropMaps = <Map<String, dynamic>>[];
      for (final stream in streams) {
        final rawProps = stream.getAllProperties();
        final map = <String, dynamic>{};
        if (rawProps != null) {
          rawProps.forEach((k, v) => map[k.toString()] = v);
        }
        map.putIfAbsent('codec_type', () => stream.getType());
        map.putIfAbsent('width', () => stream.getWidth());
        map.putIfAbsent('height', () => stream.getHeight());
        streamPropMaps.add(map);
      }

      final selected = selectStreamIndices(streamPropMaps);

      int currentVideoPos = -1;
      for (final stream in streams) {
        if (stream.getType() == 'audio') {
          hasAudio = true;
        }
        if (stream.getType() == 'video') {
          currentVideoPos++;
          if (currentVideoPos == selected.videoStreamPos && width == 0) {
            width = stream.getWidth() ?? 0;
            height = stream.getHeight() ?? 0;

            final streamDurStr = stream.getStringProperty('duration');
            if (streamDurStr != null) {
              final sDur = double.tryParse(streamDurStr) ?? 0.0;
              if (sDur > 0.0 &&
                  (durationSeconds <= 0.0 || sDur < durationSeconds)) {
                durationSeconds = sDur;
              }
            }

            final rFrameRate = stream.getRealFrameRate();
            if (rFrameRate != null && rFrameRate.contains('/')) {
              final parts = rFrameRate.split('/');
              final num = double.tryParse(parts[0]) ?? 30.0;
              final den = double.tryParse(parts[1]) ?? 1.0;
              if (den > 0) fps = num / den;
            } else if (rFrameRate != null) {
              fps = double.tryParse(rFrameRate) ?? 30.0;
            }

            final allProps = stream.getAllProperties();
            if (allProps != null) {
              final tags = allProps['tags'];
              if (tags is Map) {
                final rotateStr = tags['rotate']?.toString();
                if (rotateStr != null) {
                  rotation = int.tryParse(rotateStr) ?? 0;
                }
              }
              final sideDataList = allProps['side_data_list'];
              if (sideDataList is List) {
                for (final sd in sideDataList) {
                  if (sd is Map && sd['rotation'] != null) {
                    rotation =
                        double.tryParse(sd['rotation'].toString())?.round() ??
                            rotation;
                  }
                }
              }
              final sarStr = stream.getSampleAspectRatio() ??
                  allProps['sample_aspect_ratio']?.toString();
              if (sarStr != null && sarStr.contains(':')) {
                final parts = sarStr.split(':');
                final num = double.tryParse(parts[0]) ?? 1.0;
                final den = double.tryParse(parts[1]) ?? 1.0;
                if (den > 0) sar = num / den;
              }
            }
          }
        }
      }

      final duration = Duration(milliseconds: (durationSeconds * 1000).round());
      final metadata = VideoMetadata(
        duration: duration,
        sizeInBytes: fileSize,
        width: width,
        height: height,
        fps: fps,
        bitrate: bitrate,
        format: mediaInfo.getFormat() ?? 'mp4',
        hasAudio: hasAudio,
        rotation: rotation,
        sar: sar,
        videoStreamIndex: selected.videoStreamPos,
        defaultAudioIndex: selected.defaultAudioIndex,
      );
      _metadataCache[videoPath] = metadata;
      return metadata;
    } finally {
      if (tempStreamedFile != null &&
          !_resolvedUriCache.containsValue(tempStreamedFile)) {
        _safeDelete(tempStreamedFile);
      }
    }
  }

  Future<
      ({
        Directory tempCacheDir,
        String resolvedInputPath,
        String? newlyStreamedInputPath,
      })> _prepareTempSpaceAndInput({
    required String inputPath,
    required String streamPrefix,
    Set<String> extraPreservePaths = const {},
  }) async {
    final tempCacheDir = await getTemporaryDirectory();

    final preservePaths = <String>{
      if (!inputPath.startsWith('content://')) inputPath,
      if (_resolvedUriCache.containsKey(inputPath))
        _resolvedUriCache[inputPath]!,
      ...extraPreservePaths,
    };
    await StorageUtils.purgeStaleTempMediaCache(
      preservePaths: preservePaths,
      overrideTempDir: tempCacheDir,
    );

    const minRequiredBytes = 250 * 1024 * 1024;
    final freeBytes = await StorageBridge.getFreeDiskSpace(tempCacheDir.path);
    if (freeBytes < minRequiredBytes) {
      throw InsufficientStorageException(
        'Insufficient storage space. At least 250MB free space required.',
        requiredBytes: minRequiredBytes,
        availableBytes: freeBytes,
      );
    }

    String resolvedInputPath = inputPath;
    String? newlyStreamedInput;
    if (inputPath.startsWith('content://')) {
      final wasCached = _resolvedUriCache.containsKey(inputPath) &&
          File(_resolvedUriCache[inputPath]!).existsSync() &&
          File(_resolvedUriCache[inputPath]!).lengthSync() > 0;
      resolvedInputPath = await _resolveLocalMediaPath(
        sourcePath: inputPath,
        tempPrefix: streamPrefix,
      );
      if (!wasCached && resolvedInputPath != inputPath) {
        newlyStreamedInput = resolvedInputPath;
        _trackedTempFiles.add(newlyStreamedInput);
      }
    }

    return (
      tempCacheDir: tempCacheDir,
      resolvedInputPath: resolvedInputPath,
      newlyStreamedInputPath: newlyStreamedInput,
    );
  }

  @override
  Stream<ProcessingProgress> splitVideo({
    required String inputPath,
    required List<ClipSegment> segments,
    required String outputDirectoryPath,
    required SplitMode mode,
    required AspectRatioOption aspectRatio,
    required String baseName,
    ClipWriter? clipWriter,
    DuplicateHandling duplicateHandling = DuplicateHandling.overwrite,
    ClipPlan? plan,
  }) {
    late StreamController<ProcessingProgress> controller;
    _isCancelled = false;

    controller = StreamController<ProcessingProgress>(
      onListen: () async {
        final totalClips = segments.length;
        final outputPaths = <String>[];
        String? tempStreamedInput;
        String? tempStreamedBgImage;
        var activeClipIndex = 0;
        var activeClipName = '';

        try {
          final prep = await _prepareTempSpaceAndInput(
            inputPath: inputPath,
            streamPrefix: 'source_stream',
            extraPreservePaths: {
              if (plan?.backgroundSpec is ImageBackgroundSpec)
                (plan!.backgroundSpec as ImageBackgroundSpec).imagePath,
            },
          );
          final tempCacheDir = prep.tempCacheDir;
          final resolvedInputPath = prep.resolvedInputPath;
          tempStreamedInput = prep.newlyStreamedInputPath;

          // Resolve custom ImageBackgroundSpec path (streams content:// URIs or validates local path)
          ClipPlan? effectivePlan = plan;
          if (effectivePlan != null &&
              effectivePlan.backgroundSpec is ImageBackgroundSpec) {
            final bgSpec = effectivePlan.backgroundSpec as ImageBackgroundSpec;
            final wasBgCached = !bgSpec.imagePath.startsWith('content://') ||
                (_resolvedUriCache.containsKey(bgSpec.imagePath) &&
                    File(_resolvedUriCache[bgSpec.imagePath]!).existsSync());
            final resolvedBgPath = await _resolveLocalMediaPath(
              sourcePath: bgSpec.imagePath,
              tempPrefix: 'bg_image',
              defaultExtension: '.jpg',
              requireExisting: true,
            );
            if (!wasBgCached && resolvedBgPath != bgSpec.imagePath) {
              tempStreamedBgImage = resolvedBgPath;
              _trackedTempFiles.add(tempStreamedBgImage);
            }
            if (resolvedBgPath != bgSpec.imagePath) {
              effectivePlan = effectivePlan.copyWith(
                backgroundSpec: ImageBackgroundSpec(imagePath: resolvedBgPath),
              );
            }
          }

          final activeWriter = clipWriter ??
              await ClipWriterFactory.resolveWriter(
                preferredSafUri: outputDirectoryPath.startsWith('content://')
                    ? outputDirectoryPath
                    : null,
                subfolderName: baseName,
                customRelativePath: outputDirectoryPath.startsWith('Movies/')
                    ? outputDirectoryPath
                    : 'Movies/StoryFeed/$baseName',
              );

          final sourceMeta = await getMetadata(resolvedInputPath);

          // Ensure enough headroom in app temp cache for clip + +faststart moov rewrite
          final sourceDurationSec = sourceMeta.duration.inMilliseconds / 1000.0;
          if (segments.isNotEmpty &&
              sourceDurationSec > 0 &&
              sourceMeta.sizeInBytes > 0) {
            final maxClipSec = segments
                .map((s) => s.durationSeconds)
                .fold<double>(0.0, math.max);
            final estClipBytes = (sourceMeta.sizeInBytes *
                    (maxClipSec / sourceDurationSec).clamp(0.0, 1.0))
                .round();
            const minRequiredBytes = 250 * 1024 * 1024;
            final requiredTempBytes = math.max(
              minRequiredBytes,
              (estClipBytes * 2.5).round().clamp(
                    minRequiredBytes,
                    1500 * 1024 * 1024,
                  ),
            );
            final currentFreeBytes =
                await StorageBridge.getFreeDiskSpace(tempCacheDir.path);
            if (currentFreeBytes < requiredTempBytes) {
              throw InsufficientStorageException(
                'Not enough temporary device space for encoding clip buffers.',
                requiredBytes: requiredTempBytes,
                availableBytes: currentFreeBytes,
              );
            }
          }

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.preparing,
              currentClipIndex: 0,
              totalClips: totalClips,
              currentClipName: 'Preparing split...',
            ),
          );

          // Process strictly one clip at a time cleanly matching Web pipeline.
          for (int i = 0; i < totalClips; i++) {
            if (_isCancelled) {
              _emitCancelled(controller, i + 1, totalClips, outputPaths);
              return;
            }

            final segment = segments[i];

            // Hard 180s cap assertion and runtime check
            if (segment.durationSeconds > AppConstants.maxClipDurationSeconds) {
              throw PlanValidationException(
                'Clip ${segment.formattedName} duration (${segment.durationSeconds.toStringAsFixed(1)}s) exceeds 180 seconds hard cap.',
                durationSeconds: segment.durationSeconds,
              );
            }
            assert(
              segment.durationSeconds <= AppConstants.maxClipDurationSeconds,
              'Clip duration cannot exceed 180s',
            );

            final clipName = segment.formattedName;
            activeClipIndex = i + 1;
            activeClipName = clipName;
            final tempClipPath = p.join(
              tempCacheDir.path,
              'temp_${segment.index}_${DateTime.now().millisecondsSinceEpoch}.mp4',
            );
            _trackedTempFiles.add(tempClipPath);

            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.processing,
                currentClipIndex: i + 1,
                totalClips: totalClips,
                currentClipName: clipName,
                currentClipProgress: 0.0,
                overallProgress: i / totalClips,
                stageLabel: 'Encoding clip ${i + 1} of $totalClips...',
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );

            // Render text overlay to PNG if resolved message exists
            String? tempOverlayPng;
            final planItem =
                effectivePlan?.items.cast<ClipPlanItem?>().firstWhere(
                      (item) => item?.index == segment.index,
                      orElse: () => null,
                    );

            final hasPrimary = planItem?.resolvedMessage != null &&
                planItem!.resolvedMessage!.trim().isNotEmpty;
            final hasSecondary = planItem?.resolvedSecondaryMessage != null &&
                planItem!.resolvedSecondaryMessage!.trim().isNotEmpty;
            if ((hasPrimary || hasSecondary) && effectivePlan != null) {
              tempOverlayPng = p.join(
                tempCacheDir.path,
                'overlay_${segment.index}_${DateTime.now().millisecondsSinceEpoch}.png',
              );
              _trackedTempFiles.add(tempOverlayPng);

              await OverlayRenderer.renderToPngFile(
                text: planItem.resolvedMessage ?? '',
                secondaryText: planItem.resolvedSecondaryMessage,
                secondaryPosition:
                    effectivePlan.overlaySpec.position.oppositeVerticalPosition,
                width: effectivePlan.canvasSpec.width,
                height: effectivePlan.canvasSpec.height,
                overlaySpec: effectivePlan.overlaySpec,
                outputPath: tempOverlayPng,
              );
            }

            try {
              await _transcodeClipWithFallback(
                inputPath: resolvedInputPath,
                segment: segment,
                tempOutputPath: tempClipPath,
                mode: mode,
                aspectRatio: aspectRatio,
                plan: effectivePlan,
                planItem: planItem,
                sourceMeta: sourceMeta,
                overlayPngPath: tempOverlayPng,
                tempCacheDir: tempCacheDir,
                totalDuration: segment.durationSeconds,
                onProgress: (clipProgress) {
                  if (!_isCancelled && !controller.isClosed) {
                    final percent = (clipProgress * 100).toInt();
                    controller.add(
                      ProcessingProgress(
                        status: ProcessingStatus.processing,
                        currentClipIndex: i + 1,
                        totalClips: totalClips,
                        currentClipName: clipName,
                        currentClipProgress: clipProgress,
                        overallProgress: (i + clipProgress) / totalClips,
                        stageLabel: 'Encoding frames ($percent%)...',
                        outputPaths: List.unmodifiable(outputPaths),
                      ),
                    );
                  }
                },
              );
            } catch (e) {
              final errStr = e.toString().toLowerCase();
              if (outputPaths.isNotEmpty &&
                  (errStr.contains('ended prematurely') ||
                      errStr.contains('empty or missing') ||
                      errStr.contains('no valid frames') ||
                      errStr.contains('eof'))) {
                AppLogger.warning(
                  'Premature EOF encountered at clip $clipName: $e. Gracefully concluding export with ${outputPaths.length} valid clips.',
                );
                controller.add(
                  ProcessingProgress(
                    status: ProcessingStatus.completed,
                    currentClipIndex: outputPaths.length,
                    totalClips: totalClips,
                    currentClipProgress: 1.0,
                    overallProgress: 1.0,
                    currentClipName:
                        'Reached end of source video ($clipName reached EOF)',
                    stageLabel: 'Complete',
                    outputPaths: List.unmodifiable(outputPaths),
                  ),
                );
                await controller.close();
                return;
              }
              rethrow;
            } finally {
              if (tempOverlayPng != null) {
                _safeDelete(tempOverlayPng);
              }
            }

            if (_isCancelled) {
              _emitCancelled(controller, i + 1, totalClips, outputPaths);
              return;
            }

            // Emit "Verifying..." at 100% clip progress
            if (!controller.isClosed) {
              controller.add(
                ProcessingProgress(
                  status: ProcessingStatus.processing,
                  currentClipIndex: i + 1,
                  totalClips: totalClips,
                  currentClipName: clipName,
                  currentClipProgress: 1.0,
                  overallProgress: (i + 0.94) / totalClips,
                  stageLabel: 'Verifying clip duration...',
                  outputPaths: List.unmodifiable(outputPaths),
                ),
              );
            }

            String finalTempClipPath = tempClipPath;

            // Probe actual duration to strictly enforce Domain Invariant #1 (Hard 180s Cap)
            try {
              final probeSession =
                  await FFprobeKit.getMediaInformation(tempClipPath);
              final mediaInfo = probeSession.getMediaInformation();
              final rawDuration = mediaInfo?.getDuration();
              final probedDuration =
                  double.tryParse(rawDuration ?? '') ?? segment.durationSeconds;

              // Enforce strict < 180.0s Shorts ceiling so AAC priming & B-frame delay never bump YouTube to 3:01.
              const clampThreshold = AppConstants.maxClipDurationSeconds - 0.1;

              if (probedDuration > clampThreshold) {
                AppLogger.warning(
                  'Clip $clipName duration (${probedDuration.toStringAsFixed(2)}s) exceeded ${clampThreshold}s. Clamping safely to ${AppConstants.effectiveShortsMaxDurationSeconds}s.',
                );
                if (!controller.isClosed) {
                  controller.add(
                    ProcessingProgress(
                      status: ProcessingStatus.processing,
                      currentClipIndex: i + 1,
                      totalClips: totalClips,
                      currentClipName: clipName,
                      currentClipProgress: 1.0,
                      overallProgress: (i + 0.96) / totalClips,
                      stageLabel: 'Trimming to safe Shorts limit (<3:00)...',
                      outputPaths: List.unmodifiable(outputPaths),
                    ),
                  );
                }

                final clampedTempPath = p.join(
                  tempCacheDir.path,
                  'clamped_${segment.index}_${DateTime.now().millisecondsSinceEpoch}.mp4',
                );
                _trackedTempFiles.add(clampedTempPath);

                final clampArgs = [
                  '-y',
                  '-i',
                  tempClipPath,
                  '-t',
                  AppConstants.effectiveShortsMaxDurationSeconds
                      .toStringAsFixed(3),
                  '-c:v',
                  'libx264',
                  '-preset',
                  'ultrafast',
                  '-c:a',
                  'copy',
                  '-avoid_negative_ts',
                  'make_zero',
                  '-movflags',
                  '+faststart',
                  clampedTempPath,
                ];

                final clampSuccess = await _executeSession(
                  clampArgs,
                  AppConstants.effectiveShortsMaxDurationSeconds,
                  (clampProg) {
                    if (!_isCancelled && !controller.isClosed) {
                      final clampPct = (clampProg * 100).toInt();
                      controller.add(
                        ProcessingProgress(
                          status: ProcessingStatus.processing,
                          currentClipIndex: i + 1,
                          totalClips: totalClips,
                          currentClipName: clipName,
                          currentClipProgress: 1.0,
                          overallProgress: (i + 0.96) / totalClips,
                          stageLabel: 'Trimming to 180s ($clampPct%)...',
                          outputPaths: List.unmodifiable(outputPaths),
                        ),
                      );
                    }
                  },
                );

                if (clampSuccess &&
                    await File(clampedTempPath).exists() &&
                    await File(clampedTempPath).length() > 0) {
                  _safeDelete(tempClipPath);
                  finalTempClipPath = clampedTempPath;
                }
              }
            } catch (e) {
              AppLogger.warning(
                'Duration verification warning for $clipName: $e',
              );
            }

            final tempFile = File(finalTempClipPath);
            if (!await tempFile.exists() || await tempFile.length() == 0) {
              if (outputPaths.isNotEmpty) {
                AppLogger.warning(
                  'Encoded clip $clipName is empty or missing (likely source EOF). Gracefully concluding export with ${outputPaths.length} valid clips.',
                );
                controller.add(
                  ProcessingProgress(
                    status: ProcessingStatus.completed,
                    currentClipIndex: outputPaths.length,
                    totalClips: totalClips,
                    currentClipProgress: 1.0,
                    overallProgress: 1.0,
                    currentClipName:
                        'Reached end of source video ($clipName reached EOF)',
                    stageLabel: 'Complete',
                    outputPaths: List.unmodifiable(outputPaths),
                  ),
                );
                await controller.close();
                return;
              }
              throw VideoProcessingException(
                'Encoded clip $clipName is empty or missing.',
              );
            }

            // Emit "Saving clip to storage..." so user knows file transfer is in progress
            if (!controller.isClosed) {
              controller.add(
                ProcessingProgress(
                  status: ProcessingStatus.processing,
                  currentClipIndex: i + 1,
                  totalClips: totalClips,
                  currentClipName: clipName,
                  currentClipProgress: 1.0,
                  overallProgress: (i + 0.98) / totalClips,
                  stageLabel: 'Saving clip to storage folder...',
                  outputPaths: List.unmodifiable(outputPaths),
                ),
              );
            }

            final finalDestinationUri = await activeWriter.writeClip(
              sourceTempFile: tempFile,
              fileName: clipName,
              duplicateHandling: duplicateHandling,
            );

            outputPaths.add(finalDestinationUri);
            _safeDelete(finalTempClipPath);

            // Emit "Saved to storage!"
            if (!controller.isClosed) {
              controller.add(
                ProcessingProgress(
                  status: ProcessingStatus.processing,
                  currentClipIndex: i + 1,
                  totalClips: totalClips,
                  currentClipName: clipName,
                  currentClipProgress: 1.0,
                  overallProgress: (i + 1.0) / totalClips,
                  stageLabel: 'Saved to storage folder!',
                  outputPaths: List.unmodifiable(outputPaths),
                ),
              );
            }
          }

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: totalClips,
              totalClips: totalClips,
              currentClipProgress: 1.0,
              overallProgress: 1.0,
              currentClipName: 'All clips generated successfully',
              stageLabel: 'Complete',
              outputPaths: List.unmodifiable(outputPaths),
            ),
          );
          await controller.close();
        } catch (e, st) {
          if (_isCancelled) {
            _emitCancelled(controller, 0, totalClips, outputPaths);
          } else {
            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.error,
                currentClipIndex: activeClipIndex > 0
                    ? activeClipIndex
                    : outputPaths.length + 1,
                totalClips: totalClips,
                currentClipName: activeClipName,
                stageLabel: 'Failed',
                errorMessage: e.toString(),
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
            controller.addError(e, st);
            await controller.close();
          }
        } finally {
          if (tempStreamedInput != null) {
            _safeDelete(tempStreamedInput);
          }
          if (tempStreamedBgImage != null) {
            _safeDelete(tempStreamedBgImage);
          }
          _cleanupAllTempFiles();
        }
      },
      onCancel: () async {
        await cancel();
      },
    );

    return controller.stream;
  }

  /// Builds a concise, diagnostic failure message combining exit code, FFmpeg stderr,
  /// timeout status, or output verification details.
  @visibleForTesting
  static String formatFailureMessage({
    required String clipName,
    required int? primaryReturnCode,
    required bool primaryTimedOut,
    required String? primaryErrorSummary,
    required String? primaryVerifyReason,
    required int? fallbackReturnCode,
    required bool fallbackTimedOut,
    required String? fallbackErrorSummary,
    required String? fallbackVerifyReason,
  }) {
    final detail = fallbackErrorSummary ??
        fallbackVerifyReason ??
        primaryErrorSummary ??
        primaryVerifyReason ??
        (fallbackTimedOut || primaryTimedOut
            ? 'FFmpeg timed out with 0 frame progress (120s idle watchdog)'
            : null);
    final code = fallbackReturnCode ?? primaryReturnCode;
    final rcTag = code != null ? ' (rc=$code)' : '';
    if (detail != null && detail.trim().isNotEmpty) {
      return 'FFmpeg failed to transcode clip: $clipName$rcTag — $detail';
    }
    return 'FFmpeg failed to transcode clip: $clipName$rcTag';
  }

  Future<({bool isValid, String? reason})> _verifyEncodedClipDetailed(
    String outputPath,
    double expectedDurationSeconds,
  ) async {
    final file = File(outputPath);
    if (!await file.exists()) {
      return (isValid: false, reason: 'Output file was not created');
    }
    final len = await file.length();
    if (len <= 1024) {
      return (
        isValid: false,
        reason: 'Output clip is empty/too small ($len bytes)',
      );
    }

    try {
      final probeSession = await FFprobeKit.getMediaInformation(outputPath);
      final info = probeSession.getMediaInformation();
      if (info == null) {
        return (
          isValid: false,
          reason: 'FFprobe could not read generated MP4 container',
        );
      }

      final streams = info.getStreams();
      final hasValidVideoStream = streams.any(
        (s) =>
            s.getType() == 'video' &&
            (s.getWidth() ?? 0) > 0 &&
            (s.getHeight() ?? 0) > 0,
      );
      if (!hasValidVideoStream) {
        return (
          isValid: false,
          reason: 'Generated MP4 contains no valid video stream',
        );
      }

      final probedDuration = double.tryParse(info.getDuration() ?? '0') ?? 0.0;
      if (expectedDurationSeconds > 0.5 && probedDuration <= 0.1) {
        return (
          isValid: false,
          reason:
              'Generated clip duration was ${probedDuration.toStringAsFixed(2)}s',
        );
      }
      return (isValid: true, reason: null);
    } catch (_) {
      return (isValid: true, reason: null);
    }
  }

  Future<void> _transcodeClipWithFallback({
    required String inputPath,
    required ClipSegment segment,
    required String tempOutputPath,
    required SplitMode mode,
    required AspectRatioOption aspectRatio,
    required ClipPlan? plan,
    required ClipPlanItem? planItem,
    required VideoMetadata sourceMeta,
    required String? overlayPngPath,
    required Directory tempCacheDir,
    required double totalDuration,
    required void Function(double) onProgress,
  }) async {
    final is4kPrimary = plan?.canvasSpec.resolution ==
            CanvasResolution.ultraHd4k ||
        (plan != null &&
            (plan.canvasSpec.width > 1920 || plan.canvasSpec.height > 1920));
    final primaryThreads = recommendedMobileThreads(
      processorCount: Platform.numberOfProcessors,
      isAndroid: Platform.isAndroid,
      is4k: is4kPrimary,
    );

    // 1. Primary Software Transcode (libx264 veryfast matching Web Tester, mobile thread-capped)
    final primaryArgs = SplitCommandBuilder.buildArguments(
      inputPath: inputPath,
      segment: segment,
      outputPath: tempOutputPath,
      aspectRatio: aspectRatio,
      plan: plan,
      sourceMeta: sourceMeta,
      overlayPngPath: overlayPngPath,
      cpuThreads: primaryThreads,
    );

    final primaryOutcome = await _executeSessionDetailed(
      primaryArgs,
      totalDuration,
      onProgress,
    );
    String? primaryVerifyReason;
    if (primaryOutcome.success) {
      final verify = await _verifyEncodedClipDetailed(
        tempOutputPath,
        segment.durationSeconds,
      );
      if (verify.isValid) {
        PerfTrace.instance.recordEncoder('libx264-veryfast');
        return;
      }
      primaryVerifyReason = verify.reason;
      AppLogger.warning(
        'Primary libx264 encoder produced an invalid clip (${segment.formattedName}): ${verify.reason}. Retrying with low-memory fallback...',
      );
    }

    _safeDelete(tempOutputPath);

    if (_isCancelled) return;

    // 2. Low-Memory Compatibility Fallback (capped threads, ultrafast/main, step down 4K->1080p if needed)
    AppLogger.warning(
      'Primary transcode failed on ${segment.formattedName} '
      '(rc=${primaryOutcome.returnCode}, reason=${primaryOutcome.errorSummary ?? primaryVerifyReason}). '
      'Retrying with low-memory compatibility fallback...',
    );

    ClipPlan? fallbackPlan = plan;
    String? fallbackOverlayPng = overlayPngPath;
    String? tempFallbackOverlayPng;

    if (is4kPrimary && fallbackPlan != null) {
      fallbackPlan = fallbackPlan.copyWith(
        canvasSpec: fallbackPlan.canvasSpec.copyWith(
          resolution: CanvasResolution.standard1080p,
        ),
      );
      if (overlayPngPath != null && planItem != null) {
        tempFallbackOverlayPng = p.join(
          tempCacheDir.path,
          'overlay_fallback_${segment.index}_${DateTime.now().millisecondsSinceEpoch}.png',
        );
        _trackedTempFiles.add(tempFallbackOverlayPng);
        await OverlayRenderer.renderToPngFile(
          text: planItem.resolvedMessage ?? '',
          secondaryText: planItem.resolvedSecondaryMessage,
          secondaryPosition:
              fallbackPlan.overlaySpec.position.oppositeVerticalPosition,
          width: fallbackPlan.canvasSpec.width,
          height: fallbackPlan.canvasSpec.height,
          overlaySpec: fallbackPlan.overlaySpec,
          outputPath: tempFallbackOverlayPng,
        );
        fallbackOverlayPng = tempFallbackOverlayPng;
      }
    }

    try {
      final fallbackArgs = SplitCommandBuilder.buildArguments(
        inputPath: inputPath,
        segment: segment,
        outputPath: tempOutputPath,
        aspectRatio: aspectRatio,
        plan: fallbackPlan,
        sourceMeta: sourceMeta,
        overlayPngPath: fallbackOverlayPng,
        cpuThreads: math.min(primaryThreads, 2),
        isSoftwareFallback: true,
      );

      final fallbackOutcome = await _executeSessionDetailed(
        fallbackArgs,
        totalDuration,
        onProgress,
      );
      String? fallbackVerifyReason;
      if (fallbackOutcome.success) {
        final verify = await _verifyEncodedClipDetailed(
          tempOutputPath,
          segment.durationSeconds,
        );
        if (verify.isValid) {
          PerfTrace.instance.recordEncoder('libx264-main-fallback');
          return;
        }
        fallbackVerifyReason = verify.reason;
      }

      throw VideoProcessingException(
        formatFailureMessage(
          clipName: segment.formattedName,
          primaryReturnCode: primaryOutcome.returnCode,
          primaryTimedOut: primaryOutcome.timedOut,
          primaryErrorSummary: primaryOutcome.errorSummary,
          primaryVerifyReason: primaryVerifyReason,
          fallbackReturnCode: fallbackOutcome.returnCode,
          fallbackTimedOut: fallbackOutcome.timedOut,
          fallbackErrorSummary: fallbackOutcome.errorSummary,
          fallbackVerifyReason: fallbackVerifyReason,
        ),
        returnCode: fallbackOutcome.returnCode ?? primaryOutcome.returnCode,
        executionLogs: fallbackOutcome.rawLogs ?? primaryOutcome.rawLogs,
      );
    } finally {
      if (tempFallbackOverlayPng != null) {
        _safeDelete(tempFallbackOverlayPng);
      }
    }
  }

  Future<bool> _executeSession(
    List<String> args,
    double totalDuration,
    void Function(double) onProgress, {
    Duration? timeout,
  }) async {
    final outcome = await _executeSessionDetailed(
      args,
      totalDuration,
      onProgress,
      timeout: timeout,
    );
    return outcome.success;
  }

  Future<
      ({
        bool success,
        int? returnCode,
        bool timedOut,
        String? errorSummary,
        String? rawLogs,
      })> _executeSessionDetailed(
    List<String> args,
    double totalDuration,
    void Function(double) onProgress, {
    Duration? timeout,
  }) async {
    final completer = Completer<
        ({
          bool success,
          int? returnCode,
          bool timedOut,
          String? errorSummary,
          String? rawLogs,
        })>();
    final idleTimeout = timeout ?? const Duration(seconds: 120);
    final maxWallClock = Duration(
      seconds: math.max(
        idleTimeout.inSeconds,
        (totalDuration * 12 + 120).clamp(180.0, 1800.0).toInt(),
      ),
    );
    final startedAt = DateTime.now();
    var lastProgressAt = startedAt;
    var lastTimeMs = -1;
    var lastFrameNumber = -1;
    final recentLogs = <String>[];

    final session = await FFmpegKit.executeWithArgumentsAsync(
      args,
      (completedSession) async {
        final code = await completedSession.getReturnCode();
        final isSuccess = ReturnCode.isSuccess(code);
        String? fullLogs;
        if (!isSuccess && !_isCancelled) {
          try {
            fullLogs = await completedSession.getAllLogsAsString();
          } catch (_) {}
          if ((fullLogs == null || fullLogs.trim().isEmpty) &&
              recentLogs.isNotEmpty) {
            fullLogs = recentLogs.join('\n');
          }
          if (fullLogs != null && fullLogs.trim().isNotEmpty) {
            final snippet = fullLogs.length > 1500
                ? fullLogs.substring(fullLogs.length - 1500)
                : fullLogs;
            AppLogger.error(
              'FFmpeg session failure (rc=${code?.getValue()}):\n$snippet',
            );
          }
        }
        if (!completer.isCompleted) {
          completer.complete(
            (
              success: isSuccess,
              returnCode: code?.getValue(),
              timedOut: false,
              errorSummary: isSuccess ? null : extractErrorSummary(fullLogs),
              rawLogs: fullLogs,
            ),
          );
        }
      },
      (log) {
        final msg = log.getMessage().trim();
        if (msg.isNotEmpty) {
          recentLogs.add(msg);
          if (recentLogs.length > 60) {
            recentLogs.removeAt(0);
          }
        }
      },
      (statistics) {
        final timeMs = statistics.getTime();
        final frameNum = statistics.getVideoFrameNumber();
        if (timeMs > lastTimeMs || frameNum > lastFrameNumber) {
          lastTimeMs = timeMs;
          lastFrameNumber = frameNum;
          lastProgressAt = DateTime.now();
        }
        if (totalDuration > 0) {
          final progress = (timeMs / (totalDuration * 1000.0)).clamp(0.0, 1.0);
          onProgress(progress);
        }
      },
    );

    _activeSessionId = session.getSessionId();

    Timer? watchdog;
    watchdog = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (completer.isCompleted) return;
      final now = DateTime.now();
      final idleDuration = now.difference(lastProgressAt);
      final elapsed = now.difference(startedAt);
      if (idleDuration >= idleTimeout || elapsed >= maxWallClock) {
        AppLogger.error(
          'FFmpeg session timed out (idle=${idleDuration.inSeconds}s, elapsed=${elapsed.inSeconds}s, duration=${totalDuration}s). Aborting hung session $_activeSessionId...',
        );
        try {
          await FFmpegKit.cancel(_activeSessionId);
        } catch (_) {}
        final bufferedLogs =
            recentLogs.isNotEmpty ? recentLogs.join('\n') : null;
        if (!completer.isCompleted) {
          completer.complete(
            (
              success: false,
              returnCode: null,
              timedOut: true,
              errorSummary: extractErrorSummary(bufferedLogs) ??
                  'Timed out after ${idleDuration.inSeconds}s without frame progress',
              rawLogs: bufferedLogs,
            ),
          );
        }
      }
    });

    try {
      return await completer.future;
    } finally {
      watchdog.cancel();
      _activeSessionId = null;
    }
  }

  @override
  Stream<ProcessingProgress> splitCustom({
    required String inputPath,
    required CustomClipPlan plan,
    required String outputDirectoryPath,
    ClipWriter? clipWriter,
    DuplicateHandling duplicateHandling = DuplicateHandling.overwrite,
  }) {
    late StreamController<ProcessingProgress> controller;
    _isCancelled = false;

    controller = StreamController<ProcessingProgress>(
      onListen: () async {
        final totalClips = plan.items.length;
        final outputPaths = <String>[];
        String? tempStreamedInput;
        var activeClipIndex = 0;
        var activeClipName = '';

        try {
          final prep = await _prepareTempSpaceAndInput(
            inputPath: inputPath,
            streamPrefix: 'source_custom_split',
          );
          final tempCacheDir = prep.tempCacheDir;
          final resolvedInputPath = prep.resolvedInputPath;
          tempStreamedInput = prep.newlyStreamedInputPath;

          final customFolderName =
              FolderLayoutResolver.sanitizeFolderName(plan.baseName);
          final activeWriter = clipWriter ??
              await ClipWriterFactory.resolveWriter(
                preferredSafUri: outputDirectoryPath.startsWith('content://')
                    ? outputDirectoryPath
                    : null,
                subfolderName: customFolderName,
                customRelativePath: outputDirectoryPath.startsWith('Movies/')
                    ? '$outputDirectoryPath/$customFolderName'
                    : 'Movies/StoryFeed/$customFolderName',
              );

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.preparing,
              currentClipIndex: 0,
              totalClips: totalClips,
              currentClipName: 'Initializing custom split...',
            ),
          );

          for (int i = 0; i < totalClips; i++) {
            if (_isCancelled) {
              _emitCancelled(controller, i + 1, totalClips, outputPaths);
              return;
            }

            final item = plan.items[i];
            final clipName = item.displayName;
            activeClipIndex = i + 1;
            activeClipName = clipName;
            final tempClipPath = p.join(
              tempCacheDir.path,
              'custom_${i + 1}_${DateTime.now().millisecondsSinceEpoch}.mp4',
            );
            _trackedTempFiles.add(tempClipPath);

            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.processing,
                currentClipIndex: i + 1,
                totalClips: totalClips,
                currentClipName: clipName,
                currentClipProgress: 0.0,
                overallProgress: i / totalClips,
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );

            final threads = recommendedMobileThreads(
              processorCount: Platform.numberOfProcessors,
              isAndroid: Platform.isAndroid,
              is4k: false,
            );
            final args = <String>[
              '-y',
              '-ss',
              item.startSeconds.toStringAsFixed(3),
              '-i',
              resolvedInputPath,
              '-t',
              item.durationSeconds.toStringAsFixed(3),
            ];

            if (plan.splitMethod == SplitMethod.fast) {
              args.addAll(['-c', 'copy', '-avoid_negative_ts', 'make_zero']);
            } else {
              args.addAll([
                '-threads',
                threads.toString(),
                '-c:v',
                'libx264',
                '-preset',
                'ultrafast',
                '-crf',
                '23',
                '-c:a',
                'aac',
                '-b:a',
                '128k',
                '-pix_fmt',
                'yuv420p',
                '-movflags',
                '+faststart',
              ]);
            }
            args.add(tempClipPath);

            final outcome = await _executeSessionDetailed(
              args,
              item.durationSeconds,
              (clipProg) {
                if (!_isCancelled && !controller.isClosed) {
                  controller.add(
                    ProcessingProgress(
                      status: ProcessingStatus.processing,
                      currentClipIndex: i + 1,
                      totalClips: totalClips,
                      currentClipName: clipName,
                      currentClipProgress: clipProg,
                      overallProgress: (i + clipProg) / totalClips,
                      outputPaths: List.unmodifiable(outputPaths),
                    ),
                  );
                }
              },
            );

            if (_isCancelled) {
              _emitCancelled(controller, i + 1, totalClips, outputPaths);
              return;
            }

            if (!outcome.success) {
              throw VideoProcessingException(
                formatFailureMessage(
                  clipName: clipName,
                  primaryReturnCode: outcome.returnCode,
                  primaryTimedOut: outcome.timedOut,
                  primaryErrorSummary: outcome.errorSummary,
                  primaryVerifyReason: null,
                  fallbackReturnCode: null,
                  fallbackTimedOut: false,
                  fallbackErrorSummary: null,
                  fallbackVerifyReason: null,
                ),
                returnCode: outcome.returnCode,
                executionLogs: outcome.rawLogs,
              );
            }

            final tempFile = File(tempClipPath);
            if (!await tempFile.exists() || await tempFile.length() == 0) {
              throw VideoProcessingException(
                'Split clip $clipName is empty or missing.',
              );
            }

            final finalUri = await activeWriter.writeClip(
              sourceTempFile: tempFile,
              fileName: clipName,
              duplicateHandling: duplicateHandling,
            );

            outputPaths.add(finalUri);
            _safeDelete(tempClipPath);
          }

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: totalClips,
              totalClips: totalClips,
              currentClipProgress: 1.0,
              overallProgress: 1.0,
              currentClipName: 'All custom clips generated successfully',
              outputPaths: List.unmodifiable(outputPaths),
            ),
          );
          await controller.close();
        } catch (e, st) {
          if (_isCancelled) {
            _emitCancelled(controller, 0, totalClips, outputPaths);
          } else {
            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.error,
                currentClipIndex: activeClipIndex > 0
                    ? activeClipIndex
                    : outputPaths.length + 1,
                totalClips: totalClips,
                currentClipName: activeClipName,
                stageLabel: 'Failed',
                errorMessage: e.toString(),
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
            controller.addError(e, st);
            await controller.close();
          }
        } finally {
          if (tempStreamedInput != null) _safeDelete(tempStreamedInput);
          _cleanupAllTempFiles();
        }
      },
      onCancel: () async {
        await cancel();
      },
    );

    return controller.stream;
  }

  @override
  Stream<ProcessingProgress> exportEditProject({
    required String inputPath,
    required EditProject project,
    required String outputDirectoryPath,
    ClipWriter? clipWriter,
    DuplicateHandling duplicateHandling = DuplicateHandling.overwrite,
  }) {
    late StreamController<ProcessingProgress> controller;
    _isCancelled = false;

    controller = StreamController<ProcessingProgress>(
      onListen: () async {
        final outputPaths = <String>[];
        String resolvedInputPath = inputPath;
        String? tempStreamedInput;
        String? tempOverlayPng;

        try {
          final freeBytes = await StorageBridge.getFreeDiskSpace();
          const minRequiredBytes = 250 * 1024 * 1024;
          if (freeBytes < minRequiredBytes) {
            throw const StorageAccessException(
              'Insufficient storage space. At least 250MB free space required.',
              path: 'device_storage',
            );
          }

          if (inputPath.startsWith('content://')) {
            final tempDir = await getTemporaryDirectory();
            tempStreamedInput = p.join(
              tempDir.path,
              'source_editor_${DateTime.now().millisecondsSinceEpoch}.mp4',
            );
            _trackedTempFiles.add(tempStreamedInput);
            resolvedInputPath = await StorageBridge.copyContentUriToTempFile(
              contentUri: inputPath,
              tempDestPath: tempStreamedInput,
            );
          }

          final activeWriter = clipWriter ??
              await ClipWriterFactory.resolveWriter(
                preferredSafUri: outputDirectoryPath.startsWith('content://')
                    ? outputDirectoryPath
                    : null,
              );

          final tempCacheDir = await getTemporaryDirectory();
          final tempExportPath = p.join(
            tempCacheDir.path,
            'editor_export_${DateTime.now().millisecondsSinceEpoch}.mp4',
          );
          _trackedTempFiles.add(tempExportPath);

          controller.add(
            const ProcessingProgress(
              status: ProcessingStatus.preparing,
              currentClipIndex: 0,
              totalClips: 1,
              currentClipName: 'Compiling studio edit...',
            ),
          );

          if (project.textOverlay != null &&
              project.textOverlay!.text.trim().isNotEmpty) {
            final (cw, ch) = project.canvas.aspectRatio.dimensions;
            final overlayW = cw > 0 ? cw : project.sourceWidth;
            final overlayH = ch > 0 ? ch : project.sourceHeight;

            tempOverlayPng = p.join(
              tempCacheDir.path,
              'edit_overlay_${DateTime.now().millisecondsSinceEpoch}.png',
            );
            _trackedTempFiles.add(tempOverlayPng);

            await OverlayRenderer.renderToPngFile(
              text: project.textOverlay!.text,
              width: overlayW,
              height: overlayH,
              overlaySpec: split_overlay.OverlaySpec(
                fontSize: project.textOverlay!.fontSize.toDouble(),
                textColorValue: project.textOverlay!.fontColorHex,
                boxColorValue:
                    project.textOverlay!.backgroundColorHex ?? 0x80000000,
              ),
              outputPath: tempOverlayPng,
            );
          }

          final primaryCmd = EditorFilterCompiler.compileExport(
            project: project,
            resolvedInputPath: resolvedInputPath,
            outputPath: tempExportPath,
            renderedTextPngPath: tempOverlayPng,
            isSoftwareFallback: false,
          );

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.processing,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipName: project.title,
              currentClipProgress: 0.0,
              overallProgress: 0.0,
            ),
          );

          var success = await _executeSession(
            primaryCmd.arguments,
            project.outputDuration,
            (progress) {
              if (!_isCancelled && !controller.isClosed) {
                controller.add(
                  ProcessingProgress(
                    status: ProcessingStatus.processing,
                    currentClipIndex: 1,
                    totalClips: 1,
                    currentClipName: project.title,
                    currentClipProgress: progress,
                    overallProgress: progress,
                  ),
                );
              }
            },
          );

          if (!success && !_isCancelled) {
            AppLogger.warning(
              'Primary edit export failed. Retrying with software fallback...',
            );
            final fallbackCmd = EditorFilterCompiler.compileExport(
              project: project,
              resolvedInputPath: resolvedInputPath,
              outputPath: tempExportPath,
              renderedTextPngPath: tempOverlayPng,
              isSoftwareFallback: true,
            );

            success = await _executeSession(
              fallbackCmd.arguments,
              project.outputDuration,
              (progress) {
                if (!_isCancelled && !controller.isClosed) {
                  controller.add(
                    ProcessingProgress(
                      status: ProcessingStatus.processing,
                      currentClipIndex: 1,
                      totalClips: 1,
                      currentClipName: project.title,
                      currentClipProgress: progress,
                      overallProgress: progress,
                    ),
                  );
                }
              },
            );
          }

          if (_isCancelled) {
            _emitCancelled(controller, 1, 1, outputPaths);
            return;
          }

          if (!success) {
            throw VideoProcessingException(
              'FFmpeg failed to export edit project: ${project.title}',
            );
          }

          final tempFile = File(tempExportPath);
          if (!await tempFile.exists() || await tempFile.length() == 0) {
            throw const VideoProcessingException(
              'Exported video is empty or missing.',
            );
          }

          final outputFileName = '${project.title}.mp4';
          final finalUri = await activeWriter.writeClip(
            sourceTempFile: tempFile,
            fileName: outputFileName,
            duplicateHandling: duplicateHandling,
          );

          outputPaths.add(finalUri);
          _safeDelete(tempExportPath);

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipProgress: 1.0,
              overallProgress: 1.0,
              currentClipName: 'Edit export complete',
              outputPaths: List.unmodifiable(outputPaths),
            ),
          );
          await controller.close();
        } catch (e, st) {
          if (_isCancelled) {
            _emitCancelled(controller, 0, 1, outputPaths);
          } else {
            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.error,
                currentClipIndex: 1,
                totalClips: 1,
                errorMessage: e.toString(),
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
            controller.addError(e, st);
            await controller.close();
          }
        } finally {
          if (tempStreamedInput != null) _safeDelete(tempStreamedInput);
          if (tempOverlayPng != null) _safeDelete(tempOverlayPng);
          _cleanupAllTempFiles();
        }
      },
      onCancel: () async {
        await cancel();
      },
    );

    return controller.stream;
  }

  @override
  Future<String> generateEditPreview({
    required String inputPath,
    required EditProject project,
    double previewDurationSeconds = 5.0,
  }) async {
    final tempCacheDir = await getTemporaryDirectory();
    final previewPath = p.join(
      tempCacheDir.path,
      'preview_${project.id}_${DateTime.now().millisecondsSinceEpoch}.mp4',
    );
    _trackedTempFiles.add(previewPath);

    String resolvedInputPath = inputPath;
    String? tempStreamedInput;

    try {
      if (inputPath.startsWith('content://')) {
        tempStreamedInput = p.join(
          tempCacheDir.path,
          'preview_source_${DateTime.now().millisecondsSinceEpoch}.mp4',
        );
        _trackedTempFiles.add(tempStreamedInput);
        resolvedInputPath = await StorageBridge.copyContentUriToTempFile(
          contentUri: inputPath,
          tempDestPath: tempStreamedInput,
        );
      }

      final cmdArgs = EditorFilterCompiler.compilePreview(
        project: project,
        resolvedInputPath: resolvedInputPath,
        previewOutputPath: previewPath,
        previewDurationSeconds: previewDurationSeconds,
      );

      final success = await _executeSession(
        cmdArgs,
        previewDurationSeconds,
        (_) {},
      );

      if (!success) {
        throw const VideoProcessingException(
          'Failed to generate quick preview.',
        );
      }

      return previewPath;
    } finally {
      if (tempStreamedInput != null) _safeDelete(tempStreamedInput);
    }
  }

  @override
  Stream<ProcessingProgress> convertVideo({
    required String inputPath,
    required ConvertConfig config,
    required double durationSeconds,
    required String outputDirectoryPath,
    ClipWriter? clipWriter,
    DuplicateHandling duplicateHandling = DuplicateHandling.overwrite,
  }) {
    late StreamController<ProcessingProgress> controller;
    _isCancelled = false;

    controller = StreamController<ProcessingProgress>(
      onListen: () async {
        final outputPaths = <String>[];
        String resolvedInputPath = inputPath;
        String? tempStreamedInput;

        try {
          final freeBytes = await StorageBridge.getFreeDiskSpace();
          const minRequiredBytes = 150 * 1024 * 1024;
          if (freeBytes < minRequiredBytes) {
            throw const StorageAccessException(
              'Insufficient storage space. At least 150MB free space required.',
              path: 'device_storage',
            );
          }

          if (inputPath.startsWith('content://')) {
            final tempDir = await getTemporaryDirectory();
            tempStreamedInput = p.join(
              tempDir.path,
              'source_convert_${DateTime.now().millisecondsSinceEpoch}.mp4',
            );
            _trackedTempFiles.add(tempStreamedInput);
            resolvedInputPath = await StorageBridge.copyContentUriToTempFile(
              contentUri: inputPath,
              tempDestPath: tempStreamedInput,
            );
          }

          final activeWriter = clipWriter ??
              await ClipWriterFactory.resolveWriter(
                preferredSafUri: outputDirectoryPath.startsWith('content://')
                    ? outputDirectoryPath
                    : null,
              );

          final ext = config.effectiveExtension;
          final tempCacheDir = await getTemporaryDirectory();
          final tempExportPath = p.join(
            tempCacheDir.path,
            'convert_${DateTime.now().millisecondsSinceEpoch}$ext',
          );
          _trackedTempFiles.add(tempExportPath);

          controller.add(
            const ProcessingProgress(
              status: ProcessingStatus.preparing,
              currentClipIndex: 0,
              totalClips: 1,
              currentClipName: 'Configuring conversion...',
            ),
          );

          const compiler = ConvertFilterCompiler();
          final cmdArgs = compiler.compile(
            inputPath: resolvedInputPath,
            outputPath: tempExportPath,
            config: config,
            durationSeconds: durationSeconds,
          );

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.processing,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipName: 'Converting to ${config.format.displayName}',
              currentClipProgress: 0.0,
              overallProgress: 0.0,
            ),
          );

          final success = await _executeSession(cmdArgs, durationSeconds, (
            progress,
          ) {
            if (!_isCancelled && !controller.isClosed) {
              controller.add(
                ProcessingProgress(
                  status: ProcessingStatus.processing,
                  currentClipIndex: 1,
                  totalClips: 1,
                  currentClipName: 'Converting to ${config.format.displayName}',
                  currentClipProgress: progress,
                  overallProgress: progress,
                ),
              );
            }
          });

          if (_isCancelled) {
            _emitCancelled(controller, 1, 1, outputPaths);
            return;
          }

          if (!success) {
            throw VideoProcessingException(
              'FFmpeg conversion failed for format: ${config.format.displayName}',
            );
          }

          final tempFile = File(tempExportPath);
          if (!await tempFile.exists() || await tempFile.length() == 0) {
            throw const VideoProcessingException(
              'Converted output file is empty or missing.',
            );
          }

          final baseName = config.customFileName?.trim().isNotEmpty == true
              ? config.customFileName!.trim()
              : p.basenameWithoutExtension(inputPath);
          final outputFileName = '$baseName$ext';

          final finalUri = await activeWriter.writeClip(
            sourceTempFile: tempFile,
            fileName: outputFileName,
            duplicateHandling: duplicateHandling,
          );

          outputPaths.add(finalUri);
          _safeDelete(tempExportPath);

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipProgress: 1.0,
              overallProgress: 1.0,
              currentClipName: 'Conversion completed successfully',
              outputPaths: List.unmodifiable(outputPaths),
            ),
          );
          await controller.close();
        } catch (e, st) {
          if (_isCancelled) {
            _emitCancelled(controller, 0, 1, outputPaths);
          } else {
            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.error,
                currentClipIndex: 1,
                totalClips: 1,
                errorMessage: e.toString(),
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
            controller.addError(e, st);
            await controller.close();
          }
        } finally {
          if (tempStreamedInput != null) _safeDelete(tempStreamedInput);
          _cleanupAllTempFiles();
        }
      },
      onCancel: () async {
        await cancel();
      },
    );

    return controller.stream;
  }

  @override
  Stream<ProcessingProgress> processAudioStudio({
    required AudioStudioConfig config,
    required String outputDirectoryPath,
    ClipWriter? clipWriter,
    DuplicateHandling duplicateHandling = DuplicateHandling.overwrite,
  }) {
    late StreamController<ProcessingProgress> controller;
    _isCancelled = false;

    controller = StreamController<ProcessingProgress>(
      onListen: () async {
        final outputPaths = <String>[];
        String resolvedInputPath = config.videoPath;
        String? tempStreamedInput;
        String? tempStreamedMusic;
        String? tempStreamedVo;

        try {
          final freeBytes = await StorageBridge.getFreeDiskSpace();
          const minRequiredBytes = 150 * 1024 * 1024;
          if (freeBytes < minRequiredBytes) {
            throw const StorageAccessException(
              'Insufficient storage space. At least 150MB free space required.',
              path: 'device_storage',
            );
          }

          final tempDir = await getTemporaryDirectory();

          if (config.videoPath.startsWith('content://')) {
            tempStreamedInput = p.join(
              tempDir.path,
              'source_audio_video_${DateTime.now().millisecondsSinceEpoch}.mp4',
            );
            _trackedTempFiles.add(tempStreamedInput);
            resolvedInputPath = await StorageBridge.copyContentUriToTempFile(
              contentUri: config.videoPath,
              tempDestPath: tempStreamedInput,
            );
          }

          String? resolvedMusicPath = config.musicTrack?.sourcePath;
          if (resolvedMusicPath != null &&
              resolvedMusicPath.startsWith('content://')) {
            tempStreamedMusic = p.join(
              tempDir.path,
              'music_${DateTime.now().millisecondsSinceEpoch}.mp3',
            );
            _trackedTempFiles.add(tempStreamedMusic);
            resolvedMusicPath = await StorageBridge.copyContentUriToTempFile(
              contentUri: resolvedMusicPath,
              tempDestPath: tempStreamedMusic,
            );
          }

          String? resolvedVoPath = config.voiceoverTrack?.sourcePath;
          if (resolvedVoPath != null &&
              resolvedVoPath.startsWith('content://')) {
            tempStreamedVo = p.join(
              tempDir.path,
              'vo_${DateTime.now().millisecondsSinceEpoch}.m4a',
            );
            _trackedTempFiles.add(tempStreamedVo);
            resolvedVoPath = await StorageBridge.copyContentUriToTempFile(
              contentUri: resolvedVoPath,
              tempDestPath: tempStreamedVo,
            );
          }

          final resolvedConfig = config.copyWith(
            videoPath: resolvedInputPath,
            musicTrack: config.musicTrack?.copyWith(
              sourcePath: resolvedMusicPath,
            ),
            voiceoverTrack: config.voiceoverTrack?.copyWith(
              sourcePath: resolvedVoPath,
            ),
          );

          final activeWriter = clipWriter ??
              await ClipWriterFactory.resolveWriter(
                preferredSafUri: outputDirectoryPath.startsWith('content://')
                    ? outputDirectoryPath
                    : null,
              );

          final ext = resolvedConfig.effectiveExtension;
          final tempExportPath = p.join(
            tempDir.path,
            'audio_studio_${DateTime.now().millisecondsSinceEpoch}$ext',
          );
          _trackedTempFiles.add(tempExportPath);

          controller.add(
            const ProcessingProgress(
              status: ProcessingStatus.preparing,
              currentClipIndex: 0,
              totalClips: 1,
              currentClipName: 'Configuring audio mix...',
            ),
          );

          bool hasSourceAudio = true;
          try {
            final meta = await getMetadata(resolvedInputPath);
            hasSourceAudio = meta.duration > Duration.zero;
          } catch (_) {
            hasSourceAudio = true;
          }

          const compiler = AudioStudioCompiler();
          final cmdArgs = compiler.compile(
            config: resolvedConfig,
            outputPath: tempExportPath,
            hasSourceAudio: hasSourceAudio,
          );

          controller.add(
            const ProcessingProgress(
              status: ProcessingStatus.processing,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipName: 'Mixing audio studio tracks...',
              currentClipProgress: 0.0,
              overallProgress: 0.0,
            ),
          );

          final success = await _executeSession(
            cmdArgs,
            resolvedConfig.videoDurationSeconds,
            (progress) {
              if (!_isCancelled && !controller.isClosed) {
                controller.add(
                  ProcessingProgress(
                    status: ProcessingStatus.processing,
                    currentClipIndex: 1,
                    totalClips: 1,
                    currentClipName: 'Mixing audio studio tracks...',
                    currentClipProgress: progress,
                    overallProgress: progress,
                  ),
                );
              }
            },
          );

          if (_isCancelled) {
            _emitCancelled(controller, 1, 1, outputPaths);
            return;
          }

          if (!success) {
            throw const VideoProcessingException(
              'FFmpeg audio studio processing failed.',
            );
          }

          final tempFile = File(tempExportPath);
          if (!await tempFile.exists() || await tempFile.length() == 0) {
            throw const VideoProcessingException(
              'Audio studio output file is empty or missing.',
            );
          }

          final baseName =
              resolvedConfig.customFileName?.trim().isNotEmpty == true
                  ? resolvedConfig.customFileName!.trim()
                  : '${p.basenameWithoutExtension(resolvedInputPath)}_audio';
          final outputFileName = '$baseName$ext';

          final finalUri = await activeWriter.writeClip(
            sourceTempFile: tempFile,
            fileName: outputFileName,
            duplicateHandling: duplicateHandling,
          );

          outputPaths.add(finalUri);
          _safeDelete(tempExportPath);

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipProgress: 1.0,
              overallProgress: 1.0,
              currentClipName: 'Audio Studio export complete',
              outputPaths: List.unmodifiable(outputPaths),
            ),
          );
          await controller.close();
        } catch (e, st) {
          if (_isCancelled) {
            _emitCancelled(controller, 0, 1, outputPaths);
          } else {
            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.error,
                currentClipIndex: 1,
                totalClips: 1,
                errorMessage: e.toString(),
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
            controller.addError(e, st);
            await controller.close();
          }
        } finally {
          if (tempStreamedInput != null) _safeDelete(tempStreamedInput);
          if (tempStreamedMusic != null) _safeDelete(tempStreamedMusic);
          if (tempStreamedVo != null) _safeDelete(tempStreamedVo);
          _cleanupAllTempFiles();
        }
      },
      onCancel: () async {
        await cancel();
      },
    );

    return controller.stream;
  }

  @override
  Future<String> captureSingleFrame({
    required String inputPath,
    required double timestampSeconds,
    required ScreenshotImageFormat format,
    int jpegQuality = 90,
    String? outputFilePath,
  }) async {
    _isCancelled = false;
    final tempDir = await getTemporaryDirectory();
    final ext = format.extension;
    final outputPath = outputFilePath ??
        p.join(
          tempDir.path,
          'screenshot_${DateTime.now().millisecondsSinceEpoch}_${(timestampSeconds * 1000).round()}$ext',
        );

    final args = ScreenshotCompiler.buildCaptureArgs(
      inputPath: inputPath,
      timestampSeconds: timestampSeconds,
      outputPath: outputPath,
      format: format,
      jpegQuality: jpegQuality,
    );

    AppLogger.info(
      'FFmpeg captureSingleFrame command: ffmpeg ${args.join(' ')}',
    );
    final session = await FFmpegKit.executeWithArguments(args);
    _activeSessionId = session.getSessionId();
    final returnCode = await session.getReturnCode();

    if (ReturnCode.isSuccess(returnCode)) {
      final outputFile = File(outputPath);
      if (!outputFile.existsSync() || outputFile.lengthSync() == 0) {
        throw const VideoProcessingException(
          'Screenshot output file was empty',
        );
      }
      _trackedTempFiles.add(outputPath);
      return outputPath;
    } else {
      final logs = await session.getAllLogsAsString();
      throw VideoProcessingException('Screenshot capture failed: $logs');
    }
  }

  @override
  Stream<ProcessingProgress> captureScreenshots({
    required ScreenshotConfig config,
    required String outputDirectoryPath,
    ClipWriter? clipWriter,
    DuplicateHandling duplicateHandling = DuplicateHandling.overwrite,
  }) {
    late StreamController<ProcessingProgress> controller;
    _isCancelled = false;

    controller = StreamController<ProcessingProgress>(
      onListen: () async {
        final outputPaths = <String>[];
        final plannedItems = config.calculatePlannedItems();
        final totalFrames = plannedItems.length;

        if (totalFrames == 0) {
          controller.add(
            const ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: 0,
              totalClips: 0,
              currentClipName: 'No frames selected',
              outputPaths: [],
            ),
          );
          await controller.close();
          return;
        }

        try {
          final effectiveWriter = clipWriter ??
              await ClipWriterFactory.resolveWriter(
                preferredSafUri: outputDirectoryPath,
              );

          final tempDir = await getTemporaryDirectory();

          for (int i = 0; i < totalFrames; i++) {
            if (_isCancelled) {
              _emitCancelled(controller, i, totalFrames, outputPaths);
              return;
            }

            final item = plannedItems[i];
            final tempOutput = p.join(
              tempDir.path,
              'temp_${DateTime.now().millisecondsSinceEpoch}_${item.outputFileName}',
            );
            _trackedTempFiles.add(tempOutput);

            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.processing,
                currentClipIndex: i + 1,
                totalClips: totalFrames,
                currentClipName: item.outputFileName,
                currentClipProgress: 0.1,
                overallProgress: i / totalFrames,
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );

            final args = ScreenshotCompiler.buildCaptureArgs(
              inputPath: config.videoPath,
              timestampSeconds: item.timestampSeconds,
              outputPath: tempOutput,
              format: config.format,
              jpegQuality: config.jpegQuality,
            );

            final session = await FFmpegKit.executeWithArguments(args);
            _activeSessionId = session.getSessionId();
            final returnCode = await session.getReturnCode();

            if (!ReturnCode.isSuccess(returnCode)) {
              final logs = await session.getAllLogsAsString();
              throw VideoProcessingException(
                'Frame extraction failed for ${item.outputFileName}: $logs',
              );
            }

            final tempFile = File(tempOutput);
            if (!tempFile.existsSync() || tempFile.lengthSync() == 0) {
              throw VideoProcessingException(
                'Extracted frame ${item.outputFileName} was missing or empty',
              );
            }

            final finalUri = await effectiveWriter.writeClip(
              sourceTempFile: tempFile,
              fileName: item.outputFileName,
              duplicateHandling: duplicateHandling,
            );

            outputPaths.add(finalUri);
            _safeDelete(tempOutput);

            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.processing,
                currentClipIndex: i + 1,
                totalClips: totalFrames,
                currentClipName: item.outputFileName,
                currentClipProgress: 1.0,
                overallProgress: (i + 1) / totalFrames,
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
          }

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: totalFrames,
              totalClips: totalFrames,
              currentClipProgress: 1.0,
              overallProgress: 1.0,
              currentClipName:
                  'All $totalFrames screenshots saved successfully',
              outputPaths: List.unmodifiable(outputPaths),
            ),
          );
          await controller.close();
        } catch (e, st) {
          if (_isCancelled) {
            _emitCancelled(controller, 0, totalFrames, outputPaths);
          } else {
            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.error,
                currentClipIndex: outputPaths.length + 1,
                totalClips: totalFrames,
                errorMessage: e.toString(),
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
            controller.addError(e, st);
            await controller.close();
          }
        } finally {
          _cleanupAllTempFiles();
        }
      },
      onCancel: () async {
        await cancel();
      },
    );

    return controller.stream;
  }

  @override
  Stream<ProcessingProgress> mergeVideos({
    required MergeConfig config,
    required String outputDirectoryPath,
    ClipWriter? clipWriter,
    DuplicateHandling duplicateHandling = DuplicateHandling.overwrite,
  }) {
    late StreamController<ProcessingProgress> controller;
    _isCancelled = false;

    controller = StreamController<ProcessingProgress>(
      onListen: () async {
        final outputPaths = <String>[];
        final tempStreamedFiles = <String>[];
        String? tempConcatListFile;

        try {
          final freeBytes = await StorageBridge.getFreeDiskSpace();
          const minRequiredBytes = 200 * 1024 * 1024;
          if (freeBytes < minRequiredBytes) {
            throw const StorageAccessException(
              'Insufficient storage space. At least 200MB free space required for video merge.',
              path: 'device_storage',
            );
          }

          if (config.clips.length < 2) {
            throw const VideoProcessingException(
              'At least two video clips are required for merging.',
            );
          }

          final tempDir = await getTemporaryDirectory();

          // 1. Resolve content:// URIs for each clip
          final resolvedClips = <MergeClipItem>[];
          for (int i = 0; i < config.clips.length; i++) {
            final clip = config.clips[i];
            String path = clip.videoPath;
            if (path.startsWith('content://')) {
              final streamedPath = p.join(
                tempDir.path,
                'merge_input_${i}_${DateTime.now().millisecondsSinceEpoch}.mp4',
              );
              _trackedTempFiles.add(streamedPath);
              tempStreamedFiles.add(streamedPath);
              path = await StorageBridge.copyContentUriToTempFile(
                contentUri: path,
                tempDestPath: streamedPath,
              );
            }
            resolvedClips.add(clip.copyWith(videoPath: path));
          }

          final resolvedConfig = config.copyWith(clips: resolvedClips);

          final activeWriter = clipWriter ??
              await ClipWriterFactory.resolveWriter(
                preferredSafUri: outputDirectoryPath.startsWith('content://')
                    ? outputDirectoryPath
                    : null,
              );

          final tempExportPath = p.join(
            tempDir.path,
            'merge_output_${DateTime.now().millisecondsSinceEpoch}.mp4',
          );
          _trackedTempFiles.add(tempExportPath);

          controller.add(
            const ProcessingProgress(
              status: ProcessingStatus.preparing,
              currentClipIndex: 0,
              totalClips: 1,
              currentClipName: 'Configuring video merge...',
            ),
          );

          final method = resolvedConfig.effectiveMethod;
          List<String> cmdArgs;

          if (method == MergeMethod.fast) {
            tempConcatListFile = p.join(
              tempDir.path,
              'concat_list_${DateTime.now().millisecondsSinceEpoch}.txt',
            );
            _trackedTempFiles.add(tempConcatListFile);

            final listContent = MergeFilterCompiler.generateConcatListContent(
              resolvedClips.map((c) => c.videoPath).toList(),
            );
            await File(tempConcatListFile).writeAsString(listContent);

            cmdArgs = MergeFilterCompiler.buildFastConcatArgs(
              listFilePath: tempConcatListFile,
              outputPath: tempExportPath,
            );
          } else {
            cmdArgs = MergeFilterCompiler.buildComplexMergeArgs(
              config: resolvedConfig,
              outputPath: tempExportPath,
            );
          }

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.processing,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipName: resolvedConfig.effectiveBaseName,
              currentClipProgress: 0.0,
              overallProgress: 0.0,
            ),
          );

          final totalDuration = resolvedConfig.calculateTotalDurationSeconds();

          final success = await _executeSession(cmdArgs, totalDuration, (
            progress,
          ) {
            if (!_isCancelled && !controller.isClosed) {
              controller.add(
                ProcessingProgress(
                  status: ProcessingStatus.processing,
                  currentClipIndex: 1,
                  totalClips: 1,
                  currentClipName: resolvedConfig.effectiveBaseName,
                  currentClipProgress: progress,
                  overallProgress: progress,
                ),
              );
            }
          });

          if (_isCancelled) {
            _emitCancelled(controller, 1, 1, outputPaths);
            return;
          }

          if (!success) {
            throw const VideoProcessingException(
              'FFmpeg video merge processing failed.',
            );
          }

          final tempFile = File(tempExportPath);
          if (!await tempFile.exists() || await tempFile.length() == 0) {
            throw const VideoProcessingException(
              'Merged video output file is empty or missing.',
            );
          }

          final outputFileName = '${resolvedConfig.effectiveBaseName}.mp4';
          final savedUri = await activeWriter.writeClip(
            sourceTempFile: tempFile,
            fileName: outputFileName,
            duplicateHandling: duplicateHandling,
          );

          outputPaths.add(savedUri);

          controller.add(
            ProcessingProgress(
              status: ProcessingStatus.completed,
              currentClipIndex: 1,
              totalClips: 1,
              currentClipProgress: 1.0,
              overallProgress: 1.0,
              currentClipName: 'Video merge complete',
              outputPaths: List.unmodifiable(outputPaths),
            ),
          );
          await controller.close();
        } catch (e, st) {
          AppLogger.error(
            'Failed to merge videos: $e',
            error: e,
            stackTrace: st,
          );
          if (!_isCancelled && !controller.isClosed) {
            controller.add(
              ProcessingProgress(
                status: ProcessingStatus.error,
                currentClipIndex: 1,
                totalClips: 1,
                errorMessage: e.toString(),
                outputPaths: List.unmodifiable(outputPaths),
              ),
            );
            controller.addError(e, st);
            await controller.close();
          }
        } finally {
          _cleanupAllTempFiles();
        }
      },
      onCancel: () async {
        await cancel();
      },
    );

    return controller.stream;
  }

  void _emitCancelled(
    StreamController<ProcessingProgress> controller,
    int index,
    int total,
    List<String> paths,
  ) {
    if (!controller.isClosed) {
      controller.add(
        ProcessingProgress(
          status: ProcessingStatus.cancelled,
          currentClipIndex: index,
          totalClips: total,
          outputPaths: List.unmodifiable(paths),
        ),
      );
      controller.close();
    }
  }

  void _safeDelete(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) {
        f.deleteSync();
      }
      _trackedTempFiles.remove(path);
    } catch (_) {}
  }

  void _cleanupAllTempFiles() {
    for (final path in _trackedTempFiles.toList()) {
      _safeDelete(path);
    }
    _trackedTempFiles.clear();
  }

  @override
  Future<String?> prepareShortsSafeClip(String inputPath) async {
    final meta = await getMetadata(inputPath);
    return ShortsSafeTrimHelper.prepareIfNeeded(
      inputPath: inputPath,
      nominalDurationSeconds: meta.duration.inMilliseconds / 1000.0,
      resolveLocalInput: (src) => _resolveLocalMediaPath(
        sourcePath: src,
        tempPrefix: 'shorts_trim_in',
      ),
    );
  }

  @override
  Future<void> cancel() async {
    _isCancelled = true;
    AppLogger.info('Cancelling active FFmpeg session...');
    try {
      if (_activeSessionId != null) {
        await FFmpegKit.cancel(_activeSessionId);
      } else {
        await FFmpegKit.cancel();
      }
    } catch (e) {
      AppLogger.warning('Error while cancelling FFmpeg session: $e');
    } finally {
      _cleanupAllTempFiles();
    }
  }

  @override
  Future<void> dispose() async {
    await cancel();
  }
}
