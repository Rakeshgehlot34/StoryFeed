/// Cadence strategy used to assign `publishAt` timestamps sequentially.
enum YouTubePublishMode {
  interval,
  dailySlots,
  privateDraft;

  String get label => switch (this) {
        YouTubePublishMode.interval => 'Every N Hours',
        YouTubePublishMode.dailySlots => 'Daily Time Slots',
        YouTubePublishMode.privateDraft => 'Private Draft',
      };
}

/// Lifecycle state for each clip inside the YouTube upload queue.
enum YouTubeItemStatus {
  pending,
  aiReady,
  uploading,
  published,
  failed,
}

/// Connected YouTube channel identity derived from OAuth tokens.
class YouTubeChannelInfo {
  final String channelId;
  final String channelTitle;
  final String connectedAt;

  const YouTubeChannelInfo({
    required this.channelId,
    required this.channelTitle,
    this.connectedAt = '',
  });
}

/// Normalized AI/fallback SEO metadata returned for a single clip.
class YouTubeMetadataResult {
  final String title;
  final String description;
  final List<String> tags;
  final String categoryId;
  final String source; // 'gemini' | 'offline_fallback' | 'template'
  final String? note;

  const YouTubeMetadataResult({
    required this.title,
    required this.description,
    required this.tags,
    required this.categoryId,
    this.source = 'template',
    this.note,
  });
}

/// User-configured context and scheduling parameters for a series upload queue.
class ScheduleCadenceConfig {
  final YouTubePublishMode publishMode;
  final DateTime startLocal;
  final double intervalHours;
  final List<String> dailySlots;
  final bool createSeriesPlaylist;
  final bool madeForKids;
  final String seriesTitle;
  final String niche;
  final String language;

  const ScheduleCadenceConfig({
    this.publishMode = YouTubePublishMode.interval,
    required this.startLocal,
    this.intervalHours = 4.0,
    this.dailySlots = const ['12:00', '18:00', '21:00'],
    this.createSeriesPlaylist = true,
    this.madeForKids = false,
    this.seriesTitle = 'ShortsSeries',
    this.niche = 'Entertainment',
    this.language = 'English',
  });

  ScheduleCadenceConfig copyWith({
    YouTubePublishMode? publishMode,
    DateTime? startLocal,
    double? intervalHours,
    List<String>? dailySlots,
    bool? createSeriesPlaylist,
    bool? madeForKids,
    String? seriesTitle,
    String? niche,
    String? language,
  }) {
    return ScheduleCadenceConfig(
      publishMode: publishMode ?? this.publishMode,
      startLocal: startLocal ?? this.startLocal,
      intervalHours: intervalHours ?? this.intervalHours,
      dailySlots: dailySlots ?? this.dailySlots,
      createSeriesPlaylist: createSeriesPlaylist ?? this.createSeriesPlaylist,
      madeForKids: madeForKids ?? this.madeForKids,
      seriesTitle: seriesTitle ?? this.seriesTitle,
      niche: niche ?? this.niche,
      language: language ?? this.language,
    );
  }
}

/// Queue item tracking per-clip AI SEO metadata, scheduled publish time, and upload state.
class YouTubePublishItem {
  final int partIndex;
  final int totalParts;
  final String clipPath;
  final String clipName;
  final double durationSeconds;
  final String? overlayLabel;
  final bool selected;
  final YouTubeItemStatus status;
  final String title;
  final String description;
  final List<String> tags;
  final String categoryId;
  final String? publishAtUtc;
  final String? videoId;
  final String? studioUrl;
  final String? errorMessage;
  final String aiSource;

  const YouTubePublishItem({
    required this.partIndex,
    required this.totalParts,
    required this.clipPath,
    required this.clipName,
    required this.durationSeconds,
    this.overlayLabel,
    this.selected = true,
    this.status = YouTubeItemStatus.pending,
    required this.title,
    required this.description,
    this.tags = const [],
    this.categoryId = '24',
    this.publishAtUtc,
    this.videoId,
    this.studioUrl,
    this.errorMessage,
    this.aiSource = 'template',
  });

  YouTubePublishItem copyWith({
    bool? selected,
    YouTubeItemStatus? status,
    String? title,
    String? description,
    List<String>? tags,
    String? categoryId,
    String? publishAtUtc,
    bool clearPublishAt = false,
    String? videoId,
    String? studioUrl,
    String? errorMessage,
    bool clearError = false,
    String? aiSource,
  }) {
    return YouTubePublishItem(
      partIndex: partIndex,
      totalParts: totalParts,
      clipPath: clipPath,
      clipName: clipName,
      durationSeconds: durationSeconds,
      overlayLabel: overlayLabel,
      selected: selected ?? this.selected,
      status: status ?? this.status,
      title: title ?? this.title,
      description: description ?? this.description,
      tags: tags ?? this.tags,
      categoryId: categoryId ?? this.categoryId,
      publishAtUtc: clearPublishAt ? null : (publishAtUtc ?? this.publishAtUtc),
      videoId: videoId ?? this.videoId,
      studioUrl: studioUrl ?? this.studioUrl,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      aiSource: aiSource ?? this.aiSource,
    );
  }

  Map<String, Object?> toJson() => {
        'partIndex': partIndex,
        'totalParts': totalParts,
        'clipPath': clipPath,
        'clipName': clipName,
        'durationSeconds': durationSeconds,
        'overlayLabel': overlayLabel,
        'selected': selected,
        'status': status.name,
        'title': title,
        'description': description,
        'tags': tags,
        'categoryId': categoryId,
        'publishAtUtc': publishAtUtc,
        'videoId': videoId,
        'studioUrl': studioUrl,
        'errorMessage': errorMessage,
        'aiSource': aiSource,
      };

  factory YouTubePublishItem.fromJson(Map<String, Object?> json) {
    final rawTags = json['tags'];
    final tagsList = rawTags is List
        ? rawTags.map((e) => e.toString()).toList()
        : const <String>[];
    final status = YouTubeItemStatus.values.firstWhere(
      (e) => e.name == json['status'],
      orElse: () => YouTubeItemStatus.pending,
    );
    return YouTubePublishItem(
      partIndex: (json['partIndex'] as num?)?.toInt() ?? 1,
      totalParts: (json['totalParts'] as num?)?.toInt() ?? 1,
      clipPath: json['clipPath'] as String? ?? '',
      clipName: json['clipName'] as String? ?? 'clip.mp4',
      durationSeconds: (json['durationSeconds'] as num?)?.toDouble() ?? 0.0,
      overlayLabel: json['overlayLabel'] as String?,
      selected: json['selected'] as bool? ?? true,
      status: status,
      title: json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      tags: tagsList,
      categoryId: json['categoryId'] as String? ?? '24',
      publishAtUtc: json['publishAtUtc'] as String?,
      videoId: json['videoId'] as String?,
      studioUrl: json['studioUrl'] as String?,
      errorMessage: json['errorMessage'] as String?,
      aiSource: json['aiSource'] as String? ?? 'template',
    );
  }
}
