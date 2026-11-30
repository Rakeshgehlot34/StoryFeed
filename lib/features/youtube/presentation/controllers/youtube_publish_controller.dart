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
import 'youtube_publish_state.dart';

final youtubePublishControllerProvider =
    NotifierProvider<YouTubePublishController, YouTubePublishState>(
  YouTubePublishController.new,
);

/// State manager for OAuth, Gemini SEO generation, Studio defaults, thumbnails,
/// scheduling cadence, and fault-tolerant resumable one-by-one uploads.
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
    final snap = await _store.loadSnapshot();
    state = state.copyWith(
      geminiApiKey: snap.geminiKey,
      clientId: snap.clientId,
      channelInfo: () => snap.channel,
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
    unawaited(
      _persistence
          .probeMissingDimensions(prep.items, ref.read(videoProcessorProvider))
          .then((updated) {
        if (updated.isNotEmpty) {
          state = state.copyWith(items: updated);
        }
      }),
    );
  }

  Future<void> saveCredentials({
    required String clientId,
    required String geminiKey,
  }) async {
    await _store.saveAll(clientId: clientId, geminiKey: geminiKey);
    state = state.copyWith(
      clientId: clientId.trim(),
      geminiApiKey: geminiKey.trim(),
      statusBanner: () => 'API credentials saved securely on device.',
    );
  }

  Future<void> connectChannel(String clientId) async {
    await _store.saveClientId(clientId);
    state = state.copyWith(isConnecting: true, statusBanner: () => null);
    try {
      final rec = await _oauth.connectChannel(clientId: clientId);
      state = state.copyWith(
        clientId: clientId.trim(),
        isConnecting: false,
        channelInfo: () => rec.toChannelInfo(),
        statusBanner: () => 'Connected channel: ${rec.channelTitle}',
      );
    } catch (err) {
      state = state.copyWith(
        isConnecting: false,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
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
    state = state.copyWith(
      items: _persistence.applyScheduleToItems(
        items: state.items,
        cadence: state.cadence,
      ),
    );
  }

  void _setItemsAndSave(List<YouTubePublishItem> items) {
    state = state.copyWith(items: items);
    unawaited(_saveCheckpoint());
  }

  void toggleSelection(int partIndex, bool selected) => _setItemsAndSave([
        for (final it in state.items)
          it.partIndex == partIndex ? it.copyWith(selected: selected) : it,
      ]);

  void selectPendingOnly() => _setItemsAndSave([
        for (final it in state.items)
          it.copyWith(selected: it.status != YouTubeItemStatus.published),
      ]);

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
        cadence: state.cadence,
        playlistUrl: state.playlistUrl,
        overrideFormat: overrideFormat,
      );

  Future<String?> extractAutoThumbnailForItem(int partIndex) async {
    try {
      return await _coordinator.extractThumbnailForPart(state.items, partIndex);
    } catch (err) {
      state =
          state.copyWith(statusBanner: () => ErrorMapper.mapToUserMessage(err));
      return null;
    }
  }

  Future<void> generateAllAiMetadata() async {
    if (state.items.isEmpty || state.isGeneratingAi) return;
    state = state.copyWith(isGeneratingAi: true, statusBanner: () => null);
    try {
      await _coordinator.generateBatch(
        items: state.items,
        geminiApiKey: state.geminiApiKey,
        cadence: state.cadence,
        playlistUrl: state.playlistUrl,
        onItemUpdated: (idx, next) async => _replaceItemAt(idx, next),
      );
      await _saveCheckpoint();
      state = state.copyWith(
        isGeneratingAi: false,
        statusBanner: () => 'AI YouTube Studio SEO metadata generated!',
      );
    } catch (err) {
      state = state.copyWith(
        isGeneratingAi: false,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
  }

  Future<void> startUploadQueue({int startFromListIndex = 0}) async {
    if (state.items.isEmpty || state.isUploading) return;
    state = state.copyWith(
      isUploading: true,
      failedPartIndex: () => null,
      lastErrorMessage: () => null,
      statusBanner: () => null,
    );
    try {
      final res = await _coordinator.publishBatch(
        items: state.items,
        cadence: state.cadence,
        playlistId: state.playlistId,
        playlistUrl: state.playlistUrl,
        startFromPos: startFromListIndex,
        onPlaylistReady: (pid, purl) async {
          state = state.copyWith(playlistId: pid, playlistUrl: purl);
          await _saveCheckpoint();
        },
        onItemUpdated: _replaceAndSave,
        onUploadProgress: (partIdx, p) => state = state.copyWith(
          activeUploadPartIndex: () => partIdx,
          activeUploadProgress: p,
        ),
      );
      state = state.copyWith(
        isUploading: false,
        activeUploadPartIndex: () => null,
        activeUploadProgress: res.completedAll ? 1.0 : 0.0,
        failedPartIndex: () => res.failedPartIndex,
        lastErrorMessage: () => res.errorMessage,
        statusBanner: res.completedAll
            ? () => 'All selected clips uploaded to YouTube Studio!'
            : null,
      );
    } catch (err) {
      state = state.copyWith(
        isUploading: false,
        activeUploadPartIndex: () => null,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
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
    await _replaceAndSave(idx, cleared);
    if (idx + 1 < state.items.length) {
      await startUploadQueue(startFromListIndex: idx + 1);
    }
  }

  Future<void> _replaceAndSave(int idx, YouTubePublishItem next) async {
    _replaceItemAt(idx, next);
    await _saveCheckpoint();
  }

  void _replaceItemAt(int idx, YouTubePublishItem next) {
    final copy = List<YouTubePublishItem>.from(state.items);
    copy[idx] = next;
    state = state.copyWith(items: copy);
  }

  Future<void> _saveCheckpoint() => _persistence.saveCheckpoint(
        seriesTitle: state.cadence.seriesTitle,
        playlistId: state.playlistId,
        playlistUrl: state.playlistUrl,
        items: state.items,
      );
}
