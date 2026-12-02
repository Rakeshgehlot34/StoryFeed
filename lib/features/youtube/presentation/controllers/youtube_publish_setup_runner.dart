import '../../../../core/database/app_database.dart';
import '../../../../core/errors/error_mapper.dart';
import '../../data/youtube_batch_coordinator.dart';
import '../../data/youtube_credentials_store.dart';
import '../../data/youtube_oauth_service.dart';
import '../../data/youtube_queue_persistence.dart';
import '../../data/youtube_seo_cache_repository.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_publish_runner.dart';
import 'youtube_publish_state.dart';

/// Encapsulates async OAuth and multi-key AI setup/testing transitions for
/// [YouTubePublishController].
class YouTubePublishSetupRunner {
  const YouTubePublishSetupRunner._();

  static Future<YouTubePublishState> hydrateCredentials({
    required YouTubeCredentialsStore store,
    required YouTubePublishState Function() readState,
  }) async {
    final s = await store.loadSnapshot();
    return readState().copyWith(
      geminiApiKey: s.geminiKey,
      clientId: s.clientId,
      channelInfo: () => s.channel,
      aiSettings: s.aiSettings,
    );
  }

  static Future<YouTubePublishState> saveAiSettings({
    required YouTubeCredentialsStore store,
    required YouTubePublishState state,
    required YouTubeAiSettings settings,
  }) async {
    await store.saveAiSettings(settings);
    return state.copyWith(
      aiSettings: settings,
      geminiApiKey: settings.provider == YouTubeAiProvider.gemini
          ? settings.effectivePrimaryKey
          : state.geminiApiKey,
      aiTestResult: () => null,
      statusBanner: () => settings.provider == YouTubeAiProvider.gemini
          ? 'Saved ${settings.configuredKeys.length} Gemini key(s).'
          : 'Saved ${settings.provider.shortLabel} AI settings.',
    );
  }

  static Future<YouTubePublishState> testAiConnection({
    required YouTubeBatchCoordinator coordinator,
    required YouTubeCredentialsStore store,
    required YouTubePublishState state,
    required YouTubeAiSettings settings,
  }) async {
    final res = await coordinator.testAiConnectionPool(settings);
    final nextSettings = settings.provider == YouTubeAiProvider.gemini &&
            res.keyStates.isNotEmpty
        ? settings.copyWith(geminiKeyStates: res.keyStates)
        : settings;
    await store.saveAiSettings(nextSettings);
    return state.copyWith(
      isTestingAi: false,
      aiSettings: nextSettings,
      geminiApiKey: nextSettings.provider == YouTubeAiProvider.gemini
          ? nextSettings.effectivePrimaryKey
          : state.geminiApiKey,
      aiTestResult: () => (ok: res.ok, message: res.message),
    );
  }

  static Future<YouTubePublishState> resetGeminiKeys({
    required YouTubeCredentialsStore store,
    required YouTubePublishState state,
  }) async {
    await store.resetGeminiKeyStates();
    return state.copyWith(
      aiSettings: state.aiSettings.copyWith(geminiKeyStates: const {}),
      aiTestResult: () => null,
      statusBanner: () => 'All Gemini API keys reset to Ready.',
    );
  }

  static Future<YouTubePublishState> saveClientId({
    required YouTubeCredentialsStore store,
    required YouTubePublishState state,
    required String clientId,
  }) async {
    await store.saveClientId(clientId);
    return state.copyWith(
      clientId: clientId.trim(),
      statusBanner: () => 'YouTube OAuth Client ID saved locally.',
    );
  }

  static Future<YouTubePublishState> disconnectChannel({
    required YouTubeCredentialsStore store,
    required YouTubePublishState state,
  }) async {
    await store.clearTokens();
    return state.copyWith(
      channelInfo: () => null,
      statusBanner: () => 'Disconnected YouTube account.',
    );
  }

  static Future<YouTubePublishState> connectChannel({
    required YouTubeCredentialsStore store,
    required YouTubeOAuthService oauth,
    required YouTubePublishState state,
    required String clientId,
  }) async {
    await store.saveClientId(clientId);
    try {
      final rec = await oauth.connectChannel(clientId: clientId);
      return state.copyWith(
        clientId: clientId.trim(),
        isConnecting: false,
        channelInfo: () => rec.toChannelInfo(),
        statusBanner: () => 'Connected channel: ${rec.channelTitle}',
      );
    } catch (err) {
      return state.copyWith(
        isConnecting: false,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
  }

  /// Builds [YouTubeQueuePersistence] backed by SQLite cache when available.
  static YouTubeQueuePersistence buildPersistence(
    AppDatabase? Function() readDb,
  ) {
    AppDatabase? db;
    try {
      db = readDb();
    } catch (_) {}
    return YouTubeQueuePersistence(
      seoCacheRepo: YouTubeSeoCacheRepository(database: db),
    );
  }

  /// Generates AI SEO for a single queue item using the active key pool.
  static Future<YouTubeMetadataResult?> regenerateSingleItemAi({
    required YouTubeBatchCoordinator coordinator,
    required YouTubePublishState state,
    required int partIndex,
    YouTubeVideoFormat? overrideFormat,
    required void Function(Map<String, GeminiKeyState>) onKeyStatesUpdated,
  }) =>
      coordinator.generateSingleItem(
        items: state.items,
        partIndex: partIndex,
        geminiApiKey: state.geminiApiKey,
        aiSettings: state.aiSettings,
        cadence: state.cadence,
        playlistUrl: state.playlistUrl,
        overrideFormat: overrideFormat,
        onKeyStatesUpdated: onKeyStatesUpdated,
      );

  /// Persists a single generated AI SEO item into SQLite cache.
  static Future<void> persistAiItem(
    YouTubeQueuePersistence persistence,
    YouTubePublishState state,
    YouTubePublishItem next,
  ) =>
      persistence.seoCacheRepo.upsertItems(
        [next],
        channelId: state.channelInfo?.channelId ?? '',
        sourceKey: state.loadedSourceTitle,
      );

  /// Persists the active publish queue snapshot and cached AI SEO metadata.
  static Future<void> saveStateCheckpoint(
    YouTubeQueuePersistence persistence,
    YouTubePublishState state,
  ) =>
      persistence.saveCheckpoint(
        seriesTitle: state.cadence.seriesTitle,
        playlistId: state.playlistId,
        playlistUrl: state.playlistUrl,
        items: state.items,
        channelId: state.channelInfo?.channelId ?? '',
        sourceKey: state.loadedSourceTitle,
      );

  /// Executes sequential batch uploads with checkpointing and pause support.
  static Future<void> executeUploadQueue({
    required YouTubeBatchCoordinator coordinator,
    required YouTubeQueuePersistence persistence,
    required YouTubePublishState Function() readState,
    required void Function(YouTubePublishState) writeState,
    required int startFromListIndex,
  }) async {
    final current = readState();
    if (current.items.isEmpty || current.isUploading) return;
    final hasPending = current.items.skip(startFromListIndex).any(
          (it) =>
              it.selected &&
              it.status != YouTubeItemStatus.published &&
              it.status != YouTubeItemStatus.uploading &&
              it.videoId.isEmpty,
        );
    if (!hasPending) {
      writeState(
        current.copyWith(
          isPaused: false,
          statusBanner: () => 'All selected clips are already uploaded.',
        ),
      );
      return;
    }
    writeState(
      current.copyWith(
        isUploading: true,
        isPaused: false,
        pauseRequested: false,
        failedPartIndex: () => null,
        lastErrorMessage: () => null,
        statusBanner: () => null,
      ),
    );
    final next = await YouTubePublishRunner.runUploadBatch(
      coordinator: coordinator,
      readState: readState,
      startFromListIndex: startFromListIndex,
      onPlaylistReady: (pid, purl) async {
        final s = readState().copyWith(playlistId: pid, playlistUrl: purl);
        writeState(s);
        await saveStateCheckpoint(persistence, s);
      },
      onItemUpdated: (idx, item) async {
        final cur = readState();
        final s =
            cur.copyWith(items: persistence.replaceAt(cur.items, idx, item));
        writeState(s);
        await saveStateCheckpoint(persistence, s);
      },
      onUploadProgress: (pIdx, p) => writeState(
        readState().copyWith(
          activeUploadPartIndex: () => pIdx,
          activeUploadProgress: p,
        ),
      ),
    );
    writeState(next);
  }

  /// Marks a failed item skipped and resumes the remaining upload queue.
  static Future<void> executeSkipFailedPart({
    required YouTubeBatchCoordinator coordinator,
    required YouTubeQueuePersistence persistence,
    required YouTubePublishState Function() readState,
    required void Function(YouTubePublishState) writeState,
    required int failedPartIndex,
  }) async {
    final current = readState();
    if (current.isUploading) return;
    await YouTubePublishRunner.skipFailedPart(
      state: current,
      failedPartIndex: failedPartIndex,
      onItemUpdated: (idx, item) async {
        final cur = readState();
        final s =
            cur.copyWith(items: persistence.replaceAt(cur.items, idx, item));
        writeState(s);
        await saveStateCheckpoint(persistence, s);
      },
      startUploadQueue: (idx) => executeUploadQueue(
        coordinator: coordinator,
        persistence: persistence,
        readState: readState,
        writeState: writeState,
        startFromListIndex: idx,
      ),
    );
  }
}
