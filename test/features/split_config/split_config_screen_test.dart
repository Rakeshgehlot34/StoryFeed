import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorts_splitter/app/constants.dart';
import 'package:shorts_splitter/features/output/presentation/controllers/output_controller.dart';
import 'package:shorts_splitter/features/split_config/domain/models/split_config.dart';
import 'package:shorts_splitter/features/split_config/presentation/controllers/split_config_controller.dart';
import 'package:shorts_splitter/features/split_config/presentation/screens/split_config_screen.dart';
import 'package:shorts_splitter/features/video_picker/domain/models/picked_video.dart';
import 'package:shorts_splitter/features/video_picker/presentation/controllers/video_picker_controller.dart';

class _FakeVideoPickerController extends VideoPickerController {
  final PickedVideo _video;
  _FakeVideoPickerController(this._video);

  @override
  Future<PickedVideo?> build() async => _video;
}

class _FakeOutputDirectoryNotifier extends OutputDirectoryNotifier {
  final String _dir;
  _FakeOutputDirectoryNotifier(this._dir);

  @override
  Future<String> build() async => _dir;
}

void main() {
  test(
    'SplitConfig defaults to precise single-step mode and ignores legacy fast pref',
    () async {
      const defaultConfig = SplitConfig();
      expect(defaultConfig.mode, equals(SplitMode.precise));

      SharedPreferences.setMockInitialValues({
        AppConstants.prefKeyPreferredMode: 'fast',
      });

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // Allow async _loadPersistedPreferences() to complete.
      container.read(splitConfigControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final loadedConfig = container.read(splitConfigControllerProvider);
      expect(loadedConfig.mode, equals(SplitMode.precise));
    },
  );

  testWidgets(
    'SplitConfigScreen hides Processing Mode selector and shows unified direct steps',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});

      const testVideo = PickedVideo(
        path: '/test/sample.mp4',
        fileName: 'sample.mp4',
        baseName: 'sample',
        sizeInBytes: 1024 * 1024 * 12,
        duration: Duration(seconds: 90),
        width: 1920,
        height: 1080,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            videoPickerControllerProvider.overrideWith(
              () => _FakeVideoPickerController(testVideo),
            ),
            outputDirectoryProvider.overrideWith(
              () => _FakeOutputDirectoryNotifier('/test/output'),
            ),
          ],
          child: const MaterialApp(home: SplitConfigScreen()),
        ),
      );

      await tester.pumpAndSettle();

      // Ensure old section "6. Processing Mode" is completely removed
      expect(find.text('6. Processing Mode'), findsNothing);
      expect(find.textContaining('Processing Mode'), findsNothing);
      expect(find.text('Fast (Stream Copy)'), findsNothing);

      // Scroll down vertically to verify renumbered sections 6 & 7
      final verticalScrollable = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('7. Output Destination'),
        400,
        scrollable: verticalScrollable,
      );
      expect(find.text('6. Clip Naming & Prefix'), findsOneWidget);
      expect(find.text('7. Output Destination'), findsOneWidget);
    },
  );
}
