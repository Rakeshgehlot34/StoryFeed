import 'youtube_publish_enums.dart';

/// Encapsulates editable YouTube Studio per-clip properties from the edit modal.
class YouTubeItemPatch {
  final String title;
  final String description;
  final List<String> tags;
  final String categoryId;
  final String publishAtUtc;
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

  const YouTubeItemPatch({
    required this.title,
    required this.description,
    required this.tags,
    required this.categoryId,
    required this.publishAtUtc,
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
  });
}

