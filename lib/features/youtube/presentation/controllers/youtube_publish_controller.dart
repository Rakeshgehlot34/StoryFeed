import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/database/app_database.dart';
import '../../../output/domain/models/exported_clip.dart';
import '../../../processing/domain/export_job_controller.dart';
import '../../data/youtube_batch_coordinator.dart';
import '../../data/youtube_clip_source_loader.dart';
import '../../data/youtube_credentials_store.dart';
import '../../data/youtube_oauth_service.dart';
import '../../data/youtube_queue_persistence.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_publish_runner.dart';
import 'youtube_publish_setup_runner.dart';
import 'youtube_publish_state.dart';

final youtubePublishControllerProvider =
    NotifierProvider<YouTubePublishController, YouTubePublishState>(
  YouTubePublishController.new,
);

/// State manager for YouTube OAuth, multi-key Gemini AI SEO, local folder/video
/// loading, scheduling cadence, and fault-tolerant sequential uploads.
class YouTubePublishController extends Notifier<YouTubePublishState> {
  final _store = const YouTubeCredentialsStore();
  final _sourceLoader = const YouTubeClipSourceLoader();
  late final _oauth = YouTubeOAuthService(store: _store);
  bool _disposed = false;

  YouTubeQueuePersistence get _persistence =>
      YouTubePublishSetupRunner.buildPersistence(
        () => ref.read(appDatabaseProvider),
      );

  @override
  YouTubePublishState build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    final start = DateTime.now()
        .add(const Duration(hours: 1))
        .copyWith(minute: 0, second: 0, millisecond: 0);
    unawaited(_hydrateCredentials());
    return YouTubePublishState(
      cadence: ScheduleCadenceConfig(startLocal: start),
    );
  }

  YouTubeBatchCoordinator get _coordinator =>
      YouTubePublishRunner.buildCoordinator(
        oauth: _oauth,
        videoProcessor: ref.read(videoProcessorProvider),
      );

  Future<void> _hydrateCredentials() async {
    final next = await YouTubePublishSetupRunner.hydrateCredentials(
      store: _store,
      readState: () => state,
    );
    if (!_disposed) state = next;
  }

  Future<void> loadClipsQueue(
    List<ExportedClip> clips, {
    String? seriesBaseName,
  }) async {
    final next = await YouTubePublishRunner.prepareQueue(
      persistence: _persistence,
      videoProcessor: ref.read(videoProcessorProvider),
      state: state,
      clips: clips,
      seriesBaseName: seriesBaseName,
      onDimensionsProbed: (u) {
        if (!_disposed) state = state.copyWith(items: u);
      },
    );
    if (!_disposed) state = next;
  }

  Future<void> pickFolderToPublish() => _loadFromPicker(
        _sourceLoader.pickFolderAndLoadClips,
        'No video clips found in the selected folder.',
      );

  Future<void> pickMultipleVideosToPublish() => _loadFromPicker(
        _sourceLoader.pickMultipleVideos,
        'No videos were selected.',
      );

  Future<void> loadDeviceFolderToPublish(DeviceVideoFolderSummary f) =>
      _loadFromPicker(
        () => _sourceLoader.loadFromFolderOrUri(
          f.pathOrRelPath,
          folderTitle: f.displayName,
        ),
        'No playable clips found in ${f.displayName}.',
      );

  Future<List<DeviceVideoFolderSummary>> listDeviceFolders() =>
      _sourceLoader.listDeviceFolders();

  void clearQueue() => state = state.copyWith(
        items: const [],
        loadedSourceTitle: '',
        statusBanner: () => 'Cleared upload queue.',
      );

  Future<void> _loadFromPicker(
    Future<({List<ExportedClip> clips, String folderTitle})?> Function() loader,
    String emptyMessage,
  ) async {
    state = state.copyWith(isLoadingSource: true, statusBanner: () => null);
    state = await YouTubePublishRunner.loadSourceClips(
      persistence: _persistence,
      videoProcessor: ref.read(videoProcessorProvider),
      state: state,
      loader: loader,
      emptyMessage: emptyMessage,
      onDimensionsProbed: (u) => state = state.copyWith(items: u),
    );
  }

  Future<void> saveOAuthClientId(String clientId) async =>
      state = await YouTubePublishSetupRunner.saveClientId(
        store: _store,
        state: state,
        clientId: clientId,
      );

  Future<void> saveAiSettings(YouTubeAiSettings settings) async =>
      state = await YouTubePublishSetupRunner.saveAiSettings(
        store: _store,
        state: state,
        settings: settings,
      );

  Future<void> testAiConnection(YouTubeAiSettings settings) async {
    state = state.copyWith(isTestingAi: true, aiTestResult: () => null);
    state = await YouTubePublishSetupRunner.testAiConnection(
      coordinator: _coordinator,
      store: _store,
      state: state,
      settings: settings,
    );
  }

  Future<void> resetGeminiKeyStates() async =>
      state = await YouTubePublishSetupRunner.resetGeminiKeys(
        store: _store,
        state: state,
      );

  Future<void> _onKeyStatesUpdated(
    Map<String, GeminiKeyState> nextStates,
  ) async {
    await _store.saveGeminiKeyStates(nextStates);
    state = state.copyWith(
      aiSettings: state.aiSettings.copyWith(geminiKeyStates: nextStates),
    );
  }

  Future<void> connectChannel(String clientId) async {
    state = state.copyWith(isConnecting: true, statusBanner: () => null);
    state = await YouTubePublishSetupRunner.connectChannel(
      store: _store,
      oauth: _oauth,
      state: state,
      clientId: clientId,
    );
  }

  Future<void> disconnectChannel() async =>
      state = await YouTubePublishSetupRunner.disconnectChannel(
        store: _store,
        state: state,
      );

  void updateCadence(ScheduleCadenceConfig next) => _reschedule(next: next);

  void recalculateSchedule() => _reschedule(persist: true);

  void _reschedule({ScheduleCadenceConfig? next, bool persist = false}) {
    final base = next != null ? state.copyWith(cadence: next) : state;
    state = YouTubePublishRunner.applySchedule(
      persistence: _persistence,
      state: base,
    );
    if (persist) unawaited(_saveCheckpoint());
  }

  void _setItemsAndSave(List<YouTubePublishItem> items) {
    state = state.copyWith(items: items);
    unawaited(_saveCheckpoint());
  }

  void toggleSelection(int partIndex, bool selected) => _setItemsAndSave(
        _persistence.setItemSelected(state.items, partIndex, selected),
      );

  void selectPendingOnly() =>
      _setItemsAndSave(_persistence.selectRemainingPending(state.items));

  void updateItemMetadata(int partIndex, YouTubeItemPatch patch) =>
      _setItemsAndSave(
        _persistence.applyPatchToItems(
          items: state.items,
          partIndex: partIndex,
          patch: patch,
          cadence: state.cadence,
          playlistUrl: state.playlistUrl,
        ),
      );

  Future<YouTubeMetadataResult?> regenerateSingleItemAi(
    int partIndex, {
    YouTubeVideoFormat? overrideFormat,
  }) =>
      YouTubePublishSetupRunner.regenerateSingleItemAi(
        coordinator: _coordinator,
        state: state,
        partIndex: partIndex,
        overrideFormat: overrideFormat,
        onKeyStatesUpdated: (next) => unawaited(_onKeyStatesUpdated(next)),
      );

  Future<String?> extractAutoThumbnailForItem(int partIndex) async {
    final res = await YouTubePublishRunner.extractThumbnail(
      coordinator: _coordinator,
      items: state.items,
      partIndex: partIndex,
    );
    if (res.errorBanner != null) {
      state = state.copyWith(statusBanner: () => res.errorBanner);
    }
    return res.path;
  }

  Future<void> generateAllAiMetadata({bool forceRegenerate = false}) async {
    if (state.items.isEmpty || state.isGeneratingAi) return;
    state = state.copyWith(isGeneratingAi: true, statusBanner: () => null);
    state = await YouTubePublishRunner.runAiBatch(
      coordinator: _coordinator,
      readState: () => state,
      forceRegenerate: forceRegenerate,
      onItemUpdated: (idx, next) async {
        _replaceItemAt(idx, next);
        await YouTubePublishSetupRunner.persistAiItem(
          _persistence,
          state,
          next,
        );
      },
      onKeyStatesUpdated: _onKeyStatesUpdated,
      saveCheckpoint: _saveCheckpoint,
    );
  }

  void pauseUploadQueue() {
    if (!state.isUploading) return;
    state = state.copyWith(
      pauseRequested: true,
      statusBanner: () => 'Pausing after current chunk...',
    );
  }

  Future<void> resumeUploadQueue() =>
      startUploadQueue(startFromListIndex: state.pausedListIndex ?? 0);

  Future<void> startUploadQueue({int startFromListIndex = 0}) =>
      YouTubePublishSetupRunner.executeUploadQueue(
        coordinator: _coordinator,
        persistence: _persistence,
        readState: () => state,
        writeState: (s) => state = s,
        startFromListIndex: startFromListIndex,
      );

  Future<void> retryFailedPart(int failedPartIndex) async {
    final idx = state.items.indexWhere((e) => e.partIndex == failedPartIndex);
    if (idx >= 0) await startUploadQueue(startFromListIndex: idx);
  }

  Future<void> skipFailedPartAndContinue(int failedPartIndex) =>
      YouTubePublishSetupRunner.executeSkipFailedPart(
        coordinator: _coordinator,
        persistence: _persistence,
        readState: () => state,
        writeState: (s) => state = s,
        failedPartIndex: failedPartIndex,
      );

  void _replaceItemAt(int idx, YouTubePublishItem next) => state =
      state.copyWith(items: _persistence.replaceAt(state.items, idx, next));

  Future<void> _saveCheckpoint() =>
      YouTubePublishSetupRunner.saveStateCheckpoint(_persistence, state);
}
