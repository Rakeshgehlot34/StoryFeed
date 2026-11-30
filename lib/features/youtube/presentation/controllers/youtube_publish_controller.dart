import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/error_mapper.dart';
import '../../../output/domain/models/exported_clip.dart';
import '../../../processing/domain/export_job_controller.dart';
import '../../data/gemini_metadata_service.dart';
import '../../data/youtube_batch_coordinator.dart';
import '../../data/youtube_credentials_store.dart';
import '../../data/youtube_oauth_service.dart';
import '../../data/youtube_queue_persistence.dart';
import '../../data/youtube_thumbnail_service.dart';
import '../../data/youtube_upload_service.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_publish_runner.dart';
import 'youtube_publish_state.dart';

final youtubePublishControllerProvider =
    NotifierProvider<YouTubePublishController, YouTubePublishState>(
  YouTubePublishController.new,
);

/// State manager for YouTube OAuth, decoupled multi-provider AI SEO,
/// local time-of-day scheduling cadence, and fault-tolerant sequential uploads.
class YouTubePublishController extends Notifier<YouTubePublishState> {
  final _store = const YouTubeCredentialsStore();
  final _persistence = const YouTubeQueuePersistence();
  late final _oauth = YouTubeOAuthService(store: _store);

  @override
  YouTubePublishState build() {
    final start = DateTime.now()
        .add(const Duration(hours: 1))
        .copyWith(minute: 0, second: 0, millisecond: 0);
    unawaited(_hydrateCredentials());
    return YouTubePublishState(
      cadence: ScheduleCadenceConfig(startLocal: start),
    );
  }

  YouTubeBatchCoordinator get _coordinator => YouTubeBatchCoordinator(
        geminiService: GeminiMetadataService(
          videoProcessor: ref.read(videoProcessorProvider),
        ),
        oauthService: _oauth,
        uploadService: const YouTubeUploadService(),
        thumbnailService: YouTubeThumbnailService(
          videoProcessor: ref.read(videoProcessorProvider),
        ),
      );

  Future<void> _hydrateCredentials() async {
    final s = await _store.loadSnapshot();
    state = state.copyWith(
      geminiApiKey: s.geminiKey,
      clientId: s.clientId,
      channelInfo: () => s.channel,
      aiSettings: s.aiSettings,
    );
  }

  Future<void> loadClipsQueue(
    List<ExportedClip> clips, {
    String? seriesBaseName,
  }) async {
    final prep = await _persistence.prepareInitialQueue(
      clips: clips,
      cadence: state.cadence,
      playlistUrl: state.playlistUrl,
      seriesBaseName: seriesBaseName,
    );
    state = state.copyWith(
      cadence: state.cadence.copyWith(seriesTitle: prep.seriesTitle),
      items: prep.items,
      failedPartIndex: () => null,
      lastErrorMessage: () => null,
    );
    final proc = ref.read(videoProcessorProvider);
    unawaited(
      _persistence.probeMissingDimensions(prep.items, proc).then((updated) {
        if (updated.isNotEmpty) state = state.copyWith(items: updated);
      }),
    );
  }

  Future<void> saveOAuthClientId(String clientId) async {
    await _store.saveClientId(clientId);
    state = state.copyWith(
      clientId: clientId.trim(),
      statusBanner: () => 'YouTube OAuth Client ID saved locally.',
    );
  }

  Future<void> saveAiSettings(YouTubeAiSettings settings) async {
    await _store.saveAiSettings(settings);
    state = state.copyWith(
      aiSettings: settings,
      geminiApiKey: settings.provider == YouTubeAiProvider.gemini
          ? settings.apiKey
          : state.geminiApiKey,
      aiTestResult: () => null,
      statusBanner: () => 'Saved ${settings.provider.shortLabel} AI settings.',
    );
  }

  Future<void> testAiConnection(YouTubeAiSettings settings) async {
    state = state.copyWith(isTestingAi: true, aiTestResult: () => null);
    final res = await _coordinator.testAiConnection(settings);
    state = state.copyWith(
      isTestingAi: false,
      aiSettings: settings,
      aiTestResult: () => res,
    );
  }

  Future<void> connectChannel(String clientId) async {
    state = state.copyWith(isConnecting: true, statusBanner: () => null);
    state = await YouTubePublishRunner.connectChannel(
      store: _store,
      oauth: _oauth,
      state: state,
      clientId: clientId,
    );
  }

  Future<void> disconnectChannel() async {
    await _store.clearTokens();
    state = state.copyWith(
      channelInfo: () => null,
      statusBanner: () => 'Disconnected YouTube account.',
    );
  }

  void updateCadence(ScheduleCadenceConfig next) {
    state = state.copyWith(cadence: next);
    _applyScheduleInMemory();
  }

  void recalculateSchedule() {
    _applyScheduleInMemory();
    unawaited(_saveCheckpoint());
  }

  void _applyScheduleInMemory() {
    try {
      final scheduled = _persistence.applyScheduleToItems(
        items: state.items,
        cadence: state.cadence,
      );
      state = state.copyWith(items: scheduled);
    } on ArgumentError catch (e) {
      state = state.copyWith(statusBanner: () => e.message.toString());
    }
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
      _coordinator.generateSingleItem(
        items: state.items,
        partIndex: partIndex,
        geminiApiKey: state.geminiApiKey,
        aiSettings: state.aiSettings,
        cadence: state.cadence,
        playlistUrl: state.playlistUrl,
        overrideFormat: overrideFormat,
      );

  Future<String?> extractAutoThumbnailForItem(int partIndex) async {
    try {
      return await _coordinator.extractThumbnailForPart(state.items, partIndex);
    } catch (err) {
      state = state.copyWith(
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
      return null;
    }
  }

  Future<void> generateAllAiMetadata() async {
    if (state.items.isEmpty || state.isGeneratingAi) return;
    state = state.copyWith(isGeneratingAi: true, statusBanner: () => null);
    state = await YouTubePublishRunner.runAiBatch(
      coordinator: _coordinator,
      readState: () => state,
      onItemUpdated: (idx, next) async => _replaceItemAt(idx, next),
      saveCheckpoint: _saveCheckpoint,
    );
  }

  Future<void> startUploadQueue({int startFromListIndex = 0}) async {
    if (state.items.isEmpty || state.isUploading) return;
    state = state.copyWith(
      isUploading: true,
      failedPartIndex: () => null,
      lastErrorMessage: () => null,
      statusBanner: () => null,
    );
    state = await YouTubePublishRunner.runUploadBatch(
      coordinator: _coordinator,
      readState: () => state,
      startFromListIndex: startFromListIndex,
      onPlaylistReady: _onPlaylistReady,
      onItemUpdated: _onUploadItemUpdated,
      onUploadProgress: (pIdx, p) => state = state.copyWith(
        activeUploadPartIndex: () => pIdx,
        activeUploadProgress: p,
      ),
    );
  }

  Future<void> retryFailedPart(int failedPartIndex) async {
    final idx = state.items.indexWhere((e) => e.partIndex == failedPartIndex);
    if (idx >= 0) await startUploadQueue(startFromListIndex: idx);
  }

  Future<void> skipFailedPartAndContinue(int failedPartIndex) async {
    final idx = state.items.indexWhere((e) => e.partIndex == failedPartIndex);
    if (idx < 0) return;
    final cleared = state.items[idx].copyWith(
      selected: false,
      status: YouTubeItemStatus.pending,
    );
    await _onUploadItemUpdated(idx, cleared);
    if (idx + 1 < state.items.length) {
      await startUploadQueue(startFromListIndex: idx + 1);
    }
  }

  Future<void> _onPlaylistReady(String pid, String purl) async {
    state = state.copyWith(playlistId: pid, playlistUrl: purl);
    await _saveCheckpoint();
  }

  Future<void> _onUploadItemUpdated(int idx, YouTubePublishItem next) async {
    _replaceItemAt(idx, next);
    await _saveCheckpoint();
  }

  void _replaceItemAt(int idx, YouTubePublishItem next) =>
      state = state.copyWith(
        items: _persistence.replaceAt(state.items, idx, next),
      );

  Future<void> _saveCheckpoint() => _persistence.saveCheckpoint(
        seriesTitle: state.cadence.seriesTitle,
        playlistId: state.playlistId,
        playlistUrl: state.playlistUrl,
        items: state.items,
      );
}
