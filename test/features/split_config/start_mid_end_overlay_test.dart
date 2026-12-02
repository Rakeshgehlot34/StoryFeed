import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_splitter/features/processing/domain/export_config_serializer.dart';
import 'package:shorts_splitter/features/split_config/domain/models/overlay_spec.dart';
import 'package:shorts_splitter/features/split_config/presentation/widgets/overlay_settings_card.dart';
import 'package:shorts_splitter/features/split_config/presentation/widgets/section_messages_panel.dart';

void main() {
  group('Start / Middle / End Custom Part Messages', () {
    test('OverlaySpec resolves independent Part 1, Middle, and Last messages',
        () {
      const spec = OverlaySpec(
        partLabelMode: PartLabelMode.auto,
        template: 'Part {n}/{total}',
        firstPartMessageEnabled: true,
        firstPartMessage: 'Watch Till The End!',
        midPartsMessageEnabled: true,
        midPartsMessage: 'To Be Continued...',
        lastPartMessageEnabled: true,
        lastPartMessage: 'The End',
        combineMode: OverlayCombineMode.together,
      );

      expect(spec.hasAnyProjectOverlay, isTrue);

      final part1 = spec.resolveStructured(
        partIndex: 1,
        totalParts: 5,
        baseName: 'story_arc',
      );
      expect(part1.primaryText, equals('Part 1/5'));
      expect(part1.secondaryText, equals('Watch Till The End!'));

      final part3 = spec.resolveStructured(
        partIndex: 3,
        totalParts: 5,
        baseName: 'story_arc',
      );
      expect(part3.primaryText, equals('Part 3/5'));
      expect(part3.secondaryText, equals('To Be Continued...'));

      final part5 = spec.resolveStructured(
        partIndex: 5,
        totalParts: 5,
        baseName: 'story_arc',
      );
      expect(part5.primaryText, equals('Part 5/5'));
      expect(part5.secondaryText, equals('The End'));

      // Single-part video -> lastPartMessage wins over first/mid.
      final single = spec.resolveStructured(
        partIndex: 1,
        totalParts: 1,
        baseName: 'story_arc',
      );
      expect(single.primaryText, equals('The End'));
      expect(single.secondaryText, isNull);

      // Replace mode swaps part badge with Start/End messages cleanly.
      final replaceSpec =
          spec.copyWith(combineMode: OverlayCombineMode.replace);
      expect(
        replaceSpec
            .resolveStructured(
              partIndex: 1,
              totalParts: 5,
              baseName: 'story_arc',
            )
            .primaryText,
        equals('Watch Till The End!'),
      );
      expect(
        replaceSpec
            .resolveStructured(
              partIndex: 5,
              totalParts: 5,
              baseName: 'story_arc',
            )
            .primaryText,
        equals('The End'),
      );

      // Disabling Start message causes Part 1 to inherit Middle message.
      final noStartSpec = spec.copyWith(firstPartMessageEnabled: false);
      expect(
        noStartSpec
            .resolveStructured(
              partIndex: 1,
              totalParts: 5,
              baseName: 'story_arc',
            )
            .secondaryText,
        equals('To Be Continued...'),
      );
    });

    test(
        'OverlaySpec.hasAnyProjectOverlay is true when only firstPartMessage is enabled',
        () {
      const spec = OverlaySpec(
        partLabelMode: PartLabelMode.never,
        firstPartMessageEnabled: true,
        firstPartMessage: 'Opening Hook!',
      );
      expect(spec.hasAnyProjectOverlay, isTrue);
      final p1 = spec.resolveStructured(
        partIndex: 1,
        totalParts: 4,
        baseName: 'clip',
      );
      expect(p1.primaryText, equals('Opening Hook!'));
      expect(
        spec
            .resolveStructured(partIndex: 2, totalParts: 4, baseName: 'clip')
            .isEmpty,
        isTrue,
      );
    });

    test(
        'ExportConfigSerializer round-trips firstPartMessageEnabled and firstPartMessage',
        () {
      const original = OverlaySpec(
        partLabelMode: PartLabelMode.always,
        template: 'Ep {n}/{total}',
        firstPartMessageEnabled: true,
        firstPartMessage: 'Story Begins Here!',
        midPartsMessageEnabled: true,
        midPartsMessage: 'Next Part Coming!',
        lastPartMessageEnabled: true,
        lastPartMessage: 'Finale!',
        combineMode: OverlayCombineMode.replace,
      );

      final decoded = ExportConfigSerializer.overlaySpecFromJson(
        ExportConfigSerializer.overlaySpecToJson(original),
      );
      expect(decoded.firstPartMessageEnabled, isTrue);
      expect(decoded.firstPartMessage, equals('Story Begins Here!'));
      expect(decoded, equals(original));
    });
  });

  group('SectionMessagesPanel & OverlaySettingsCard Widget Tests', () {
    testWidgets('Toggling Start / First Part updates middle label and presets',
        (
      tester,
    ) async {
      var spec = const OverlaySpec();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: SectionMessagesPanel(
                  overlaySpec: spec,
                  onOverlayChanged: (next) => setState(() => spec = next),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('Start / First Part Message (Part 1)'), findsOneWidget);
      expect(
        find.text('Parts 1 \u279C Second-Last Message'),
        findsOneWidget,
      );
      expect(find.text('Final / Last Part Message'), findsOneWidget);

      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();

      expect(spec.firstPartMessageEnabled, isTrue);
      expect(
        find.text('Middle Parts (2 \u279C Second-Last) Message'),
        findsOneWidget,
      );

      await tester.tap(find.text('Part 1 \u2022 Story Begins'));
      await tester.pumpAndSettle();
      expect(spec.firstPartMessage, equals('Part 1 \u2022 Story Begins'));

      await tester.tap(find.byType(Switch).last);
      await tester.pumpAndSettle();
      expect(spec.lastPartMessageEnabled, isTrue);
      expect(spec.lastPartMessage, equals('The End'));
    });

    testWidgets(
        'OverlaySettingsCard preserves Label Template text field cleanly', (
      tester,
    ) async {
      var spec = const OverlaySpec(
        partLabelMode: PartLabelMode.always,
        template: 'Part {n}/{total}',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: OverlaySettingsCard(
                  overlaySpec: spec,
                  onOverlayChanged: (next) => setState(() => spec = next),
                ),
              ),
            ),
          ),
        ),
      );

      final templateField = find.widgetWithText(TextField, 'Label Template');
      expect(templateField, findsOneWidget);
      await tester.enterText(templateField, 'Clip {n} of {total}');
      await tester.pump();
      expect(spec.template, equals('Clip {n} of {total}'));
    });
  });
}
