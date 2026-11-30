import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorts_splitter/features/output/domain/models/exported_clip.dart';
import 'package:shorts_splitter/features/plan_review/domain/models/clip_processing_state.dart';
import 'package:shorts_splitter/features/processing/domain/export_config_serializer.dart';
import 'package:shorts_splitter/features/processing/domain/export_job_controller.dart';
import 'package:shorts_splitter/features/processing/domain/models/processing_progress.dart';
import 'package:shorts_splitter/features/split_config/domain/models/background_spec.dart';
import 'package:shorts_splitter/features/split_config/domain/models/canvas_spec.dart';
import 'package:shorts_splitter/features/split_config/domain/models/clip_segment.dart';
import 'package:shorts_splitter/features/split_config/domain/models/overlay_spec.dart';
import 'package:shorts_splitter/features/split_config/domain/models/plan_calculator.dart';
import 'package:shorts_splitter/features/split_config/domain/models/split_config.dart';
import 'package:shorts_splitter/features/split_config/domain/models/trim_range.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ExportJobRecord serialization tests', () {
    test('Correctly serializes and deserializes ExportJobRecord', () {
      final segments = [
        const ClipSegment(
          index: 1,
          startSeconds: 0.0,
          durationSeconds: 15.0,
          formattedName: 'vlog_part_001.mp4',
        ),
        const ClipSegment(
          index: 2,
          startSeconds: 15.0,
          durationSeconds: 15.0,
          formattedName: 'vlog_part_002.mp4',
        ),
      ];

      final completedClips = [
        ExportedClip(
          path: '/movies/vlog_part_001.mp4',
          fileName: 'vlog_part_001.mp4',
          partIndex: 1,
          totalParts: 2,
          duration: const Duration(seconds: 15),
          sizeInBytes: 10240,
          createdAt: DateTime(2026, 1, 1),
        ),
      ];

      final record = ExportJobRecord(
        id: 'job_123',
        inputPath: '/input/vlog.mp4',
        videoFileName: 'vlog.mp4',
        baseName: 'vlog',
        totalDurationSeconds: 30.0,
        segments: segments,
        outputDirectoryPath: '/movies',
        completedClips: completedClips,
        currentClipIndex: 2,
        totalClips: 2,
        createdAt: DateTime(2026, 1, 1, 12, 0),
      );

      final json = record.toJson();
      final revived = ExportJobRecord.fromJson(json);

      expect(revived.id, 'job_123');
      expect(revived.inputPath, '/input/vlog.mp4');
      expect(revived.videoFileName, 'vlog.mp4');
      expect(revived.baseName, 'vlog');
      expect(revived.totalDurationSeconds, 30.0);
      expect(revived.segments.length, 2);
      expect(revived.segments.first.formattedName, 'vlog_part_001.mp4');
      expect(revived.completedClips.length, 1);
      expect(revived.completedClips.first.fileName, 'vlog_part_001.mp4');
      expect(revived.currentClipIndex, 2);
      expect(revived.totalClips, 2);
    });

    test('ExportJobState copyWith updates progress and records cleanly', () {
      const state = ExportJobState();
      expect(state.isExporting, isFalse);
      expect(state.hasInterruptedJob, isFalse);

      final updated = state.copyWith(
        progress: const ProcessingProgress(
          status: ProcessingStatus.processing,
          overallProgress: 0.5,
          currentClipIndex: 1,
          totalClips: 2,
        ),
      );

      expect(updated.isExporting, isTrue);
      expect(updated.progress.overallProgress, 0.5);
    });

    test(
      'Persists and restores SplitConfig (4K, overlays) and ClipPlan for interrupted/failed resume',
      () {
        const config = SplitConfig(
          targetDurationSeconds: 180,
          mode: SplitMode.precise,
          canvasSpec: CanvasSpec(
            format: CanvasFormat.shorts916,
            resolution: CanvasResolution.ultraHd4k,
          ),
          backgroundSpec: BlurBackgroundSpec(),
          overlaySpec: OverlaySpec(
            partLabelMode: PartLabelMode.always,
            midPartsMessageEnabled: true,
            midPartsMessage: 'To Be Continued...',
            lastPartMessageEnabled: true,
            lastPartMessage: 'The End',
            combineMode: OverlayCombineMode.together,
          ),
          cropToFill: false,
          customBaseName: 'Jailer_2_Cut',
        );

        final plan = PlanCalculator.generateAutoPlan(
          trimRange: const TrimRange(startSeconds: 0.0, endSeconds: 300.0),
          targetClipDurationSeconds: 180,
          mergeShortTrailingClip: true,
          baseName: 'Jailer_2_Cut',
          canvasSpec: config.canvasSpec,
          backgroundSpec: config.backgroundSpec,
          overlaySpec: config.overlaySpec,
          cropToFill: false,
          sourceDurationSeconds: 300.0,
        );

        final record = ExportJobRecord(
          id: 'job_restore_1',
          inputPath: '/input/movie.mp4',
          videoFileName: 'movie.mp4',
          baseName: 'Jailer_2_Cut',
          totalDurationSeconds: 300.0,
          segments: plan.segments,
          outputDirectoryPath: 'Movies/StoryFeed/Jailer_2_Cut',
          completedClips: const [],
          currentClipIndex: 2,
          totalClips: plan.items.length,
          createdAt: DateTime(2026, 11, 30, 12, 0),
          splitConfigJson: ExportConfigSerializer.splitConfigToJson(config),
          clipPlanJson: ExportConfigSerializer.clipPlanToJson(plan),
          lastFailedPartIndex: 2,
          lastErrorMessage: 'Socket closed at part 2',
        );

        final revived = ExportJobRecord.fromJson(record.toJson());
        final revivedConfig = ExportConfigSerializer.splitConfigFromJson(
          revived.splitConfigJson!,
        );
        final revivedPlan =
            ExportConfigSerializer.clipPlanFromJson(revived.clipPlanJson);

        expect(revived.lastFailedPartIndex, 2);
        expect(revived.lastErrorMessage, 'Socket closed at part 2');
        expect(revivedConfig.canvasSpec.resolution, CanvasResolution.ultraHd4k);
        expect(revivedConfig.overlaySpec.midPartsMessageEnabled, isTrue);
        expect(revivedConfig.overlaySpec.lastPartMessage, 'The End');
        expect(revivedPlan, isNotNull);
        expect(
          revivedPlan!.items.first.resolvedSecondaryMessage,
          'To Be Continued...',
        );
        expect(revivedPlan.items.last.resolvedSecondaryMessage, 'The End');
      },
    );

    test(
      'PartSelectionHelpers.selectFromPartOrUnfinished keeps 1..22 saved and selects from failed part 23',
      () {
        final items = List.generate(
          52,
          (i) => PartItem(
            segment: ClipSegment(
              index: i + 1,
              startSeconds: i * 180.0,
              durationSeconds: 180.0,
              formattedName:
                  'movie_part_${(i + 1).toString().padLeft(3, '0')}.mp4',
            ),
          ),
        );
        final saved = {for (int i = 1; i <= 22; i++) i};

        final updated = PartSelectionHelpers.selectFromPartOrUnfinished(
          items,
          23,
          completedIndices: saved,
        );

        expect(updated.firstWhere((e) => e.index == 1).isSelected, isFalse);
        expect(updated.firstWhere((e) => e.index == 22).isProcessed, isTrue);
        expect(updated.firstWhere((e) => e.index == 22).isSelected, isFalse);
        expect(updated.firstWhere((e) => e.index == 23).isFailed, isTrue);
        expect(updated.firstWhere((e) => e.index == 23).isSelected, isTrue);
        expect(updated.firstWhere((e) => e.index == 52).isSelected, isTrue);
      },
    );
  });
}
