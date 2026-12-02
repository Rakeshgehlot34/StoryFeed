import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_splitter/core/utils/formatters.dart';

void main() {
  group('Formatters filename preservation & padding', () {
    test(
      'stripVideoExtension strips only known video extensions and preserves dots',
      () {
        expect(
          Formatters.stripVideoExtension('Movie.2026.1080p.DDP5.1.mkv'),
          'Movie.2026.1080p.DDP5.1',
        );
        expect(
          Formatters.stripVideoExtension('Episode.04.5.1'),
          'Episode.04.5.1',
        );
        expect(Formatters.stripVideoExtension('Sample.MP4'), 'Sample');
        expect(Formatters.stripVideoExtension('clip_v2.mov'), 'clip_v2');
      },
    );

    test(
      'sanitizeFileName keeps internal dots and removes illegal characters',
      () {
        expect(
          Formatters.sanitizeFileName('Jailer.2.2026.5.1.mp4'),
          'Jailer.2.2026.5.1',
        );
        expect(
          Formatters.sanitizeFileName('My:Video/Part*1.mkv'),
          'My_Video_Part_1',
        );
        expect(Formatters.sanitizeFileName('...  '), 'video');
      },
    );

    test('formatClipFileName produces sequential zero-padded part names', () {
      expect(
        Formatters.formatClipFileName('Jailer.2.2026.5.1.mkv', 1, 12),
        'Jailer.2.2026.5.1_part_001.mp4',
      );
      expect(
        Formatters.formatClipFileName('Long.Series.v2', 42, 1200),
        'Long.Series.v2_part_0042.mp4',
      );
    });
  });
}
