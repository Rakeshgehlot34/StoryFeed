import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorts_splitter/features/split_config/domain/models/trim_range.dart';
import 'package:shorts_splitter/features/split_config/presentation/controllers/split_config_controller.dart';
import 'package:shorts_splitter/features/video_picker/data/video_picker_repository.dart';

import '../../fakes/fake_video_processor.dart';

class _FakeImagePicker extends ImagePicker {
  final XFile? fileToReturn;
  _FakeImagePicker(this.fileToReturn);

  @override
  Future<XFile?> pickVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) async {
    return fileToReturn;
  }
}

class _NamedXFile extends XFile {
  final String _displayName;
  _NamedXFile(super.path, this._displayName);

  @override
  String get name => _displayName;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late FakeVideoProcessor fakeProcessor;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('video_picker_repo_test_');
    fakeProcessor = FakeVideoProcessor();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('VideoPickerRepository & prefix reset', () {
    test(
      'pickVideoFromGallery preserves dotted display name from picker XFile',
      () async {
        // 1. Cached numeric ID file where picker provides display name override
        final cachedFile = File('${tempDir.path}/1000045678.mp4');
        await cachedFile.writeAsString('dummy_video_bytes');

        final namedRepo = VideoPickerRepository(
          videoProcessor: fakeProcessor,
          imagePicker: _FakeImagePicker(
            _NamedXFile(cachedFile.path, 'Vacation.2026.5.1.HDR.mkv'),
          ),
        );

        final pickedNamed = await namedRepo.pickVideoFromGallery();
        expect(pickedNamed, isNotNull);
        expect(pickedNamed!.fileName, 'Vacation.2026.5.1.HDR.mkv');
        expect(pickedNamed.baseName, 'Vacation.2026.5.1.HDR');

        // 2. Direct disk file with multiple dots in title
        final diskFile = File('${tempDir.path}/Jailer.2.2026.5.1.mp4');
        await diskFile.writeAsString('dummy_video_bytes');

        final diskRepo = VideoPickerRepository(
          videoProcessor: fakeProcessor,
          imagePicker: _FakeImagePicker(XFile(diskFile.path)),
        );

        final pickedDisk = await diskRepo.pickVideoFromGallery();
        expect(pickedDisk, isNotNull);
        expect(pickedDisk!.fileName, 'Jailer.2.2026.5.1.mp4');
        expect(pickedDisk.baseName, 'Jailer.2.2026.5.1');
      },
    );

    test(
      'SplitConfigController.resetForNewVideo clears stale customBaseName and trimRange',
      () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final controller = container.read(
          splitConfigControllerProvider.notifier,
        );
        controller.setCustomBaseName('FirstVideoPrefix');
        controller.setTrimRange(
          const TrimRange(startSeconds: 5.0, endSeconds: 45.0),
        );

        expect(
          container.read(splitConfigControllerProvider).customBaseName,
          'FirstVideoPrefix',
        );
        expect(
          container.read(splitConfigControllerProvider).trimRange,
          isNotNull,
        );

        controller.resetForNewVideo();

        final updated = container.read(splitConfigControllerProvider);
        expect(updated.customBaseName, isNull);
        expect(updated.trimRange, isNull);
      },
    );
  });
}
