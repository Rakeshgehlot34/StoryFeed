import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/constants.dart';
import '../../../core/database/app_database.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/logger/app_logger.dart';
import '../../../core/utils/foreground_service_manager.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/source_fingerprint.dart';
import '../../history/data/drift_job_repository.dart';
import '../../history/data/drift_part_repository.dart';
import '../../history/data/drift_project_repository.dart';
import '../../history/data/drift_source_repository.dart';
import '../../history/data/shared_prefs_history_repository.dart';
import '../../history/domain/models/project_record.dart';
import '../../history/presentation/controllers/history_controller.dart';
import '../../output/data/writers/direct_directory_clip_writer.dart';
import '../../output/domain/clip_writer.dart';
import '../../output/domain/folder_layout_resolver.dart';
import '../../output/domain/models/exported_clip.dart';
import '../../output/domain/safe_clip_replacer.dart';
import '../../output/presentation/controllers/output_controller.dart';
import '../../plan_review/domain/models/clip_processing_state.dart';
import '../../plan_review/presentation/controllers/part_items_controller.dart';
import '../../player/data/player_service.dart';
import '../../split_config/domain/models/clip_plan.dart';
import '../../split_config/domain/models/clip_segment.dart';
import '../../split_config/domain/models/split_config.dart';
import '../../split_config/domain/models/trim_range.dart';
import '../../video_picker/domain/models/picked_video.dart';
import '../../video_picker/presentation/controllers/video_picker_controller.dart';
import '../data/ffmpeg_video_processor.dart';
import 'export_config_serializer.dart';
import 'models/part_progress_state.dart';
import 'models/processing_progress.dart';
import 'video_processor.dart';

const String _prefKeyActiveJob = 'shorts_splitter_active_export_job_v1';

/// Persistent data record representation of an export job.
class ExportJobRecord {
  final String id;
  final String inputPath;
  final String videoFileName;
  final String baseName;
  final double totalDurationSeconds;
  final List<ClipSegment> segments;
  final List<int>? selectedIndices;
  final String outputDirectoryPath;
  final List<ExportedClip> completedClips;
  final int currentClipIndex;
  final int totalClips;
  final DateTime createdAt;
  final Map<String, Object?>? splitConfigJson;
  final Map<String, Object?>? clipPlanJson;
  final int? lastFailedPartIndex;
  final String? lastErrorMessage;

  const ExportJobRecord({
    required this.id,
    required this.inputPath,
    required this.videoFileName,
    required this.baseName,
    required this.totalDurationSeconds,
    required this.segments,
    this.selectedIndices,
    required this.outputDirectoryPath,
    required this.completedClips,
    required this.currentClipIndex,
    required this.totalClips,
    required this.createdAt,
    this.splitConfigJson,
    this.clipPlanJson,
    this.lastFailedPartIndex,
    this.lastErrorMessage,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'inputPath': inputPath,
        'videoFileName': videoFileName,
        'baseName': baseName,
        'totalDurationSeconds': totalDurationSeconds,
        'segments': segments.map((s) => s.toJson()).toList(),
        'selectedIndices': selectedIndices,
        'outputDirectoryPath': outputDirectoryPath,
        'completedClips': completedClips.map((c) => c.toJson()).toList(),
        'currentClipIndex': currentClipIndex,
        'totalClips': totalClips,
        'createdAt': createdAt.toIso8601String(),
        'splitConfigJson': splitConfigJson,
        'clipPlanJson': clipPlanJson,
        'lastFailedPartIndex': lastFailedPartIndex,
        'lastErrorMessage': lastErrorMessage,
      };

  factory ExportJobRecord.fromJson(Map<String, dynamic> json) {
    final rawSplitCfg = json['splitConfigJson'];
    final rawClipPlan = json['clipPlanJson'];
    return ExportJobRecord(
      id: json['id'] as String,
      inputPath: json['inputPath'] as String,
      videoFileName: json['videoFileName'] as String,
      baseName: json['baseName'] as String,
      totalDurationSeconds: (json['totalDurationSeconds'] as num).toDouble(),
      segments: (json['segments'] as List<dynamic>)
          .map((e) => ClipSegment.fromJson(e as Map<String, dynamic>))
          .toList(),
      selectedIndices: (json['selectedIndices'] as List<dynamic>?)
          ?.map((e) => (e as num).toInt())
          .toList(),
      outputDirectoryPath: json['outputDirectoryPath'] as String,
      completedClips: (json['completedClips'] as List<dynamic>)
          .map((e) => ExportedClip.fromJson(e as Map<String, dynamic>))
          .toList(),
      currentClipIndex: json['currentClipIndex'] as int,
      totalClips: json['totalClips'] as int,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      splitConfigJson:
          rawSplitCfg is Map ? Map<String, Object?>.from(rawSplitCfg) : null,
      clipPlanJson:
          rawClipPlan is Map ? Map<String, Object?>.from(rawClipPlan) : null,
      lastFailedPartIndex: (json['lastFailedPartIndex'] as num?)?.toInt(),
      lastErrorMessage: json['lastErrorMessage'] as String?,
    );
  }

  ExportJobRecord copyWith({
    List<ExportedClip>? completedClips,
    int? currentClipIndex,
    List<int>? selectedIndices,
    int? lastFailedPartIndex,
    String? lastErrorMessage,
    bool clearFailure = false,
  }) =>
      ExportJobRecord(
        id: id,
        inputPath: inputPath,
        videoFileName: videoFileName,
        baseName: baseName,
        totalDurationSeconds: totalDurationSeconds,
        segments: segments,
        selectedIndices: selectedIndices ?? this.selectedIndices,
        outputDirectoryPath: outputDirectoryPath,
        completedClips: completedClips ?? this.completedClips,
        currentClipIndex: currentClipIndex ?? this.currentClipIndex,
        totalClips: totalClips,
        createdAt: createdAt,
        splitConfigJson: splitConfigJson,
        clipPlanJson: clipPlanJson,
        lastFailedPartIndex: clearFailure
            ? null
            : (lastFailedPartIndex ?? this.lastFailedPartIndex),
        lastErrorMessage:
            clearFailure ? null : (lastErrorMessage ?? this.lastErrorMessage),
      );
}

/// Immutable state snapshot of the active export job controller.
class ExportJobState {
  final ProcessingProgress progress;
  final ExportJobRecord? activeRecord;
  final ExportJobRecord? interruptedJob;

  const ExportJobState({
    this.progress = const ProcessingProgress(),
    this.activeRecord,
    this.interruptedJob,
  });

  bool get isExporting => progress.isProcessing;
  bool get hasInterruptedJob => interruptedJob != null;
  bool get isCompleted => progress.status == ProcessingStatus.completed;
  bool get hasError => progress.status == ProcessingStatus.error;

  ExportJobState copyWith({
    ProcessingProgress? progress,
    ExportJobRecord? Function()? activeRecord,
    ExportJobRecord? Function()? interruptedJob,
  }) {
    return ExportJobState(
      progress: progress ?? this.progress,
      activeRecord: activeRecord != null ? activeRecord() : this.activeRecord,
      interruptedJob:
          interruptedJob != null ? interruptedJob() : this.interruptedJob,
    );
  }
}

final videoProcessorProvider = Provider<VideoProcessor>((ref) {
  final processor = FFmpegVideoProcessor();
  ref.onDispose(() => processor.dispose());
  return processor;
});

/// Global provider for the ExportJobController. Kept alive across screens and app restarts.
final exportJobControllerProvider =
    NotifierProvider<ExportJobController, ExportJobState>(
  ExportJobController.new,
);

/// Per-row Riverpod selector observing only the specific part's granular progress.
/// Avoids rebuilding the entire list when a single part's progress ticks.
final partProgressProvider =
    Provider.family<PartProgressState?, int>((ref, partIndex) {
  return ref.watch(
    exportJobControllerProvider.select(
      (state) => state.progress.partProgressMap[partIndex],
    ),
  );
});

/// Domain/application layer export engine owning execution, job persistence, and recovery.
class ExportJobController extends Notifier<ExportJobState> {
  // ---------------------------------------------------------------------
  // LOGGING – job start / cancel / finish
  // ---------------------------------------------------------------------
  // Note: actual startExport method is defined later; we inject a log
  // at the beginning of that method (see later edit).
  StreamSubscription<ProcessingProgress>? _processorSubscription;

  @override
  ExportJobState build() {
    ForegroundServiceManager.initialize(onCancel: cancelActiveJob);
    _checkInterruptedJobOnLaunch();
    return const ExportJobState();
  }

  Future<void> _checkInterruptedJobOnLaunch() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefKeyActiveJob);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        final record = ExportJobRecord.fromJson(decoded);
        final completedIndices =
            record.completedClips.map((c) => c.partIndex).toSet();
        final targetCount =
            record.selectedIndices?.length ?? record.segments.length;

        // Verify files still exist on disk via Drift PartRepository
        final partRepo = ref.read(partRepositoryProvider);
        await partRepo.verifyFilesExistence(record.id);

        if (completedIndices.length < targetCount) {
          AppLogger.info(
            'Detected interrupted export job: ${record.id} with ${completedIndices.length}/$targetCount completed',
          );
          state = state.copyWith(interruptedJob: () => record);
        } else {
          await prefs.remove(_prefKeyActiveJob);
        }
      }
    } catch (e) {
      AppLogger.warning('Failed to load interrupted job record: $e');
    }
  }

  /// Initiates a brand-new export job (Stage 1 split or single-step convert).
  Future<bool> startNewJob({
    required PickedVideo video,
    required SplitConfig config,
    required String outputDirectoryPath,
    ClipPlan? plan,
    Set<int>? selectedPartIndices,
  }) async {
    if (state.isExporting) {
      AppLogger.warning(
        'Rejecting startNewJob: an export job is already running',
      );
      return false;
    }

    // Release any active video playback so decoding does not compete with encoding
    await PlayerService.instance.stopAndRelease();

    final List<ClipSegment> allSegments;
    if (plan != null) {
      allSegments = plan.segments;
    } else {
      final totalSec = video.duration.inMilliseconds / 1000.0;
      final baseName = config.customBaseName?.isNotEmpty == true
          ? config.customBaseName!
          : video.baseName;
      final trimStart = config.trimRange?.startSeconds ?? 0.0;
      final trimEnd = config.trimRange?.endSeconds ?? totalSec;
      final trimDuration = (trimEnd - trimStart).clamp(0.0, totalSec);

      allSegments = ClipSegment.calculateSegments(
        totalDurationSeconds: trimDuration,
        startOffsetSeconds: trimStart,
        targetClipDurationSeconds: config.targetDurationSeconds,
        mergeShortTrailingClip: config.mergeShortTrailingClip,
        baseName: baseName,
      );
    }

    if (allSegments.isEmpty) {
      state = state.copyWith(
        progress: const ProcessingProgress(
          status: ProcessingStatus.error,
          errorMessage: 'Cannot export: No segments generated.',
        ),
      );
      return false;
    }

    final segmentsToProcess =
        (selectedPartIndices != null && selectedPartIndices.isNotEmpty)
            ? allSegments
                .where((s) => selectedPartIndices.contains(s.index))
                .toList()
            : allSegments;

    if (segmentsToProcess.isEmpty) {
      state = state.copyWith(
        progress: const ProcessingProgress(
          status: ProcessingStatus.error,
          errorMessage: 'Cannot export: No segments selected.',
        ),
      );
      return false;
    }

    final activeBaseName = plan?.baseName ??
        (config.customBaseName?.isNotEmpty == true
            ? config.customBaseName!
            : video.baseName);

    // 1. Resolve output writer and collision-safe folder layout (R3)
    final outputRepo = ref.read(outputRepositoryProvider);
    final baseWriter = await outputRepo.resolveClipWriter();

    final resolvedTarget = await FolderLayoutResolver.resolveTarget(
      totalPartsCount: allSegments.length,
      baseName: activeBaseName,
      strategyType: baseWriter.strategyType,
      rootSaveLocation: outputDirectoryPath,
    );
    final effectiveOutputDir = resolvedTarget.destinationLocation;

    // Resolve active writer targeted to the dedicated subfolder: Movies/StoryFeed/[foldername]
    final activeClipWriter = await outputRepo.resolveClipWriter(
      subfolderName: resolvedTarget.folderName,
      customRelativePath: resolvedTarget.relativePath,
    );

    final record = ExportJobRecord(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      inputPath: video.path,
      videoFileName: video.fileName,
      baseName: activeBaseName,
      totalDurationSeconds: video.duration.inMilliseconds / 1000.0,
      segments: allSegments,
      selectedIndices: selectedPartIndices?.toList(),
      outputDirectoryPath: effectiveOutputDir,
      completedClips: [],
      currentClipIndex: 1,
      totalClips: allSegments.length,
      createdAt: DateTime.now(),
      splitConfigJson: ExportConfigSerializer.splitConfigToJson(config),
      clipPlanJson:
          plan != null ? ExportConfigSerializer.clipPlanToJson(plan) : null,
    );

    // 2. Persist Source, Project, and Parts into Drift SQLite database (R2)
    try {
      final fingerprint = await SourceFingerprint.computeFromPath(
        path: video.path,
        fileSizeBytes: video.sizeInBytes,
        durationMs: video.duration.inMilliseconds,
      );
      final sourceRepo = ref.read(sourceRepositoryProvider);
      final source = await sourceRepo.getByFingerprint(fingerprint);
      final sourceId =
          source?.id ?? 'src_${DateTime.now().millisecondsSinceEpoch}';

      if (source == null) {
        await sourceRepo.saveSource(
          SourcesCompanion.insert(
            id: sourceId,
            displayName: video.fileName,
            uriOrPath: video.path,
            fileSizeBytes: BigInt.from(video.sizeInBytes),
            durationSeconds: video.duration.inMilliseconds / 1000.0,
            width: video.width,
            height: video.height,
            fps: video.fps,
            fingerprint: fingerprint,
            createdAt: BigInt.from(DateTime.now().millisecondsSinceEpoch),
          ),
        );
      }

      final settingsJson = jsonEncode({
        'targetDurationSeconds': config.targetDurationSeconds,
        'mode': config.mode.name,
        'cropToFill': config.cropToFill,
        'mergeShortTrailingClip': config.mergeShortTrailingClip,
        'customBaseName': config.customBaseName,
      });

      final projectRepo = ref.read(projectRepositoryProvider);
      await projectRepo.saveProject(
        ProjectsCompanion.insert(
          id: record.id,
          sourceId: sourceId,
          workflowType: 'single_step',
          trimStartSeconds: Value(allSegments.first.startSeconds),
          trimEndSeconds: allSegments.last.endSeconds,
          settingsJson: settingsJson,
          outputLayout:
              resolvedTarget.layout == OutputFolderLayout.multiSubfolder
                  ? 'multi_subfolder'
                  : 'single_root',
          folderUriOrPath: resolvedTarget.destinationLocation,
          totalPartsCount: allSegments.length,
          createdAt: BigInt.from(record.createdAt.millisecondsSinceEpoch),
          updatedAt: BigInt.from(record.createdAt.millisecondsSinceEpoch),
        ),
      );

      final partRepo = ref.read(partRepositoryProvider);
      final partsToInsert = allSegments.map((s) {
        return PartsCompanion.insert(
          id: '${record.id}_part_${s.index}',
          projectId: record.id,
          partIndex: s.index,
          plannedStartSeconds: s.startSeconds,
          plannedEndSeconds: s.endSeconds,
          plannedDurationSeconds: s.durationSeconds,
          stage: 'planned',
          status: 'idle',
          updatedAt: BigInt.from(record.createdAt.millisecondsSinceEpoch),
        );
      }).toList();
      await partRepo.batchSaveParts(partsToInsert);

      final jobRepo = ref.read(jobRepositoryProvider);
      await jobRepo.createJob(
        JobsCompanion.insert(
          id: record.id,
          projectId: record.id,
          jobType: 'single_step',
          state: 'running',
          targetIndicesJson:
              jsonEncode(segmentsToProcess.map((s) => s.index).toList()),
          createdAt: BigInt.from(record.createdAt.millisecondsSinceEpoch),
          startedAt: Value(BigInt.from(DateTime.now().millisecondsSinceEpoch)),
        ),
      );
    } catch (e) {
      AppLogger.warning('Database persistence error during startNewJob: $e');
    }

    await _persistJobRecord(record);

    // Mark all selected parts as processing in the UI
    for (final seg in segmentsToProcess) {
      ref.read(partItemsControllerProvider.notifier).markProcessing(seg.index);
    }

    state = state.copyWith(
      activeRecord: () => record,
      interruptedJob: () => null,
      progress: ProcessingProgress(
        status: ProcessingStatus.preparing,
        currentClipIndex: 1,
        totalClips: segmentsToProcess.length,
        currentClipName: segmentsToProcess.first.formattedName,
        stageLabel: 'Encoding',
      ),
    );
    ref
        .read(projectOutputDirectoryProvider.notifier)
        .setDirectory(effectiveOutputDir);

    unawaited(
      _runExportPipeline(
        record: record,
        segmentsToProcess: segmentsToProcess,
        config: config,
        plan: plan,
        clipWriter: activeClipWriter,
      ),
    );

    return true;
  }

  /// Converts a targeted selection of parts to Shorts format (Stage 2 conversion)
  /// Safely replacing the split files in-place or keeping both.
  Future<bool> startStage2Conversion({
    required String projectId,
    required List<int> selectedPartIndices,
    required SplitConfig config,
    ReplaceStrategy replaceStrategy = ReplaceStrategy.replace,
    ClipPlan? plan,
  }) async {
    if (state.isExporting) {
      AppLogger.warning('Rejecting Stage 2: an export job is already running');
      return false;
    }

    await PlayerService.instance.stopAndRelease();

    final projectRepo = ref.read(projectRepositoryProvider);
    var projectDetails = await projectRepo.getProject(projectId);
    if (projectDetails == null && state.activeRecord != null) {
      projectDetails = await projectRepo.getProject(state.activeRecord!.id);
    }

    final video = ref.read(videoPickerControllerProvider).valueOrNull;
    final sourcePath = projectDetails?.source.uriOrPath ??
        state.activeRecord?.inputPath ??
        video?.path;
    final sourceName = projectDetails?.source.displayName ??
        state.activeRecord?.baseName ??
        video?.baseName ??
        'short';

    if (sourcePath == null || sourcePath.isEmpty) {
      AppLogger.error('Source video not found for Stage 2 conversion');
      return false;
    }

    final partRepo = ref.read(partRepositoryProvider);
    var allParts = await partRepo.getPartsForProject(projectId);
    if (allParts.isEmpty && state.activeRecord != null) {
      allParts = await partRepo.getPartsForProject(state.activeRecord!.id);
    }

    final targetParts = allParts
        .where((p) => selectedPartIndices.contains(p.partIndex))
        .toList();

    if (targetParts.isEmpty) {
      AppLogger.warning('No valid parts selected for Stage 2 conversion');
      return false;
    }

    final outputRepo = ref.read(outputRepositoryProvider);
    final clipWriter = await outputRepo.resolveClipWriter(
      subfolderName: sourceName,
      customRelativePath: 'Movies/StoryFeed/$sourceName',
    );
    final processor = ref.read(videoProcessorProvider);

    final totalTarget = targetParts.length;
    await ForegroundServiceManager.startOrUpdate(
      title: 'Converting Shorts (Stage 2)',
      message: 'Converting 1 of $totalTarget...',
      progress: 0,
    );

    for (int i = 0; i < totalTarget; i++) {
      final part = targetParts[i];
      ref
          .read(partItemsControllerProvider.notifier)
          .markProcessing(part.partIndex);
      await partRepo.updatePartStageStatus(
        projectId: projectId,
        partIndex: part.partIndex,
        stage: part.stage,
        status: 'running',
      );

      final partName =
          '${sourceName}_part_${part.partIndex.toString().padLeft(3, '0')}.mp4';

      state = state.copyWith(
        progress: ProcessingProgress(
          status: ProcessingStatus.processing,
          currentClipIndex: i + 1,
          totalClips: totalTarget,
          currentClipName: partName,
          stageLabel: 'Converting',
          overallProgress: i / totalTarget,
        ),
      );

      Directory? intermediateClipDir;
      try {
        final tempDir = await getTemporaryDirectory();
        intermediateClipDir = Directory(
          p.join(
            tempDir.path,
            'stage2_temp_${part.partIndex}_${DateTime.now().millisecondsSinceEpoch}',
          ),
        );
        await intermediateClipDir.create(recursive: true);
        final tempWriter = DirectDirectoryClipWriter(intermediateClipDir);

        final partDuration =
            (part.actualDurationSeconds ?? part.plannedDurationSeconds)
                .clamp(1.0, AppConstants.maxClipDurationSeconds.toDouble());
        final partStart = part.actualStartSeconds ?? part.plannedStartSeconds;

        // Convert individual segment with 9:16 vertical canvas and part label overlay
        final segment = ClipSegment(
          index: part.partIndex,
          startSeconds: partStart,
          durationSeconds: partDuration,
          formattedName: partName,
        );

        final resolvedOverlay = config.overlaySpec.resolveStructured(
          partIndex: part.partIndex,
          totalParts: totalTarget,
          baseName: sourceName,
        );

        // Always construct effectivePlan from config to honor chosen 9:16 canvas, background, and overlay
        final effectivePlan = ClipPlan(
          items: [
            ClipPlanItem(
              index: part.partIndex,
              startSeconds: partStart,
              endSeconds: partStart + partDuration,
              formattedName: partName,
              resolvedMessage: resolvedOverlay.primaryText,
              resolvedSecondaryMessage: resolvedOverlay.secondaryText,
            ),
          ],
          canvasSpec: config.canvasSpec,
          backgroundSpec: config.backgroundSpec,
          overlaySpec: config.overlaySpec,
          cropToFill: config.cropToFill,
          baseName: sourceName,
          sourceDurationSeconds: partDuration,
          trimRange: TrimRange(
            startSeconds: partStart,
            endSeconds: partStart + partDuration,
          ),
          verticalPosition: config.verticalPosition,
          verticalOffsetFraction: config.verticalOffsetFraction,
        );

        final transcodeStream = processor.splitVideo(
          inputPath: sourcePath,
          segments: [segment],
          outputDirectoryPath: intermediateClipDir.path,
          mode: SplitMode.precise,
          aspectRatio: config.aspectRatio,
          baseName: sourceName,
          clipWriter: tempWriter,
          plan: effectivePlan,
        );

        String? generatedOutputPath;
        await for (final p in transcodeStream) {
          if (p.outputPaths.isNotEmpty) {
            generatedOutputPath = p.outputPaths.last;
          }
          final clipProg = p.currentClipProgress;
          final overallProg = (i + clipProg) / totalTarget;
          state = state.copyWith(
            progress: state.progress.copyWith(
              currentClipProgress: clipProg,
              overallProgress: overallProg,
            ),
          );
          final pct = (overallProg * 100).toInt();
          final clipPct = (clipProg * 100).toInt();
          await ForegroundServiceManager.startOrUpdate(
            title: 'Converting Shorts (${i + 1}/$totalTarget) • $clipPct%',
            message: 'Converting $partName ($pct% overall)',
            progress: pct,
          );
        }

        if (generatedOutputPath == null ||
            !File(generatedOutputPath).existsSync() ||
            await File(generatedOutputPath).length() == 0) {
          throw VideoProcessingException(
            'Stage 2 transcode generated no valid output for part ${part.partIndex}',
          );
        }

        // Safely replace the existing clip (R1 SafeClipReplacer)
        final safeResult = await SafeClipReplacer.replace(
          newTempClipFile: File(generatedOutputPath),
          existingPathOrUri: part.outputUriOrPath ?? '',
          targetFileName: partName,
          clipWriter: clipWriter,
          replaceStrategy: replaceStrategy,
        );

        if (safeResult.isSuccess) {
          await partRepo.updatePartStageStatus(
            projectId: projectId,
            partIndex: part.partIndex,
            stage: 'converted',
            status: 'idle',
            outputUriOrPath: safeResult.finalPathOrUri,
            fileSizeBytes: safeResult.fileSizeBytes,
          );
          ref
              .read(partItemsControllerProvider.notifier)
              .markProcessed(part.partIndex, safeResult.finalPathOrUri);
        } else {
          await partRepo.updatePartStageStatus(
            projectId: projectId,
            partIndex: part.partIndex,
            stage: part.stage,
            status: 'failed',
            errorMessage: safeResult.errorMessage,
          );
          ref.read(partItemsControllerProvider.notifier).markFailed(
                part.partIndex,
                safeResult.errorMessage ?? 'Conversion failed',
              );
        }
      } catch (e) {
        AppLogger.error(
          'Stage 2 conversion failed for part ${part.partIndex}',
          error: e,
        );
        await partRepo.updatePartStageStatus(
          projectId: projectId,
          partIndex: part.partIndex,
          stage: part.stage,
          status: 'failed',
          errorMessage: e.toString(),
        );
        ref
            .read(partItemsControllerProvider.notifier)
            .markFailed(part.partIndex, e.toString());
      } finally {
        if (intermediateClipDir != null && await intermediateClipDir.exists()) {
          try {
            await intermediateClipDir.delete(recursive: true);
          } catch (_) {}
        }
      }
    }

    await projectRepo.updateProjectTimestamp(projectId);
    ref.invalidate(historyControllerProvider);
    ref.invalidate(exportedClipsProvider);
    await ForegroundServiceManager.showCompleted(
      title: 'Stage 2 Complete',
      message: 'Converted $totalTarget Shorts successfully!',
    );
    await ForegroundServiceManager.stop();

    state = state.copyWith(
      progress: const ProcessingProgress(status: ProcessingStatus.completed),
    );

    return true;
  }

  /// Resumes an interrupted or failed export job starting from its remaining unfinished clips
  /// while restoring persisted [SplitConfig] and [ClipPlan] settings.
  Future<bool> resumeInterruptedJob() async {
    final record = state.interruptedJob ?? state.activeRecord;
    if (record == null || state.isExporting) return false;
    return _resumeRecord(record);
  }

  /// Retries export cleanly from the failed part onward without re-encoding already saved clips.
  Future<bool> retryFromFailedPart() async {
    final record = state.activeRecord ?? state.interruptedJob;
    if (record == null || state.isExporting) return false;
    return _resumeRecord(record);
  }

  /// Skips [partIndex] after a failure and resumes the rest of the unfinished queue.
  Future<bool> skipFailedPartAndContinue(int partIndex) async {
    final record = state.activeRecord ?? state.interruptedJob;
    if (record == null || state.isExporting) return false;

    final currentTargets = record.selectedIndices != null
        ? record.selectedIndices!.toSet()
        : record.segments.map((s) => s.index).toSet();
    currentTargets.remove(partIndex);

    final updatedRecord = record.copyWith(
      selectedIndices: currentTargets.toList()..sort(),
      clearFailure: true,
    );
    ref
        .read(partItemsControllerProvider.notifier)
        .updateStatus(partIndex, ClipProcessingStatus.notProcessed);

    await _persistJobRecord(updatedRecord);
    return _resumeRecord(updatedRecord);
  }

  Future<bool> _resumeRecord(ExportJobRecord record) async {
    await PlayerService.instance.stopAndRelease();

    final partRepo = ref.read(partRepositoryProvider);
    await partRepo.verifyFilesExistence(record.id);

    final completedPartIndices =
        record.completedClips.map((c) => c.partIndex).toSet();
    final targetIndices = record.selectedIndices != null
        ? record.selectedIndices!.toSet()
        : record.segments.map((s) => s.index).toSet();

    final remainingSegments = record.segments
        .where(
          (s) =>
              targetIndices.contains(s.index) &&
              !completedPartIndices.contains(s.index),
        )
        .toList();

    if (remainingSegments.isEmpty) {
      await _onJobSucceeded(record, record.completedClips);
      state = state.copyWith(
        progress: ProcessingProgress(
          status: ProcessingStatus.completed,
          currentClipIndex: record.completedClips.length,
          totalClips: record.completedClips.length,
          currentClipProgress: 1.0,
          overallProgress: 1.0,
          outputPaths: record.completedClips.map((c) => c.path).toList(),
        ),
      );
      return true;
    }

    AppLogger.info(
      'Resuming export job ${record.id} for ${remainingSegments.length} unfinished clips',
    );

    final partNotifier = ref.read(partItemsControllerProvider.notifier);
    for (final clip in record.completedClips) {
      partNotifier.markProcessed(clip.partIndex, clip.path);
    }
    for (final seg in remainingSegments) {
      partNotifier.markProcessing(seg.index);
    }

    final cleanRecord = record.copyWith(clearFailure: true);
    state = state.copyWith(
      activeRecord: () => cleanRecord,
      interruptedJob: () => null,
      progress: ProcessingProgress(
        status: ProcessingStatus.preparing,
        currentClipIndex: 1,
        totalClips: remainingSegments.length,
        currentClipName: remainingSegments.first.formattedName,
        outputPaths: cleanRecord.completedClips.map((c) => c.path).toList(),
      ),
    );

    final restoredConfig = cleanRecord.splitConfigJson != null
        ? ExportConfigSerializer.splitConfigFromJson(
            cleanRecord.splitConfigJson!,
          )
        : const SplitConfig();
    final restoredPlan =
        ExportConfigSerializer.clipPlanFromJson(cleanRecord.clipPlanJson);

    return _runExportPipeline(
      record: cleanRecord,
      segmentsToProcess: remainingSegments,
      config: restoredConfig,
      plan: restoredPlan,
    );
  }

  /// Discards any detected interrupted job and purges its stored record.
  Future<void> discardInterruptedJob() async {
    state = state.copyWith(interruptedJob: () => null);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefKeyActiveJob);
    } catch (_) {}
  }

  Future<bool> _runExportPipeline({
    required ExportJobRecord record,
    required List<ClipSegment> segmentsToProcess,
    required SplitConfig config,
    required ClipPlan? plan,
    ClipWriter? clipWriter,
  }) async {
    final processor = ref.read(videoProcessorProvider);
    final outputRepo = ref.read(outputRepositoryProvider);

    final activeClipWriter = clipWriter ??
        await outputRepo.resolveClipWriter(
          subfolderName: record.baseName,
          customRelativePath: record.outputDirectoryPath.startsWith('Movies/')
              ? record.outputDirectoryPath
              : 'Movies/StoryFeed/${record.baseName}',
        );
    final duplicateHandling = await outputRepo.getDuplicateHandling();

    await ForegroundServiceManager.startOrUpdate(
      title: 'Exporting YouTube Shorts',
      message: 'Processing clip 1 of ${segmentsToProcess.length}...',
      progress: 0,
    );

    final completer = Completer<bool>();
    await _processorSubscription?.cancel();

    final stream = processor.splitVideo(
      inputPath: record.inputPath,
      segments: segmentsToProcess,
      outputDirectoryPath: record.outputDirectoryPath,
      mode: config.mode,
      aspectRatio: config.aspectRatio,
      baseName: record.baseName,
      clipWriter: activeClipWriter,
      duplicateHandling: duplicateHandling,
      plan: plan,
    );

    final completedClips = List<ExportedClip>.from(record.completedClips);
    var newlyRecordedInRun = 0;
    var latestRecord = record;
    var failureHandled = false;
    final totalToProcess = segmentsToProcess.length;

    final jobStartTime = DateTime.now();
    var eventChain = Future<void>.value();

    _processorSubscription = stream.listen(
      (progress) {
        eventChain = eventChain.then((_) async {
          if (completer.isCompleted) return;
          final now = DateTime.now();
          final elapsed = now.difference(jobStartTime);

          final currentStage =
              progress.stageLabel.isNotEmpty && progress.stageLabel != 'Idle'
                  ? progress.stageLabel
                  : 'Encoding';

          // Build per-part granular progress states (R4)
          final partMap =
              Map<int, PartProgressState>.from(progress.partProgressMap);
          if (partMap.isEmpty) {
            for (int idx = 0; idx < segmentsToProcess.length; idx++) {
              final seg = segmentsToProcess[idx];
              if (idx < progress.currentClipIndex - 1) {
                partMap[seg.index] = PartProgressState(
                  partIndex: seg.index,
                  progress: 1.0,
                  stageLabel: 'Completed',
                );
              } else if (idx == progress.currentClipIndex - 1) {
                partMap[seg.index] = PartProgressState(
                  partIndex: seg.index,
                  progress: progress.currentClipProgress,
                  stageLabel: currentStage,
                );
              } else {
                partMap[seg.index] = PartProgressState(
                  partIndex: seg.index,
                  progress: 0.0,
                  stageLabel: 'Queued',
                );
              }
            }
          }

          // Calculate accurate remaining time (ETA)
          Duration? eta;
          final elapsedMs = elapsed.inMilliseconds;
          if (elapsedMs > 1500 && progress.overallProgress < 1.0) {
            if (progress.overallProgress > 0.005) {
              final totalEstMs = elapsedMs / progress.overallProgress;
              final remainingMs = (totalEstMs - elapsedMs).round();
              if (remainingMs > 0 && remainingMs < 86400000) {
                eta = Duration(milliseconds: remainingMs);
              }
            } else if (progress.currentClipIndex == 1 &&
                progress.currentClipProgress > 0.03) {
              final estClipMs = elapsedMs / progress.currentClipProgress;
              final totalEstMs = estClipMs * totalToProcess;
              final remainingMs = (totalEstMs - elapsedMs).round();
              if (remainingMs > 0 && remainingMs < 86400000) {
                eta = Duration(milliseconds: remainingMs);
              }
            }
          }

          final adjustedProgress = progress.copyWith(
            currentClipIndex: progress.currentClipIndex,
            totalClips: totalToProcess,
            currentClipProgress: progress.currentClipProgress,
            overallProgress: progress.overallProgress,
            stageLabel: currentStage,
            elapsed: elapsed,
            eta: eta,
            outputPaths: [
              ...completedClips.map((c) => c.path),
              ...progress.outputPaths.skip(newlyRecordedInRun),
            ],
            partProgressMap: partMap,
          );

          state = state.copyWith(progress: adjustedProgress);

          final pct = (adjustedProgress.overallProgress * 100).toInt();
          final clipPct = (adjustedProgress.currentClipProgress * 100).toInt();
          final etaStr =
              eta != null ? ' • ~${Formatters.formatDuration(eta)} left' : '';
          final stageStr = adjustedProgress.stageLabel.isNotEmpty
              ? '${adjustedProgress.stageLabel} • '
              : '';
          await ForegroundServiceManager.startOrUpdate(
            title:
                'Exporting Shorts (${adjustedProgress.currentClipIndex}/$totalToProcess) • $clipPct%',
            message: '$stageStr${adjustedProgress.currentClipName}$etaStr',
            progress: pct,
          );

          // Record each newly completed clip sequentially to avoid async duplicates.
          while (progress.outputPaths.length > newlyRecordedInRun) {
            final newPath = progress.outputPaths[newlyRecordedInRun];
            final finishedSegmentIndex = newlyRecordedInRun;
            newlyRecordedInRun++;
            if (finishedSegmentIndex >= 0 &&
                finishedSegmentIndex < segmentsToProcess.length) {
              final finishedSegment = segmentsToProcess[finishedSegmentIndex];
              final partNum = finishedSegment.index;
              final clipDisplayName = finishedSegment.formattedName.isNotEmpty
                  ? finishedSegment.formattedName
                  : p.basename(newPath);
              final exportedClip = ExportedClip(
                path: newPath,
                fileName: clipDisplayName,
                partIndex: partNum,
                totalParts: record.totalClips,
                duration: Duration(
                  milliseconds:
                      (finishedSegment.durationSeconds * 1000).toInt(),
                ),
                sizeInBytes: 0,
                createdAt: DateTime.now(),
              );
              completedClips.add(exportedClip);

              ref
                  .read(partItemsControllerProvider.notifier)
                  .markProcessed(partNum, newPath);

              // Update SQLite Part stage and actual cut durations (R1 & R2)
              try {
                final partRepo = ref.read(partRepositoryProvider);
                await partRepo.updatePartStageStatus(
                  projectId: record.id,
                  partIndex: partNum,
                  stage: 'converted',
                  status: 'idle',
                  outputUriOrPath: newPath,
                  actualStartSeconds: finishedSegment.startSeconds,
                  actualEndSeconds: finishedSegment.endSeconds,
                  actualDurationSeconds: finishedSegment.durationSeconds,
                  hasCapViolation: finishedSegment.durationSeconds >
                      AppConstants.maxClipDurationSeconds,
                );

                final jobRepo = ref.read(jobRepositoryProvider);
                await jobRepo.updateJobProgress(
                  record.id,
                  (completedClips.length / totalToProcess).clamp(0.0, 1.0),
                );
                await jobRepo.logEvent(
                  jobId: record.id,
                  partIndex: partNum,
                  stageLabel: 'Converted',
                  progress:
                      (completedClips.length / totalToProcess).clamp(0.0, 1.0),
                  message: 'Saved $newPath',
                );
              } catch (e) {
                AppLogger.warning(
                  'Database update error on clip completion: $e',
                );
              }

              latestRecord = latestRecord.copyWith(
                completedClips: List.unmodifiable(completedClips),
                currentClipIndex: completedClips.length + 1,
                clearFailure: true,
              );
              state = state.copyWith(activeRecord: () => latestRecord);
              await _persistJobRecord(latestRecord);
            }
          }

          if (adjustedProgress.status == ProcessingStatus.completed) {
            await _onJobSucceeded(latestRecord, completedClips);
            if (!completer.isCompleted) completer.complete(true);
          } else if (adjustedProgress.status == ProcessingStatus.error) {
            if (!failureHandled) {
              failureHandled = true;
              await _onJobFailed(
                adjustedProgress.errorMessage,
                latestRecord,
                segmentsToProcess,
                progress.currentClipIndex,
              );
            }
            if (!completer.isCompleted) completer.complete(false);
          }
        }).catchError((Object e, StackTrace st) {
          AppLogger.warning('Unhandled error in export progress listener: $e');
        });
      },
      onError: (Object err) {
        eventChain = eventChain.then((_) async {
          if (!failureHandled) {
            failureHandled = true;
            final fallbackSlot = newlyRecordedInRun + 1;
            await _onJobFailed(
              err.toString(),
              latestRecord,
              segmentsToProcess,
              fallbackSlot,
            );
          }
          if (!completer.isCompleted) completer.complete(false);
        });
      },
      cancelOnError: true,
    );

    return completer.future;
  }

  Future<void> _onJobSucceeded(
    ExportJobRecord record,
    List<ExportedClip> completedClips,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefKeyActiveJob);

      // Save complete record in project history (Legacy SharedPreferences + Drift DB)
      final historyRecord = ProjectRecord(
        id: record.id,
        videoName: record.videoFileName,
        baseName: record.baseName,
        createdAt: DateTime.now(),
        totalDurationSeconds: record.totalDurationSeconds,
        totalShortsCount: record.totalClips,
        processedShortsCount: completedClips.length,
        canvasFormat: 'Shorts 9:16',
        outputFilePaths: completedClips.map((c) => c.path).toList(),
      );
      final historyRepo = ref.read(historyRepositoryProvider);
      await historyRepo.saveProject(historyRecord);

      final jobRepo = ref.read(jobRepositoryProvider);
      await jobRepo.markJobCompleted(record.id);

      final projectRepo = ref.read(projectRepositoryProvider);
      await projectRepo.updateProjectTimestamp(record.id);

      ref.invalidate(historyControllerProvider);
      if (completedClips.isNotEmpty) {
        ref.read(exportedClipsProvider.notifier).setClips(completedClips);
      }
      ref
          .read(projectOutputDirectoryProvider.notifier)
          .setDirectory(record.outputDirectoryPath);

      final successCount =
          completedClips.isNotEmpty ? completedClips.length : record.totalClips;

      await ForegroundServiceManager.showCompleted(
        title: 'Export Complete',
        message:
            '$successCount YouTube Shorts saved successfully! Tap to view.',
      );
    } catch (e) {
      AppLogger.warning('Error completing export job: $e');
    } finally {
      await ForegroundServiceManager.stop();
      state = state.copyWith(
        activeRecord: () => null,
        interruptedJob: () => null,
      );
    }
  }

  Future<void> _onJobFailed(
    String? error,
    ExportJobRecord latestRecord,
    List<ClipSegment> segmentsToProcess,
    int failedIndex,
  ) async {
    AppLogger.error('Export job failed: $error');
    final activeId = latestRecord.id;
    int? resolvedFailedPartIndex;

    if (segmentsToProcess.isNotEmpty) {
      final safePos = (failedIndex - 1).clamp(0, segmentsToProcess.length - 1);
      final failedSegment = segmentsToProcess[safePos];
      resolvedFailedPartIndex = failedSegment.index;
      ref
          .read(partItemsControllerProvider.notifier)
          .markFailed(failedSegment.index, error ?? 'Processing error');

      try {
        final partRepo = ref.read(partRepositoryProvider);
        await partRepo.updatePartStageStatus(
          projectId: activeId,
          partIndex: failedSegment.index,
          stage: 'planned',
          status: 'failed',
          errorMessage: error,
        );
        final jobRepo = ref.read(jobRepositoryProvider);
        await jobRepo.markJobFailed(activeId, error ?? 'Processing error');
      } catch (_) {}
    }

    final failedRecord = latestRecord.copyWith(
      lastFailedPartIndex: resolvedFailedPartIndex,
      lastErrorMessage: error ?? 'Processing error',
    );
    await _persistJobRecord(failedRecord);

    state = state.copyWith(
      activeRecord: () => failedRecord,
      interruptedJob: () => failedRecord,
      progress: state.progress.copyWith(
        status: ProcessingStatus.error,
        errorMessage: error ?? 'Video processing encountered an error.',
        failedPartIndex: resolvedFailedPartIndex,
      ),
    );

    try {
      final processor = ref.read(videoProcessorProvider);
      await processor.cancel();
    } catch (_) {}
    try {
      await ForegroundServiceManager.showCompleted(
        title: resolvedFailedPartIndex != null
            ? 'Export Paused at Part $resolvedFailedPartIndex'
            : 'Export Failed',
        message: error ?? 'Video processing encountered an error.',
      );
    } catch (_) {}
    await ForegroundServiceManager.stop();
  }

  /// Cancels the currently running export job, cleans partial files, and dismisses notifications.
  Future<void> cancelActiveJob() async {
    AppLogger.info('Cancelling active export job');
    await _processorSubscription?.cancel();
    _processorSubscription = null;

    final processor = ref.read(videoProcessorProvider);
    await processor.cancel();

    await ForegroundServiceManager.stop();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefKeyActiveJob);
    } catch (_) {}

    ref
        .read(partItemsControllerProvider.notifier)
        .resetProcessingToNotProcessed();

    state = state.copyWith(
      activeRecord: () => null,
      progress: const ProcessingProgress(status: ProcessingStatus.cancelled),
    );
  }

  Future<void> _persistJobRecord(ExportJobRecord record) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKeyActiveJob, jsonEncode(record.toJson()));
    } catch (e) {
      AppLogger.warning('Failed to persist active export job record: $e');
    }
  }
}
