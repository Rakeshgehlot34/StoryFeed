import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Pre-upload safety guard trimming 180s clips with raw un-edited MP4/AAC
/// durations slightly above 179.4s down to <= 179.0s (`-t 178.900`) so
/// YouTube never rounds 180.083s up to 3:01 standard video.
class ShortsSafeTrimHelper {
  const ShortsSafeTrimHelper._();

  static Future<double> probeRawDuration(String localPath) async {
    try {
      final session = await FFprobeKit.executeWithArguments([
        '-ignore_editlist',
        '1',
        '-v',
        'quiet',
        '-print_format',
        'json',
        '-show_format',
        '-show_streams',
        localPath,
      ]);
      if (!ReturnCode.isSuccess(await session.getReturnCode())) return 0.0;
      final out = (await session.getOutput()) ?? '';
      if (out.trim().isEmpty) return 0.0;
      final decoded = jsonDecode(out);
      if (decoded is! Map) return 0.0;
      var maxDur = 0.0;
      final fmt = decoded['format'];
      if (fmt is Map) {
        final fd = double.tryParse(fmt['duration']?.toString() ?? '') ?? 0.0;
        if (fd > maxDur) maxDur = fd;
      }
      final streams = decoded['streams'];
      if (streams is List) {
        for (final s in streams) {
          if (s is Map) {
            final sd = double.tryParse(s['duration']?.toString() ?? '') ?? 0.0;
            final ss =
                double.tryParse(s['start_time']?.toString() ?? '') ?? 0.0;
            final span = sd + (ss > 0.0 ? ss : 0.0);
            if (span > maxDur) maxDur = span;
          }
        }
      }
      return maxDur;
    } catch (_) {
      return 0.0;
    }
  }

  /// Returns a temp MP4 file path guaranteed <= 179.5s raw when [inputPath] has
  /// duration in (179.4s, 182.0s], otherwise returns null (caller uploads directly).
  static Future<String?> prepareIfNeeded({
    required String inputPath,
    required Future<String> Function(String sourcePath) resolveLocalInput,
    required double nominalDurationSeconds,
  }) async {
    String localIn = inputPath;
    final wasUri = inputPath.startsWith('content://');
    if (wasUri) {
      localIn = await resolveLocalInput(inputPath);
    }
    try {
      if (!await File(localIn).exists()) return null;
      final rawDur = await probeRawDuration(localIn);
      final effDur =
          rawDur > nominalDurationSeconds ? rawDur : nominalDurationSeconds;
      if (effDur <= 179.4 || effDur > 182.0) return null;

      final tmpDir = await getTemporaryDirectory();
      final outPath = p.join(
        tmpDir.path,
        'shorts_safe_${DateTime.now().millisecondsSinceEpoch}.mp4',
      );
      final copySession = await FFmpegKit.executeWithArguments([
        '-y',
        '-i',
        localIn,
        '-t',
        '178.900',
        '-map',
        '0:v:0',
        '-map',
        '0:a?',
        '-c',
        'copy',
        '-avoid_negative_ts',
        'make_zero',
        '-movflags',
        '+faststart',
        outPath,
      ]);
      if (ReturnCode.isSuccess(await copySession.getReturnCode()) &&
          await File(outPath).exists()) {
        final verifiedRaw = await probeRawDuration(outPath);
        if (verifiedRaw <= 0.0 || verifiedRaw <= 179.5) return outPath;
      }

      final encSession = await FFmpegKit.executeWithArguments([
        '-y',
        '-i',
        localIn,
        '-t',
        '178.900',
        '-map',
        '0:v:0',
        '-map',
        '0:a?',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-crf',
        '22',
        '-pix_fmt',
        'yuv420p',
        '-bf',
        '0',
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        '-ar',
        '48000',
        '-avoid_negative_ts',
        'make_zero',
        '-movflags',
        '+faststart',
        outPath,
      ]);
      if (ReturnCode.isSuccess(await encSession.getReturnCode()) &&
          await File(outPath).exists()) {
        return outPath;
      }
      return null;
    } finally {
      if (wasUri && localIn != inputPath) {
        try {
          final f = File(localIn);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }
}
