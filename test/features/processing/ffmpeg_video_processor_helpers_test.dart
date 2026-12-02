import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shorts_splitter/core/utils/storage_utils.dart';
import 'package:shorts_splitter/features/processing/data/ffmpeg_video_processor.dart';

void main() {
  group('FFmpegVideoProcessor mobile helpers', () {
    test('recommendedMobileThreads caps 1080p to <=4 and 4K to 2 on Android',
        () {
      expect(
        FFmpegVideoProcessor.recommendedMobileThreads(
          processorCount: 8,
          isAndroid: true,
          is4k: false,
        ),
        equals(4),
      );
      expect(
        FFmpegVideoProcessor.recommendedMobileThreads(
          processorCount: 8,
          isAndroid: true,
          is4k: true,
        ),
        equals(2),
      );
      expect(
        FFmpegVideoProcessor.recommendedMobileThreads(
          processorCount: 8,
          isAndroid: false,
          is4k: false,
        ),
        equals(8),
      );
    });

    test('selectStreamIndices skips attached_pic and picks default audio track',
        () {
      final result = FFmpegVideoProcessor.selectStreamIndices([
        {
          'codec_type': 'video',
          'disposition': {'attached_pic': 1},
        },
        {
          'codec_type': 'video',
          'disposition': {'attached_pic': 0, 'default': 1},
        },
        {
          'codec_type': 'audio',
          'disposition': {'default': 0},
        },
        {
          'codec_type': 'audio',
          'disposition': {'default': 1},
        },
      ]);

      expect(result.videoStreamPos, equals(1));
      expect(result.defaultAudioIndex, equals(1));
    });

    test('extractErrorSummary & formatFailureMessage surface FFmpeg failure',
        () {
      const sampleStderr = '''
ffmpeg version 8.0 Copyright (c) 2000-2025 the FFmpeg developers
Input #0, matroska,webm, from '/data/user/0/cache/movie.mkv':
[aac @ 0x7a] Could not write header for output file #0: No space left on device
Conversion failed!
''';
      final summary = FFmpegVideoProcessor.extractErrorSummary(sampleStderr);
      expect(summary, isNotNull);
      expect(summary, contains('No space left on device'));
      expect(summary, isNot('Conversion failed!'));

      final msg = FFmpegVideoProcessor.formatFailureMessage(
        clipName: 'Movie_part_001.mp4',
        primaryReturnCode: 1,
        primaryTimedOut: false,
        primaryErrorSummary:
            '[aac @ 0x7a] Error initializing output stream: No space left on device',
        primaryVerifyReason: null,
        fallbackReturnCode: 1,
        fallbackTimedOut: false,
        fallbackErrorSummary: 'No space left on device',
        fallbackVerifyReason: null,
      );
      expect(msg, contains('Movie_part_001.mp4'));
      expect(msg, contains('rc=1'));
      expect(msg, contains('No space left on device'));
    });

    test(
        'StorageUtils.purgeStaleTempMediaCache clears stale picker & temp files while keeping active paths',
        () async {
      final root = Directory.systemTemp.createTempSync('cache_purge_test_');
      try {
        final fpDir = Directory(p.join(root.path, 'file_picker', '170000'));
        fpDir.createSync(recursive: true);
        final oldMovie = File(p.join(fpDir.path, 'old_movie.mkv'))
          ..writeAsBytesSync(List<int>.filled(4096, 1));
        final activeMovie = File(p.join(fpDir.path, 'active_movie.mkv'))
          ..writeAsBytesSync(List<int>.filled(2048, 2));

        final uuidDir = Directory(
          p.join(root.path, '123e4567-e89b-12d3-a456-426614174000'),
        )..createSync();
        final staleImg = File(p.join(uuidDir.path, 'stale_img.jpg'))
          ..writeAsBytesSync(List<int>.filled(1024, 3));

        final staleProbe = File(p.join(root.path, 'probe_stream_123.mp4'))
          ..writeAsBytesSync(List<int>.filled(512, 4));
        final unrelatedFile = File(p.join(root.path, 'keep_me.txt'))
          ..writeAsStringSync('keep');

        final freed = await StorageUtils.purgeStaleTempMediaCache(
          preservePaths: {activeMovie.path},
          overrideTempDir: root,
        );

        expect(freed, equals(4096 + 1024 + 512));
        expect(oldMovie.existsSync(), isFalse);
        expect(staleImg.existsSync(), isFalse);
        expect(staleProbe.existsSync(), isFalse);
        expect(activeMovie.existsSync(), isTrue);
        expect(unrelatedFile.existsSync(), isTrue);
      } finally {
        if (root.existsSync()) root.deleteSync(recursive: true);
      }
    });
  });
}
