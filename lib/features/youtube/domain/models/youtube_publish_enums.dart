/// Publishing visibility and scheduling strategies for YouTube Studio uploads.
enum YouTubePublishMode {
  interval,
  dailySlots,
  publicNow,
  unlistedNow,
  privateDraft;

  String get label => switch (this) {
        YouTubePublishMode.interval => 'Every N Hrs',
        YouTubePublishMode.dailySlots => 'Daily Slots',
        YouTubePublishMode.publicNow => 'Public Now',
        YouTubePublishMode.unlistedNow => 'Unlisted',
        YouTubePublishMode.privateDraft => 'Private Draft',
      };

  /// Value sent for `status.privacyStatus` or internal scheduling dispatch.
  String get apiPrivacyStatus => switch (this) {
        YouTubePublishMode.publicNow => 'public',
        YouTubePublishMode.unlistedNow => 'unlisted',
        YouTubePublishMode.interval ||
        YouTubePublishMode.dailySlots ||
        YouTubePublishMode.privateDraft =>
          'private',
      };

  bool get isScheduled =>
      this == YouTubePublishMode.interval ||
      this == YouTubePublishMode.dailySlots;

  static YouTubePublishMode fromName(String? raw) {
    if (raw == null || raw.isEmpty) return YouTubePublishMode.interval;
    for (final val in values) {
      if (val.name == raw || val.apiPrivacyStatus == raw) return val;
    }
    return YouTubePublishMode.interval;
  }
}

/// Distinguishes YouTube Shorts metadata treatment from standard landscape/longform videos.
enum YouTubeVideoFormat {
  auto,
  shorts,
  standardVideo;

  String get label => switch (this) {
        YouTubeVideoFormat.auto => 'Auto',
        YouTubeVideoFormat.shorts => 'YouTube Short',
        YouTubeVideoFormat.standardVideo => 'Standard Video',
      };

  static YouTubeVideoFormat fromName(String? raw) {
    if (raw == null || raw.isEmpty) return YouTubeVideoFormat.auto;
    for (final val in values) {
      if (val.name == raw) return val;
    }
    if (raw == 'standard_video') return YouTubeVideoFormat.standardVideo;
    return YouTubeVideoFormat.auto;
  }
}

/// Official YouTube Data API `status.license` values.
enum YouTubeLicenseType {
  youtube,
  creativeCommon;

  String get label => switch (this) {
        YouTubeLicenseType.youtube => 'Standard YouTube License',
        YouTubeLicenseType.creativeCommon => 'Creative Commons - Attribution',
      };

  static YouTubeLicenseType fromName(String? raw) {
    return raw == 'creativeCommon'
        ? YouTubeLicenseType.creativeCommon
        : YouTubeLicenseType.youtube;
  }
}

/// Lifecycle state for each clip in the sequential YouTube publish queue.
enum YouTubeItemStatus {
  pending,
  aiReady,
  uploading,
  published,
  failed;

  static YouTubeItemStatus fromName(String? raw) {
    if (raw == null) return YouTubeItemStatus.pending;
    for (final val in values) {
      if (val.name == raw) return val;
    }
    return YouTubeItemStatus.pending;
  }
}
