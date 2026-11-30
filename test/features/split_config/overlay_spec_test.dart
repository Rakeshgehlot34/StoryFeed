import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_splitter/features/split_config/domain/models/overlay_spec.dart';

void main() {
  group('OverlaySpec Message Resolution Hierarchy Tests', () {
    const baseName = 'epic_travel';

    test('1. Specific part override takes highest precedence', () {
      const spec = OverlaySpec(
        autoLabel: true,
        template: 'Part {n}/{total}',
        allPartsMessage: 'All Parts Intro: {name}',
      );

      final message = spec.resolveText(
        partIndex: 1,
        totalParts: 4,
        baseName: baseName,
        specificPartOverride: 'Finale - Part {n}',
      );

      expect(message, equals('Finale - Part 1'));
    });

    test(
      '2. All parts message takes precedence when no part override exists',
      () {
        const spec = OverlaySpec(
          autoLabel: true,
          template: 'Part {n}/{total}',
          allPartsMessage: 'Watch Till End! #{n} of {total}',
        );

        final message = spec.resolveText(
          partIndex: 2,
          totalParts: 5,
          baseName: baseName,
        );

        expect(message, equals('Watch Till End! #2 of 5'));
      },
    );

    test('3. Auto label template takes precedence when no overrides exist', () {
      const spec = OverlaySpec(
        autoLabel: true,
        template: 'Episode {n}/{total} - {name}',
      );

      final message = spec.resolveText(
        partIndex: 3,
        totalParts: 6,
        baseName: baseName,
      );

      expect(message, equals('Episode 3/6 - epic_travel'));
    });

    test('4. Returns null when auto label is disabled and no messages set', () {
      const spec = OverlaySpec(autoLabel: false, allPartsMessage: null);

      final message = spec.resolveText(
        partIndex: 1,
        totalParts: 3,
        baseName: baseName,
      );

      expect(message, isNull);
    });

    test(
      'Token replacement handles multiple occurrences of {n}, {total}, {name}',
      () {
        const spec = OverlaySpec(
          autoLabel: true,
          template: '[{name}] Part {n} of {total} ({n}/{total})',
        );

        final message = spec.resolveText(
          partIndex: 1,
          totalParts: 2,
          baseName: 'vlog',
        );

        expect(message, equals('[vlog] Part 1 of 2 (1/2)'));
      },
    );

    test(
      '6. Section messages: mid-parts (To Be Continued) + last-part (The End) in together & replace modes',
      () {
        const specTogether = OverlaySpec(
          partLabelMode: PartLabelMode.auto,
          template: 'Part {n}/{total}',
          midPartsMessageEnabled: true,
          midPartsMessage: 'To Be Continued...',
          lastPartMessageEnabled: true,
          lastPartMessage: 'The End',
          combineMode: OverlayCombineMode.together,
        );

        final p1 = specTogether.resolveStructured(
          partIndex: 1,
          totalParts: 5,
          baseName: baseName,
        );
        expect(p1.primaryText, equals('Part 1/5'));
        expect(p1.secondaryText, equals('To Be Continued...'));

        final p4 = specTogether.resolveStructured(
          partIndex: 4,
          totalParts: 5,
          baseName: baseName,
        );
        expect(p4.primaryText, equals('Part 4/5'));
        expect(p4.secondaryText, equals('To Be Continued...'));

        final p5 = specTogether.resolveStructured(
          partIndex: 5,
          totalParts: 5,
          baseName: baseName,
        );
        expect(p5.primaryText, equals('Part 5/5'));
        expect(p5.secondaryText, equals('The End'));

        // Single-part video -> Part 1 is Last Part -> gets ONLY The End (no auto label)
        final single = specTogether.resolveStructured(
          partIndex: 1,
          totalParts: 1,
          baseName: baseName,
        );
        expect(single.primaryText, equals('The End'));
        expect(single.secondaryText, isNull);

        // Replace mode swaps Part label for section message
        final specReplace = specTogether.copyWith(
          combineMode: OverlayCombineMode.replace,
        );
        final rep1 = specReplace.resolveStructured(
          partIndex: 2,
          totalParts: 5,
          baseName: baseName,
        );
        expect(rep1.primaryText, equals('To Be Continued...'));
        expect(rep1.secondaryText, isNull);

        // Disabling mid & last switches cleanly denies them
        final specDenied = specTogether.copyWith(
          midPartsMessageEnabled: false,
          lastPartMessageEnabled: false,
        );
        expect(
          specDenied
              .resolveStructured(
                partIndex: 1,
                totalParts: 5,
                baseName: baseName,
              )
              .secondaryText,
          isNull,
        );
        expect(
          specDenied
              .resolveStructured(
                partIndex: 5,
                totalParts: 5,
                baseName: baseName,
              )
              .secondaryText,
          isNull,
        );

        // Per-part hide suppresses both primary and secondary overlays
        final hidden = specTogether.resolveStructured(
          partIndex: 5,
          totalParts: 5,
          baseName: baseName,
          perPartOverride: PartLabelOverride.hide,
        );
        expect(hidden.isEmpty, isTrue);
      },
    );
  });
}
