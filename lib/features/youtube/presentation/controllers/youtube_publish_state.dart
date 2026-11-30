import '../../domain/models/youtube_publish_models.dart';

/// Immutable UI snapshot for the YouTube AI Metadata & Scheduled Upload flow.
class YouTubePublishState {
  final List<YouTubePublishItem> items;
  final ScheduleCadenceConfig cadence;
  final YouTubeChannelInfo? channelInfo;
  final String geminiApiKey;
  final String clientId;
  final String playlistId;
  final String playlistUrl;
  final bool isConnecting;
  final bool isGeneratingAi;
  final bool isUploading;
  final int? activeUploadPartIndex;
  final double activeUploadProgress;
  final int? failedPartIndex;
  final String? lastErrorMessage;
  final String? statusBanner;

  const YouTubePublishState({
    this.items = const [],
    required this.cadence,
    this.channelInfo,
    this.geminiApiKey = '',
    this.clientId = '',
    this.playlistId = '',
    this.playlistUrl = '',
    this.isConnecting = false,
    this.isGeneratingAi = false,
    this.isUploading = false,
    this.activeUploadPartIndex,
    this.activeUploadProgress = 0.0,
    this.failedPartIndex,
    this.lastErrorMessage,
    this.statusBanner,
  });

  bool get isConnected => channelInfo != null;

  int get publishedCount =>
      items.where((i) => i.status == YouTubeItemStatus.published).length;

  YouTubePublishState copyWith({
    List<YouTubePublishItem>? items,
    ScheduleCadenceConfig? cadence,
    YouTubeChannelInfo? Function()? channelInfo,
    String? geminiApiKey,
    String? clientId,
    String? playlistId,
    String? playlistUrl,
    bool? isConnecting,
    bool? isGeneratingAi,
    bool? isUploading,
    int? Function()? activeUploadPartIndex,
    double? activeUploadProgress,
    int? Function()? failedPartIndex,
    String? Function()? lastErrorMessage,
    String? Function()? statusBanner,
  }) {
    return YouTubePublishState(
      items: items ?? this.items,
      cadence: cadence ?? this.cadence,
      channelInfo: channelInfo != null ? channelInfo() : this.channelInfo,
      geminiApiKey: geminiApiKey ?? this.geminiApiKey,
      clientId: clientId ?? this.clientId,
      playlistId: playlistId ?? this.playlistId,
      playlistUrl: playlistUrl ?? this.playlistUrl,
      isConnecting: isConnecting ?? this.isConnecting,
      isGeneratingAi: isGeneratingAi ?? this.isGeneratingAi,
      isUploading: isUploading ?? this.isUploading,
      activeUploadPartIndex: activeUploadPartIndex != null
          ? activeUploadPartIndex()
          : this.activeUploadPartIndex,
      activeUploadProgress: activeUploadProgress ?? this.activeUploadProgress,
      failedPartIndex:
          failedPartIndex != null ? failedPartIndex() : this.failedPartIndex,
      lastErrorMessage:
          lastErrorMessage != null ? lastErrorMessage() : this.lastErrorMessage,
      statusBanner: statusBanner != null ? statusBanner() : this.statusBanner,
    );
  }
}
