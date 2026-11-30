import 'youtube_publish_enums.dart';

export 'youtube_item_patch.dart';
export 'youtube_publish_enums.dart';
export 'youtube_publish_item.dart';

/// Connected YouTube creator channel summary retrieved after Google OAuth.
class YouTubeChannelInfo {
  final String channelId;
  final String channelTitle;
  final String connectedAt;

  const YouTubeChannelInfo({
    required this.channelId,
    required this.channelTitle,
    this.connectedAt = '',
  });

  Map<String, Object?> toJson() => {
        'channelId': channelId,
        'channelTitle': channelTitle,
        'connectedAt': connectedAt,
      };

  factory YouTubeChannelInfo.fromJson(Map<String, Object?> json) =>
      YouTubeChannelInfo(
        channelId: json['channelId'] as String? ?? '',
        channelTitle: json['channelTitle'] as String? ?? 'Connected Channel',
        connectedAt: json['connectedAt'] as String? ?? '',
      );
}

/// AI-generated or normalized YouTube SEO metadata + Studio disclosures for a clip.
class YouTubeMetadataResult {
  final String title;
  final String description;
  final List<String> tags;
  final String categoryId;
  final String defaultLanguage;
  final String defaultAudioLanguage;
  final String pinnedComment;
  final bool containsSyntheticMedia;
  final bool isShort;
  final String source;
  final String? note;

  const YouTubeMetadataResult({
    required this.title,
    required this.description,
    required this.tags,
    required this.categoryId,
    this.defaultLanguage = '',
    this.defaultAudioLanguage = '',
    this.pinnedComment = '',
    this.containsSyntheticMedia = false,
    this.isShort = true,
    required this.source,
    this.note,
  });
}

/// Global series SEO context, Studio defaults, and staggered scheduling cadence.
class ScheduleCadenceConfig {
  final YouTubePublishMode publishMode;
  final DateTime startLocal;
  final double intervalHours;
  final List<String> dailySlots;
  final String niche;
  final String language;
  final bool autoCreatePlaylist;
  final bool madeForKids;
  final String seriesTitle;
  final YouTubeVideoFormat videoFormat;
  final String defaultCategoryId;
  final String defaultAudioLanguage;
  final bool containsSyntheticMedia;
  final bool hasPaidPromotion;
  final bool embeddable;
  final bool publicStatsViewable;
  final bool notifySubscribers;
  final YouTubeLicenseType licenseType;
  final String recordingDate;

  const ScheduleCadenceConfig({
    this.publishMode = YouTubePublishMode.interval,
    required this.startLocal,
    this.intervalHours = 4.0,
    this.dailySlots = const ['12:00', '18:00', '21:00'],
    this.niche = 'Entertainment',
    this.language = 'en',
    this.autoCreatePlaylist = true,
    this.madeForKids = false,
    this.seriesTitle = '',
    this.videoFormat = YouTubeVideoFormat.auto,
    this.defaultCategoryId = '24',
    this.defaultAudioLanguage = 'en',
    this.containsSyntheticMedia = false,
    this.hasPaidPromotion = false,
    this.embeddable = true,
    this.publicStatsViewable = true,
    this.notifySubscribers = true,
    this.licenseType = YouTubeLicenseType.youtube,
    this.recordingDate = '',
  });

  ScheduleCadenceConfig copyWith({
    YouTubePublishMode? publishMode,
    DateTime? startLocal,
    double? intervalHours,
    List<String>? dailySlots,
    String? niche,
    String? language,
    bool? autoCreatePlaylist,
    bool? madeForKids,
    String? seriesTitle,
    YouTubeVideoFormat? videoFormat,
    String? defaultCategoryId,
    String? defaultAudioLanguage,
    bool? containsSyntheticMedia,
    bool? hasPaidPromotion,
    bool? embeddable,
    bool? publicStatsViewable,
    bool? notifySubscribers,
    YouTubeLicenseType? licenseType,
    String? recordingDate,
  }) {
    return ScheduleCadenceConfig(
      publishMode: publishMode ?? this.publishMode,
      startLocal: startLocal ?? this.startLocal,
      intervalHours: intervalHours ?? this.intervalHours,
      dailySlots: dailySlots ?? this.dailySlots,
      niche: niche ?? this.niche,
      language: language ?? this.language,
      autoCreatePlaylist: autoCreatePlaylist ?? this.autoCreatePlaylist,
      madeForKids: madeForKids ?? this.madeForKids,
      seriesTitle: seriesTitle ?? this.seriesTitle,
      videoFormat: videoFormat ?? this.videoFormat,
      defaultCategoryId: defaultCategoryId ?? this.defaultCategoryId,
      defaultAudioLanguage: defaultAudioLanguage ?? this.defaultAudioLanguage,
      containsSyntheticMedia:
          containsSyntheticMedia ?? this.containsSyntheticMedia,
      hasPaidPromotion: hasPaidPromotion ?? this.hasPaidPromotion,
      embeddable: embeddable ?? this.embeddable,
      publicStatsViewable: publicStatsViewable ?? this.publicStatsViewable,
      notifySubscribers: notifySubscribers ?? this.notifySubscribers,
      licenseType: licenseType ?? this.licenseType,
      recordingDate: recordingDate ?? this.recordingDate,
    );
  }
}
