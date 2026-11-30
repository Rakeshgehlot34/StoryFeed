import '../../../../core/errors/error_mapper.dart';
import '../../data/youtube_batch_coordinator.dart';
import '../../data/youtube_credentials_store.dart';
import '../../data/youtube_oauth_service.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_publish_state.dart';

/// Encapsulates async OAuth, AI batching, and resumable upload state transitions
/// so [YouTubePublishController] stays concise and strictly below 300 lines.
class YouTubePublishRunner {
  const YouTubePublishRunner._();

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

  static Future<YouTubePublishState> runAiBatch({
    required YouTubeBatchCoordinator coordinator,
    required YouTubePublishState Function() readState,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdated,
    required Future<void> Function() saveCheckpoint,
  }) async {
    final s = readState();
    try {
      await coordinator.generateBatch(
        items: s.items,
        geminiApiKey: s.geminiApiKey,
        aiSettings: s.aiSettings,
        cadence: s.cadence,
        playlistUrl: s.playlistUrl,
        onItemUpdated: onItemUpdated,
      );
      await saveCheckpoint();
      return readState().copyWith(
        isGeneratingAi: false,
        statusBanner: () => 'AI YouTube Studio SEO metadata generated!',
      );
    } catch (err) {
      return readState().copyWith(
        isGeneratingAi: false,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
  }

  static Future<YouTubePublishState> runUploadBatch({
    required YouTubeBatchCoordinator coordinator,
    required YouTubePublishState Function() readState,
    required int startFromListIndex,
    required Future<void> Function(String pid, String purl) onPlaylistReady,
    required Future<void> Function(int idx, YouTubePublishItem next)
        onItemUpdated,
    required void Function(int partIdx, double progress) onUploadProgress,
  }) async {
    final s = readState();
    try {
      final res = await coordinator.publishBatch(
        items: s.items,
        cadence: s.cadence,
        playlistId: s.playlistId,
        playlistUrl: s.playlistUrl,
        startFromPos: startFromListIndex,
        onPlaylistReady: onPlaylistReady,
        onItemUpdated: onItemUpdated,
        onUploadProgress: onUploadProgress,
      );
      return readState().copyWith(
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
      return readState().copyWith(
        isUploading: false,
        activeUploadPartIndex: () => null,
        statusBanner: () => ErrorMapper.mapToUserMessage(err),
      );
    }
  }
}

