import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/error_mapper.dart';
import '../../../output/domain/models/exported_clip.dart';
import '../../../processing/domain/export_job_controller.dart';
import '../../data/gemini_metadata_service.dart';
import '../../data/youtube_batch_coordinator.dart';
import '../../data/youtube_credentials_store.dart';
import '../../data/youtube_oauth_service.dart';
import '../../data/youtube_queue_persistence.dart';
import '../../data/youtube_upload_service.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_metadata_normalizer.dart';
import '../../domain/youtube_schedule_calculator.dart';
import 'youtube_publish_state.dart';

export 'youtube_publish_state.dart';

final youtubePublishControllerProvider =
    NotifierProvider<YouTubePublishController, YouTubePublishState>(
  YouTubePublishController.new,
);

/// Persistent Riverpod owner coordinating AI metadata generation and one-by-one YouTube uploads.
class YouTubePublishController extends Notifier<YouTubePublishState> {
  final YouTubeCredentialsStore _store = const YouTubeCredentialsStore();
  final YouTubeQueuePersistence _persistence = const YouTubeQueuePersistence();
  late final YouTubeOAuthService _oauth = YouTubeOAuthService(store: _store);

  @override
  YouTubePublishState build() {
    final nextHour = DateTime.now().add(const Duration(hours: 1));
    _hydrateCredentials();
    return YouTubePublishState(
      cadence: ScheduleCadenceConfig(
        startLocal: DateTime(
          nextHour.year,
          nextHour.month,
          nextHour.day,
          nextHour.hour,
        ),
      ),
    );
  }

  YouTubeBatchCoordinator _coordinator() => YouTubeBatchCoordinator(
        geminiService: GeminiMetadataService(
          videoProcessor: ref.read(videoProcessorProvider),
        ),
        oauthService: _oauth,
        uploadService: const YouTubeUploadService(),
      );

  Future<void> _hydrateCredentials() async {
    final geminiKey = await _store.getGeminiApiKey();
    final clientId = await _store.getClientId();
    final tokens = await _store.readTokens();
    state = state.copyWith(
      geminiApiKey: geminiKey,
      clientId: clientId,
      channelInfo: () => tokens?.toChannelInfo(),
    );
  }

  Future<void> loadClipsQueue(
    List<ExportedClip> clips,
    String seriesBaseName,
  ) async {
    final seriesClean = seriesBaseName.replaceAll(RegExp(r'[_-]+'), ' ').trim();
    final seriesLabel = seriesClean.isEmpty ? 'ShortsSeries' : seriesClean;

    final initialBuilt = _persistence.buildFallbackItems(
      clips: clips,
      seriesLabel: seriesLabel,
      cadence: state.cadence,
      playlistUrl: state.playlistUrl,
    );

    state = state.copyWith(
      cadence: state.cadence.copyWith(seriesTitle: seriesLabel),
      items: initialBuilt,
      failedPartIndex: () => null,
      lastErrorMessage: () => null,
    );
    _applyScheduleInMemory();

    final savedByClip = await _persistence.loadSavedByClipName();
    if (savedByClip.isNotEmpty) {
      state = state.copyWith(
        items: state.items
            .map((item) => savedByClip[item.clipName] ?? item)
            .toList(),
      );
      _applyScheduleInMemory();
    }
    await _saveCheckpoint();
  }

  Future<void> saveCredentials({
    required String clientId,
    required String geminiApiKey,
  }) async {
    await _store.saveClientId(clientId);
    await _store.saveGeminiApiKey(geminiApiKey);
    state = state.copyWith(
      clientId: clientId.trim(),
      geminiApiKey: geminiApiKey.trim(),
      statusBanner: () => 'API credentials saved securely on device.',
    );
  }

  Future<void> connectChannel(String clientId) async {
    state = state.copyWith(isConnecting: true, lastErrorMessage: () => null);
    try {
      final tokenRec = await _oauth.connectChannel(clientId: clientId);
      state = state.copyWith(
        isConnecting: false,
        clientId: clientId.trim(),
        channelInfo: () => tokenRec.toChannelInfo(),
        statusBanner: () => 'Connected to ${tokenRec.channelTitle}.',
      );
    } catch (e) {
      state = state.copyWith(
        isConnecting: false,
        lastErrorMessage: () => ErrorMapper.mapToUserMessage(e),
      );
    }
  }

  Future<void> disconnectChannel() async {
    await _store.clearTokens();
    state = state.copyWith(
      channelInfo: () => null,
      statusBanner: () => 'Disconnected YouTube channel.',
    );
  }

  void updateCadence(ScheduleCadenceConfig next) {
    state = state.copyWith(cadence: next);
    recalculateSchedule();
  }

  void recalculateSchedule() {
    _applyScheduleInMemory();
    _saveCheckpoint();
  }

  void _applyScheduleInMemory() {
    final pendingPositions = [
      for (int i = 0; i < state.items.length; i++)
        if (state.items[i].status != YouTubeItemStatus.published) i,
    ];
    final slots = YouTubeScheduleCalculator.computeTimestamps(
      count: pendingPositions.length,
      config: state.cadence,
    );
    final updated = List<YouTubePublishItem>.from(state.items);
    for (int pos = 0; pos < pendingPositions.length; pos++) {
      final idx = pendingPositions[pos];
      final slot = slots[pos];
      updated[idx] = updated[idx].copyWith(
        publishAtUtc: slot.isEmpty ? null : slot,
        clearPublishAt: slot.isEmpty,
      );
    }
    state = state.copyWith(items: updated);
  }

  void toggleSelection(int partIndex, bool selected) {
    state = state.copyWith(
      items: state.items
          .map(
            (it) => it.partIndex == partIndex
                ? it.copyWith(selected: selected)
                : it,
          )
          .toList(),
    );
    _saveCheckpoint();
  }

  void selectPendingOnly() {
    state = state.copyWith(
      items: state.items
          .map(
            (it) => it.copyWith(
              selected: it.status != YouTubeItemStatus.published,
            ),
          )
          .toList(),
    );
  }

  void updateItemMetadata({
    required int partIndex,
    required String title,
    required String description,
    required List<String> tags,
    required String categoryId,
    String? publishAtUtc,
  }) {
    final norm = YouTubeMetadataNormalizer.normalize(
      rawTitle: title,
      rawDescription: description,
      rawTags: tags,
      categoryId: categoryId,
      seriesTitle: state.cadence.seriesTitle,
      partIndex: partIndex,
      totalParts: state.items.length,
      playlistUrl: state.playlistUrl,
      source: 'edited',
    );
    state = state.copyWith(
      items: state.items.map((it) {
        if (it.partIndex != partIndex) return it;
        return it.copyWith(
          title: norm.title,
          description: norm.description,
          tags: norm.tags,
          categoryId: norm.categoryId,
          publishAtUtc: publishAtUtc,
          clearPublishAt: publishAtUtc == null || publishAtUtc.isEmpty,
        );
      }).toList(),
    );
    _saveCheckpoint();
  }

  Future<void> generateAllAiMetadata() async {
    if (state.isGeneratingAi || state.items.isEmpty) return;
    state = state.copyWith(isGeneratingAi: true, statusBanner: () => null);
    await _coordinator().generateBatch(
      items: state.items,
      geminiApiKey: state.geminiApiKey,
      cadence: state.cadence,
      playlistUrl: state.playlistUrl,
      onItemDone: (idx, next) async {
        _replaceItemAt(idx, next);
        state = state.copyWith(
          statusBanner: () =>
              'Generated AI SEO for Part ${next.partIndex} (${next.aiSource})...',
        );
      },
    );
    state = state.copyWith(
      isGeneratingAi: false,
      statusBanner: () => 'AI SEO metadata generated for selected clips.',
    );
    await _saveCheckpoint();
  }

  Future<void> startUploadQueue({int startFromListIndex = 0}) async {
    if (state.isUploading) return;
    state = state.copyWith(
      isUploading: true,
      failedPartIndex: () => null,
      lastErrorMessage: () => null,
      activeUploadProgress: 0.0,
    );

    final outcome = await _coordinator().uploadBatch(
      items: state.items,
      startIdx: startFromListIndex,
      cadence: state.cadence,
      initialPlaylistId: state.playlistId,
      initialPlaylistUrl: state.playlistUrl,
      onPlaylistReady: (pid, purl) =>
          state = state.copyWith(playlistId: pid, playlistUrl: purl),
      onItemUpdate: (idx, next) async {
        _replaceItemAt(idx, next);
        await _saveCheckpoint();
      },
      onUploadProgress: (partIdx, prog) => state = state.copyWith(
        activeUploadPartIndex: () => partIdx,
        activeUploadProgress: prog,
      ),
    );

    state = state.copyWith(
      isUploading: false,
      activeUploadPartIndex: () => null,
      activeUploadProgress: outcome.completedAll ? 1.0 : 0.0,
      failedPartIndex: () => outcome.failedPartIndex,
      lastErrorMessage: () => outcome.errorMessage,
      statusBanner: outcome.completedAll
          ? () => 'All selected Shorts uploaded & scheduled in YouTube Studio!'
          : null,
    );
  }

  Future<void> retryFailedPart(int failedPartIndex) async {
    final pos = state.items.indexWhere((it) => it.partIndex == failedPartIndex);
    if (pos >= 0) await startUploadQueue(startFromListIndex: pos);
  }

  Future<void> skipFailedPartAndContinue(int failedPartIndex) async {
    final pos = state.items.indexWhere((it) => it.partIndex == failedPartIndex);
    if (pos < 0) return;
    _replaceItemAt(
      pos,
      state.items[pos].copyWith(
        selected: false,
        status: YouTubeItemStatus.pending,
        clearError: true,
      ),
    );
    await _saveCheckpoint();
    if (pos + 1 < state.items.length) {
      await startUploadQueue(startFromListIndex: pos + 1);
    } else {
      state = state.copyWith(
        failedPartIndex: () => null,
        lastErrorMessage: () => null,
      );
    }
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
