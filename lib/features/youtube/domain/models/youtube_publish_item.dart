import 'youtube_publish_models.dart';

/// Queue entry for a single exported clip in the sequential YouTube publisher.
class YouTubePublishItem {
  final int partIndex;
  final int totalParts;
  final String clipPath;
  final String clipName;
  final double durationSeconds;
  final int width;
  final int height;
  final bool selected;
  final YouTubeItemStatus status;
  final String title;
  final String description;
  final List<String> tags;
  final String categoryId;
  final YouTubeVideoFormat? videoFormatOverride;
  final String defaultLanguage;
  final String defaultAudioLanguage;
  final YouTubePublishMode? publishModeOverride;
  final YouTubeLicenseType? licenseOverride;
  final String recordingDate;
  final bool? madeForKids;
  final bool? containsSyntheticMedia;
  final bool? hasPaidPromotion;
  final bool? embeddable;
  final bool? publicStatsViewable;
  final bool? notifySubscribers;
  final String customThumbnailPath;
  final String pinnedComment;
  final String publishAtUtc;
  final String videoId;
  final String studioUrl;
  final String errorMessage;
  final String aiSource;
  final List<String> blockedTerms;

  const YouTubePublishItem({
    required this.partIndex,
    required this.totalParts,
    required this.clipPath,
    required this.clipName,
    required this.durationSeconds,
    this.width = 0,
    this.height = 0,
    this.selected = true,
    this.status = YouTubeItemStatus.pending,
    required this.title,
    required this.description,
    this.tags = const [],
    this.categoryId = '24',
    this.videoFormatOverride,
    this.defaultLanguage = '',
    this.defaultAudioLanguage = '',
    this.publishModeOverride,
    this.licenseOverride,
    this.recordingDate = '',
    this.madeForKids,
    this.containsSyntheticMedia,
    this.hasPaidPromotion,
    this.embeddable,
    this.publicStatsViewable,
    this.notifySubscribers,
    this.customThumbnailPath = '',
    this.pinnedComment = '',
    this.publishAtUtc = '',
    this.videoId = '',
    this.studioUrl = '',
    this.errorMessage = '',
    this.aiSource = 'template',
    this.blockedTerms = const [],
  });

  YouTubeVideoFormat effectiveFormat(ScheduleCadenceConfig c) =>
      videoFormatOverride ?? c.videoFormat;
  YouTubePublishMode effectivePublishMode(ScheduleCadenceConfig c) =>
      publishModeOverride ?? c.publishMode;
  YouTubeLicenseType effectiveLicense(ScheduleCadenceConfig c) =>
      licenseOverride ?? c.licenseType;
  String effectiveLanguage(ScheduleCadenceConfig c) =>
      defaultLanguage.isNotEmpty ? defaultLanguage : c.language;
  String effectiveAudioLanguage(ScheduleCadenceConfig c) =>
      defaultAudioLanguage.isNotEmpty
          ? defaultAudioLanguage
          : (c.defaultAudioLanguage.isNotEmpty
              ? c.defaultAudioLanguage
              : effectiveLanguage(c));
  bool effectiveMadeForKids(ScheduleCadenceConfig c) =>
      madeForKids ?? c.madeForKids;
  bool effectiveSyntheticMedia(ScheduleCadenceConfig c) =>
      containsSyntheticMedia ?? c.containsSyntheticMedia;
  bool effectivePaidPromotion(ScheduleCadenceConfig c) =>
      hasPaidPromotion ?? c.hasPaidPromotion;
  bool effectiveEmbeddable(ScheduleCadenceConfig c) =>
      embeddable ?? c.embeddable;
  bool effectivePublicStats(ScheduleCadenceConfig c) =>
      publicStatsViewable ?? c.publicStatsViewable;
  bool effectiveNotifySubs(ScheduleCadenceConfig c) =>
      notifySubscribers ?? c.notifySubscribers;
  String effectiveRecordingDate(ScheduleCadenceConfig c) =>
      recordingDate.isNotEmpty ? recordingDate : c.recordingDate;

  /// Formats seconds to `MM:SS.mmm (XXX.XXXs)` with exact millisecond precision.
  static String formatDurationWithMs(double seconds) =>
      formatYouTubeDurationWithMs(seconds);

  String get formattedDurationWithMs => formatDurationWithMs(durationSeconds);
  bool get exceedsShortsCap => durationSeconds > 180.0;

  bool resolveIsShort(ScheduleCadenceConfig c) {
    final fmt = effectiveFormat(c);
    if (fmt == YouTubeVideoFormat.shorts) return true;
    if (fmt == YouTubeVideoFormat.standardVideo) return false;
    if (durationSeconds > 180.0) return false;
    if (width > 0 && height > 0 && width > height) return false;
    return true;
  }

  YouTubePublishItem copyWith({
    String? clipPath,
    double? durationSeconds,
    int? width,
    int? height,
    bool? selected,
    YouTubeItemStatus? status,
    String? title,
    String? description,
    List<String>? tags,
    String? categoryId,
    YouTubeVideoFormat? Function()? videoFormatOverride,
    String? defaultLanguage,
    String? defaultAudioLanguage,
    YouTubePublishMode? Function()? publishModeOverride,
    YouTubeLicenseType? Function()? licenseOverride,
    String? recordingDate,
    bool? Function()? madeForKids,
    bool? Function()? containsSyntheticMedia,
    bool? Function()? hasPaidPromotion,
    bool? Function()? embeddable,
    bool? Function()? publicStatsViewable,
    bool? Function()? notifySubscribers,
    String? customThumbnailPath,
    String? pinnedComment,
    String? publishAtUtc,
    String? videoId,
    String? studioUrl,
    String? errorMessage,
    String? aiSource,
    List<String>? blockedTerms,
  }) {
    return YouTubePublishItem(
      partIndex: partIndex,
      totalParts: totalParts,
      clipPath: clipPath ?? this.clipPath,
      clipName: clipName,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      width: width ?? this.width,
      height: height ?? this.height,
      selected: selected ?? this.selected,
      status: status ?? this.status,
      title: title ?? this.title,
      description: description ?? this.description,
      tags: tags ?? this.tags,
      categoryId: categoryId ?? this.categoryId,
      videoFormatOverride: videoFormatOverride != null
          ? videoFormatOverride()
          : this.videoFormatOverride,
      defaultLanguage: defaultLanguage ?? this.defaultLanguage,
      defaultAudioLanguage: defaultAudioLanguage ?? this.defaultAudioLanguage,
      publishModeOverride: publishModeOverride != null
          ? publishModeOverride()
          : this.publishModeOverride,
      licenseOverride:
          licenseOverride != null ? licenseOverride() : this.licenseOverride,
      recordingDate: recordingDate ?? this.recordingDate,
      madeForKids: madeForKids != null ? madeForKids() : this.madeForKids,
      containsSyntheticMedia: containsSyntheticMedia != null
          ? containsSyntheticMedia()
          : this.containsSyntheticMedia,
      hasPaidPromotion:
          hasPaidPromotion != null ? hasPaidPromotion() : this.hasPaidPromotion,
      embeddable: embeddable != null ? embeddable() : this.embeddable,
      publicStatsViewable: publicStatsViewable != null
          ? publicStatsViewable()
          : this.publicStatsViewable,
      notifySubscribers: notifySubscribers != null
          ? notifySubscribers()
          : this.notifySubscribers,
      customThumbnailPath: customThumbnailPath ?? this.customThumbnailPath,
      pinnedComment: pinnedComment ?? this.pinnedComment,
      publishAtUtc: publishAtUtc ?? this.publishAtUtc,
      videoId: videoId ?? this.videoId,
      studioUrl: studioUrl ?? this.studioUrl,
      errorMessage: errorMessage ?? this.errorMessage,
      aiSource: aiSource ?? this.aiSource,
      blockedTerms: blockedTerms ?? this.blockedTerms,
    );
  }

  Map<String, Object?> toJson() => {
        'partIndex': partIndex,
        'totalParts': totalParts,
        'clipPath': clipPath,
        'clipName': clipName,
        'durationSeconds': durationSeconds,
        'width': width,
        'height': height,
        'selected': selected,
        'status': status.name,
        'title': title,
        'description': description,
        'tags': tags,
        'categoryId': categoryId,
        'videoFormatOverride': videoFormatOverride?.name,
        'defaultLanguage': defaultLanguage,
        'defaultAudioLanguage': defaultAudioLanguage,
        'publishModeOverride': publishModeOverride?.name,
        'licenseOverride': licenseOverride?.name,
        'recordingDate': recordingDate,
        'madeForKids': madeForKids,
        'containsSyntheticMedia': containsSyntheticMedia,
        'hasPaidPromotion': hasPaidPromotion,
        'embeddable': embeddable,
        'publicStatsViewable': publicStatsViewable,
        'notifySubscribers': notifySubscribers,
        'customThumbnailPath': customThumbnailPath,
        'pinnedComment': pinnedComment,
        'publishAtUtc': publishAtUtc,
        'videoId': videoId,
        'studioUrl': studioUrl,
        'errorMessage': errorMessage,
        'aiSource': aiSource,
        'blockedTerms': blockedTerms,
      };

  factory YouTubePublishItem.fromJson(Map<String, Object?> json) {
    final rawTags = json['tags'];
    final rawBlocked = json['blockedTerms'];
    final rawFmt = json['videoFormatOverride'] as String?;
    final rawPub = json['publishModeOverride'] as String?;
    final rawLic = json['licenseOverride'] as String?;
    return YouTubePublishItem(
      partIndex: (json['partIndex'] as num?)?.toInt() ?? 1,
      totalParts: (json['totalParts'] as num?)?.toInt() ?? 1,
      clipPath: json['clipPath'] as String? ?? '',
      clipName: json['clipName'] as String? ?? '',
      durationSeconds: (json['durationSeconds'] as num?)?.toDouble() ?? 0.0,
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
      selected: json['selected'] as bool? ?? true,
      status: YouTubeItemStatus.fromName(json['status'] as String?),
      title: json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      tags: rawTags is List
          ? rawTags.map((e) => e.toString()).toList()
          : const [],
      categoryId: json['categoryId'] as String? ?? '24',
      videoFormatOverride:
          rawFmt != null ? YouTubeVideoFormat.fromName(rawFmt) : null,
      defaultLanguage: json['defaultLanguage'] as String? ?? '',
      defaultAudioLanguage: json['defaultAudioLanguage'] as String? ?? '',
      publishModeOverride:
          rawPub != null ? YouTubePublishMode.fromName(rawPub) : null,
      licenseOverride:
          rawLic != null ? YouTubeLicenseType.fromName(rawLic) : null,
      recordingDate: json['recordingDate'] as String? ?? '',
      madeForKids: json['madeForKids'] as bool?,
      containsSyntheticMedia: json['containsSyntheticMedia'] as bool?,
      hasPaidPromotion: json['hasPaidPromotion'] as bool?,
      embeddable: json['embeddable'] as bool?,
      publicStatsViewable: json['publicStatsViewable'] as bool?,
      notifySubscribers: json['notifySubscribers'] as bool?,
      customThumbnailPath: json['customThumbnailPath'] as String? ?? '',
      pinnedComment: json['pinnedComment'] as String? ?? '',
      publishAtUtc: json['publishAtUtc'] as String? ?? '',
      videoId: json['videoId'] as String? ?? '',
      studioUrl: json['studioUrl'] as String? ?? '',
      errorMessage: json['errorMessage'] as String? ?? '',
      aiSource: json['aiSource'] as String? ?? 'template',
      blockedTerms: rawBlocked is List
          ? rawBlocked.map((e) => e.toString()).toList()
          : const [],
    );
  }
}
