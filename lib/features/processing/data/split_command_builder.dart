import 'dart:math' as math;

import '../../../app/constants.dart';
import '../../split_config/domain/models/canvas_spec.dart';
import '../../split_config/domain/models/clip_plan.dart';
import '../../split_config/domain/models/clip_segment.dart';
import '../../split_config/domain/models/split_config.dart';
import '../domain/filter_graph_builder.dart';
import '../domain/models/video_metadata.dart';

/// Deterministic builder producing FFmpeg CLI arguments for clip splitting & transcoding,
/// mirroring the Web Tester `build_ffmpeg_command` pipeline (output `-t` placed strictly
/// AFTER all `-i` inputs so overlays and looped images never truncate the video duration).
class SplitCommandBuilder {
  const SplitCommandBuilder._();

  static List<String> buildArguments({
    required String inputPath,
    required ClipSegment segment,
    required String outputPath,
    required AspectRatioOption aspectRatio,
    required ClipPlan? plan,
    required VideoMetadata sourceMeta,
    required String? overlayPngPath,
    required int cpuThreads,
    bool useHardwareMediaCodec = false,
    bool isSoftwareFallback = false,
    bool dropAudio = false,
  }) {
    final startStr = segment.startSeconds.toStringAsFixed(3);
    // Keep Shorts-range clips strictly below 180.000s (default 179.0s margin, max 179.5s hard ceiling).
    final cappedDuration =
        segment.durationSeconds <= AppConstants.maxClipDurationSeconds
            ? math.min(segment.durationSeconds, 179.5)
            : segment.durationSeconds;
    final durationStr = cappedDuration.toStringAsFixed(3);
    final videoMap = sourceMeta.videoStreamIndex <= 0
        ? '0:v:0'
        : '0:v:${sourceMeta.videoStreamIndex}';
    final audioMap = '0:a:${sourceMeta.defaultAudioIndex}?';
    final effectiveThreads =
        isSoftwareFallback ? math.min(cpuThreads, 2) : cpuThreads.clamp(1, 8);
    final filterThreads = math.min(effectiveThreads, 2).toString();

    final args = <String>[
      '-y',
      '-ss',
      startStr,
      '-i',
      inputPath,
    ];

    final filterArgs = <String>[];
    var usesComplexFilter = false;
    if (plan != null) {
      final filterResult = FilterGraphBuilder.build(
        sourceWidth: sourceMeta.width,
        sourceHeight: sourceMeta.height,
        canvasSpec: plan.canvasSpec,
        backgroundSpec: plan.backgroundSpec,
        cropToFill: plan.cropToFill,
        rotationDegrees: sourceMeta.rotation,
        sar: sourceMeta.sar,
        videoStreamIndex: sourceMeta.videoStreamIndex,
        verticalPosition: plan.verticalPosition,
        verticalOffsetFraction: plan.verticalOffsetFraction,
        overlayPngPath: overlayPngPath,
        displayWholeClip: plan.overlaySpec.displayWholeClip,
        displayDurationSeconds: plan.overlaySpec.displayDurationSeconds,
      );

      // Additional inputs (background image / overlay PNG) MUST precede output `-t`.
      args.addAll(filterResult.additionalInputArgs);

      if (filterResult.filterComplex != null) {
        usesComplexFilter = true;
        filterArgs.addAll(['-filter_complex', filterResult.filterComplex!]);
        filterArgs.addAll(['-map', filterResult.outputVideoMap]);
      } else if (filterResult.simpleFilter != null) {
        filterArgs.addAll(['-vf', filterResult.simpleFilter!]);
        filterArgs.addAll(['-map', filterResult.outputVideoMap]);
      } else {
        filterArgs.addAll(['-map', videoMap]);
      }
    } else {
      switch (aspectRatio) {
        case AspectRatioOption.cropVertical:
          filterArgs.addAll([
            '-vf',
            "crop='if(gte(a,9/16),ih*9/16,iw)':'if(gte(a,9/16),ih,iw*16/9)':'(iw-ow)/2':'(ih-oh)/2',scale=1080:1920:force_original_aspect_ratio=decrease,pad=1080:1920:(ow-iw)/2:(oh-ih)/2,setsar=1",
            '-map',
            videoMap,
          ]);
        case AspectRatioOption.blurVertical:
          usesComplexFilter = true;
          filterArgs.addAll([
            '-filter_complex',
            '[$videoMap]scale=108:192:force_original_aspect_ratio=increase,crop=108:192,boxblur=5:1,scale=1080:1920:flags=bicubic[bg];[$videoMap]scale=1080:1920:force_original_aspect_ratio=decrease[fg];[bg][fg]overlay=(W-w)/2:(H-h)/2,setsar=1[outv]',
            '-map',
            '[outv]',
          ]);
        case AspectRatioOption.original:
          filterArgs.addAll([
            '-vf',
            'scale=trunc(iw/2)*2:trunc(ih/2)*2,setsar=1',
            '-map',
            videoMap,
          ]);
      }
    }

    // Place `-t` AFTER all `-i` inputs so FFmpeg bounds the entire output clip cleanly.
    args.addAll(['-t', durationStr]);
    if (usesComplexFilter) {
      args.addAll(['-filter_complex_threads', filterThreads]);
    } else {
      args.addAll(['-filter_threads', filterThreads]);
    }
    args.addAll(filterArgs);

    // Map probed default audio stream safely unless audio fallback is disabled.
    if (!dropAudio) {
      args.addAll(['-map', audioMap]);
    } else {
      args.add('-an');
    }
    args.addAll(['-threads', effectiveThreads.toString()]);

    final is4k = plan?.canvasSpec.resolution == CanvasResolution.ultraHd4k ||
        (plan != null &&
            (plan.canvasSpec.width > 1920 || plan.canvasSpec.height > 1920));
    final h264Level = is4k ? '5.1' : '4.1';
    final crfVal = is4k ? '18' : '22';
    final audioBitrate = is4k ? '320k' : '192k';

    if (useHardwareMediaCodec) {
      args.addAll([
        '-c:v',
        'h264_mediacodec',
        '-b:v',
        '3500k',
        '-maxrate',
        '5000k',
        '-bufsize',
        '8000k',
        '-pix_fmt',
        'yuv420p',
      ]);
      _appendAudioAndMuxArgs(
        args,
        audioBitrate: '192k',
        dropAudio: dropAudio,
        outputPath: outputPath,
      );
      return args;
    }

    if (isSoftwareFallback) {
      // Low-memory compatibility profile (never constrains 1080p/4K with invalid level 3.1).
      args.addAll([
        '-c:v',
        'libx264',
        '-profile:v',
        'main',
        '-level',
        h264Level,
        '-preset',
        'ultrafast',
        '-crf',
        '24',
        '-g',
        '48',
        '-keyint_min',
        '24',
        '-pix_fmt',
        'yuv420p',
      ]);
      _appendAudioAndMuxArgs(
        args,
        audioBitrate: '192k',
        dropAudio: dropAudio,
        outputPath: outputPath,
      );
      return args;
    }

    args.addAll([
      '-c:v',
      'libx264',
      '-profile:v',
      'high',
      '-level',
      h264Level,
      '-preset',
      'veryfast',
      '-crf',
      crfVal,
      '-g',
      '48',
      '-keyint_min',
      '24',
      '-pix_fmt',
      'yuv420p',
    ]);
    _appendAudioAndMuxArgs(
      args,
      audioBitrate: audioBitrate,
      dropAudio: dropAudio,
      outputPath: outputPath,
    );
    return args;
  }

  static void _appendAudioAndMuxArgs(
    List<String> args, {
    required String audioBitrate,
    required bool dropAudio,
    required String outputPath,
  }) {
    if (!dropAudio) {
      args.addAll([
        '-c:a',
        'aac',
        '-b:a',
        audioBitrate,
        '-ac',
        '2',
        '-ar',
        '48000',
      ]);
    }
    args.addAll([
      '-avoid_negative_ts',
      'make_zero',
      '-movflags',
      '+faststart',
      '-max_muxing_queue_size',
      '1024',
      outputPath,
    ]);
  }
}
