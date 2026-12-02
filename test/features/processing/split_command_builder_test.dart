import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shorts_splitter/features/processing/data/overlay_renderer.dart';
import 'package:shorts_splitter/features/processing/data/split_command_builder.dart';
import 'package:shorts_splitter/features/processing/domain/models/video_metadata.dart';
import 'package:shorts_splitter/features/split_config/domain/models/background_spec.dart';
import 'package:shorts_splitter/features/split_config/domain/models/canvas_spec.dart';
import 'package:shorts_splitter/features/split_config/domain/models/clip_plan.dart';
import 'package:shorts_splitter/features/split_config/domain/models/clip_segment.dart';
import 'package:shorts_splitter/features/split_config/domain/models/overlay_spec.dart';
import 'package:shorts_splitter/features/split_config/domain/models/split_config.dart';
import 'package:shorts_splitter/features/split_config/domain/models/trim_range.dart';

import '../../utils/output_verifier.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ClipPlan buildSamplePlan({
    required BackgroundSpec backgroundSpec,
    CanvasResolution resolution = CanvasResolution.standard1080p,
    bool cropToFill = false,
  }) {
    return ClipPlan(
      items: const [
        ClipPlanItem(
          index: 1,
          startSeconds: 0.0,
          endSeconds: 8.0,
          formattedName: 'clip_part_001.mp4',
        ),
      ],
      canvasSpec: CanvasSpec(
        format: CanvasFormat.shorts916,
        resolution: resolution,
      ),
      backgroundSpec: backgroundSpec,
      overlaySpec: const OverlaySpec(),
      cropToFill: cropToFill,
      baseName: 'clip',
      sourceDurationSeconds: 70.0,
      trimRange: const TrimRange(startSeconds: 0.0, endSeconds: 8.0),
    );
  }

  const sampleMeta = VideoMetadata(
    duration: Duration(seconds: 70),
    sizeInBytes: 1024 * 1024 * 10,
    width: 1280,
    height: 720,
    fps: 30.0,
    hasAudio: true,
  );

  const sampleSegment = ClipSegment(
    index: 1,
    startSeconds: 0.0,
    durationSeconds: 8.0,
    formattedName: 'clip_part_001.mp4',
  );

  group('SplitCommandBuilder argument ordering & parity with Web pipeline', () {
    test(
      'places overlay -i strictly BEFORE -t so output duration applies to all streams',
      () {
        const overlayPath = '/tmp/test_overlay.png';
        for (final isHw in [false, true]) {
          for (final isFallback in [false, true]) {
            final args = SplitCommandBuilder.buildArguments(
              inputPath: '/tmp/source.mp4',
              segment: sampleSegment,
              outputPath: '/tmp/out.mp4',
              aspectRatio: AspectRatioOption.blurVertical,
              plan: buildSamplePlan(
                backgroundSpec: const BlurBackgroundSpec(),
              ),
              sourceMeta: sampleMeta,
              overlayPngPath: overlayPath,
              cpuThreads: 4,
              useHardwareMediaCodec: isHw && !isFallback,
              isSoftwareFallback: isFallback,
            );

            final tIndex = args.indexOf('-t');
            final overlayIdx = args.indexOf(overlayPath);
            final filterIdx = args.indexOf('-filter_complex');
            final outIdx = args.indexOf('/tmp/out.mp4');

            expect(tIndex, greaterThan(0));
            expect(overlayIdx, greaterThan(0));
            expect(
              overlayIdx,
              lessThan(tIndex),
              reason: 'Overlay -i must come before -t in FFmpeg CLI args',
            );
            expect(tIndex, lessThan(filterIdx));
            expect(outIdx, equals(args.length - 1));
            expect(args.contains('copy'), isFalse);
            expect(args.contains('-max_muxing_queue_size'), isTrue);
            expect(args.contains('+faststart'), isTrue);
          }
        }
      },
    );

    test(
      'places looped background image -i and overlay -i strictly BEFORE -t',
      () {
        const bgPath = '/tmp/bg_custom.jpg';
        const overlayPath = '/tmp/overlay.png';

        final args = SplitCommandBuilder.buildArguments(
          inputPath: '/tmp/source.mp4',
          segment: sampleSegment,
          outputPath: '/tmp/out_img.mp4',
          aspectRatio: AspectRatioOption.blurVertical,
          plan: buildSamplePlan(
            backgroundSpec: const ImageBackgroundSpec(imagePath: bgPath),
          ),
          sourceMeta: sampleMeta,
          overlayPngPath: overlayPath,
          cpuThreads: 4,
        );

        final tIndex = args.indexOf('-t');
        final bgIdx = args.indexOf(bgPath);
        final overlayIdx = args.indexOf(overlayPath);

        expect(bgIdx, greaterThan(0));
        expect(overlayIdx, greaterThan(bgIdx));
        expect(bgIdx, lessThan(tIndex));
        expect(overlayIdx, lessThan(tIndex));
        expect(args[bgIdx - 3], equals('-loop'));
        expect(args[bgIdx - 2], equals('1'));
        expect(args[bgIdx - 1], equals('-i'));
      },
    );

    test(
      '4K plan upgrades encoder level to 5.1, crf 18, and 320k AAC audio',
      () {
        final args = SplitCommandBuilder.buildArguments(
          inputPath: '/tmp/source.mp4',
          segment: sampleSegment,
          outputPath: '/tmp/out_4k.mp4',
          aspectRatio: AspectRatioOption.blurVertical,
          plan: buildSamplePlan(
            backgroundSpec: const SolidColorBackgroundSpec(),
            resolution: CanvasResolution.ultraHd4k,
          ),
          sourceMeta: sampleMeta,
          overlayPngPath: null,
          cpuThreads: 4,
        );

        expect(args[args.indexOf('-level') + 1], equals('5.1'));
        expect(args[args.indexOf('-crf') + 1], equals('18'));
        expect(args[args.indexOf('-b:a') + 1], equals('320k'));
      },
    );

    test(
      'maps probed videoStreamIndex and defaultAudioIndex and uses low-memory main fallback without invalid level 3.1',
      () {
        const multiTrackMeta = VideoMetadata(
          duration: Duration(seconds: 70),
          sizeInBytes: 1024 * 1024 * 10,
          width: 1920,
          height: 1080,
          fps: 24.0,
          hasAudio: true,
          videoStreamIndex: 1,
          defaultAudioIndex: 2,
        );

        final fallbackArgs = SplitCommandBuilder.buildArguments(
          inputPath: '/tmp/movie.mkv',
          segment: sampleSegment,
          outputPath: '/tmp/out_fallback.mp4',
          aspectRatio: AspectRatioOption.blurVertical,
          plan: buildSamplePlan(
            backgroundSpec: const BlurBackgroundSpec(),
          ),
          sourceMeta: multiTrackMeta,
          overlayPngPath: '/tmp/ov.png',
          cpuThreads: 8,
          isSoftwareFallback: true,
        );

        expect(
          fallbackArgs[fallbackArgs.indexOf('-filter_complex') + 1],
          contains('[0:v:1]'),
        );
        expect(fallbackArgs, contains('0:a:2?'));
        expect(fallbackArgs[fallbackArgs.indexOf('-threads') + 1], equals('2'));
        expect(
          fallbackArgs[fallbackArgs.indexOf('-filter_complex_threads') + 1],
          equals('2'),
        );
        expect(
          fallbackArgs[fallbackArgs.indexOf('-profile:v') + 1],
          equals('main'),
        );
        expect(fallbackArgs[fallbackArgs.indexOf('-level') + 1], equals('4.1'));
        expect(fallbackArgs[fallbackArgs.indexOf('-crf') + 1], equals('24'));
        expect(
          fallbackArgs[fallbackArgs.indexOf('-preset') + 1],
          equals('ultrafast'),
        );

        final noAudioArgs = SplitCommandBuilder.buildArguments(
          inputPath: '/tmp/movie.mkv',
          segment: sampleSegment,
          outputPath: '/tmp/out_muted.mp4',
          aspectRatio: AspectRatioOption.original,
          plan: null,
          sourceMeta: multiTrackMeta,
          overlayPngPath: null,
          cpuThreads: 4,
          dropAudio: true,
        );
        expect(noAudioArgs, contains('-an'));
        expect(noAudioArgs.any((a) => a.startsWith('0:a:')), isFalse);
        expect(noAudioArgs, contains('0:v:1'));
      },
    );
  });

  group('Real FFmpeg split execution with OverlayRenderer + Blur background',
      () {
    const fixturePath = 'test/fixtures/test_70s.mp4';
    late Directory tempOutDir;

    setUpAll(() {
      if (!File(fixturePath).existsSync()) {
        fail('Fixture $fixturePath not found. Run scripts/make_fixtures.sh.');
      }
      tempOutDir =
          Directory.systemTemp.createTempSync('split_cmd_builder_test_');
    });

    tearDownAll(() {
      if (tempOutDir.existsSync()) {
        tempOutDir.deleteSync(recursive: true);
      }
    });

    test(
      'transcodes 8s 9:16 clip with OverlayRenderer PNG and bounds duration accurately',
      () async {
        final sourceProbe = await OutputVerifier.probe(fixturePath);
        final sourceMeta = VideoMetadata(
          duration:
              Duration(milliseconds: (sourceProbe.duration * 1000).round()),
          sizeInBytes: sourceProbe.sizeBytes,
          width: sourceProbe.width ?? 1280,
          height: sourceProbe.height ?? 720,
          fps: sourceProbe.fps ?? 30.0,
          hasAudio: sourceProbe.hasAudio,
          rotation: sourceProbe.rotation ?? 0,
        );

        final overlayPngPath = p.join(tempOutDir.path, 'overlay_part_1.png');
        await OverlayRenderer.renderToPngFile(
          text: 'Part 1/2',
          secondaryText: 'To Be Continued...',
          width: 1080,
          height: 1920,
          overlaySpec: const OverlaySpec(),
          outputPath: overlayPngPath,
        );
        expect(File(overlayPngPath).existsSync(), isTrue);

        final outputMp4 = p.join(tempOutDir.path, 'test_70s_part_001.mp4');
        const segment = ClipSegment(
          index: 1,
          startSeconds: 2.0,
          durationSeconds: 8.0,
          formattedName: 'test_70s_part_001.mp4',
        );

        final args = SplitCommandBuilder.buildArguments(
          inputPath: fixturePath,
          segment: segment,
          outputPath: outputMp4,
          aspectRatio: AspectRatioOption.blurVertical,
          plan: buildSamplePlan(
            backgroundSpec: const BlurBackgroundSpec(),
          ),
          sourceMeta: sourceMeta,
          overlayPngPath: overlayPngPath,
          cpuThreads: 2,
        );

        final res = await Process.run('ffmpeg', args);
        expect(
          res.exitCode,
          0,
          reason: 'FFmpeg execution failed: ${res.stderr}',
        );

        final outProbe = await OutputVerifier.probe(outputMp4);
        expect(outProbe.hasVideo, isTrue);
        expect(outProbe.hasAudio, isTrue);
        expect(outProbe.width, equals(1080));
        expect(outProbe.height, equals(1920));
        expect(outProbe.duration, closeTo(8.0, 0.5));
      },
    );

    test(
      'Shorts duration <= 180s caps FFmpeg -t to <= 179.500 and emits -avoid_negative_ts make_zero',
      () {
        const segment = ClipSegment(
          index: 1,
          startSeconds: 0.0,
          durationSeconds: 180.0,
          formattedName: 'shorts_part_001.mp4',
        );
        const meta = VideoMetadata(
          duration: Duration(seconds: 600),
          sizeInBytes: 1024000,
          width: 1920,
          height: 1080,
        );
        final args = SplitCommandBuilder.buildArguments(
          inputPath: '/tmp/in.mp4',
          segment: segment,
          outputPath: '/tmp/out.mp4',
          aspectRatio: AspectRatioOption.blurVertical,
          plan: buildSamplePlan(backgroundSpec: const BlurBackgroundSpec()),
          sourceMeta: meta,
          overlayPngPath: null,
          cpuThreads: 2,
        );

        final avoidIdx = args.indexOf('-avoid_negative_ts');
        expect(avoidIdx, greaterThanOrEqualTo(0));
        expect(args[avoidIdx + 1], equals('make_zero'));

        final tIdx = args.indexOf('-t');
        expect(tIdx, greaterThanOrEqualTo(0));
        expect(double.parse(args[tIdx + 1]), lessThanOrEqualTo(179.5));
      },
    );
  });
}
