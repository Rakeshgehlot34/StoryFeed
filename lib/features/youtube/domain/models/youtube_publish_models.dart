import 'gemini_key_state.dart';
import 'youtube_publish_enums.dart';

export 'gemini_key_state.dart';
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
  final List<String> detectedMediaNames;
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
    this.detectedMediaNames = const [],
    this.containsSyntheticMedia = false,
    this.isShort = true,
    required this.source,
    this.note,
  });
}

/// Formats seconds cleanly to `MM:SS.mmm (XXX.XXXs)` for UI & logs.
String formatYouTubeDurationWithMs(double seconds) {
  if (seconds <= 0.0 || !seconds.isFinite) return 'Probing length...';
  final totalMs = (seconds * 1000).round();
  final hours = totalMs ~/ 3600000;
  final mins = (totalMs % 3600000) ~/ 60000;
  final secs = (totalMs % 60000) ~/ 1000;
  final ms = totalMs % 1000;
  final mm = mins.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  final mmm = ms.toString().padLeft(3, '0');
  final exactSec = seconds.toStringAsFixed(3);
  if (hours > 0) {
    final hh = hours.toString().padLeft(2, '0');
    return '$hh:$mm:$ss.$mmm (${exactSec}s)';
  }
  return '$mm:$ss.$mmm (${exactSec}s)';
}

/// Standalone AI engine configuration decoupled from the YouTube Google OAuth account.
class YouTubeAiSettings {
  final YouTubeAiProvider provider;
  final String apiKey;
  final List<String> apiKeys;
  final Map<String, GeminiKeyState> geminiKeyStates;
  final String baseUrl;
  final String model;
  final String accountLabel;

  const YouTubeAiSettings({
    this.provider = YouTubeAiProvider.gemini,
    this.apiKey = '',
    this.apiKeys = const [],
    this.geminiKeyStates = const {},
    this.baseUrl = '',
    this.model = '',
    this.accountLabel = '',
  });

  String get effectiveBaseUrl =>
      baseUrl.trim().isNotEmpty ? baseUrl.trim() : provider.defaultBaseUrl;

  String get effectiveModel =>
      model.trim().isNotEmpty ? model.trim() : provider.defaultModel;

  /// All distinct keys configured for the current provider (multi-key aware for Gemini).
  List<String> get configuredKeys => provider == YouTubeAiProvider.gemini
      ? GeminiKeyPoolHelper.mergeKeys(apiKeys, apiKey)
      : (apiKey.trim().isNotEmpty ? [apiKey.trim()] : const []);

  /// Keys not currently blocked due to expiry or quota exhaustion.
  List<String> get availableKeys => [
        for (final key in configuredKeys)
          if (geminiKeyStates[key]?.isBlocked != true) key,
      ];

  String get effectivePrimaryKey {
    final avail = availableKeys;
    if (avail.isNotEmpty) return avail.first;
    final all = configuredKeys;
    return all.isNotEmpty ? all.first : '';
  }

  bool get hasBlockedKeys =>
      configuredKeys.any((k) => geminiKeyStates[k]?.isBlocked == true);

  bool get isReady => !provider.requiresKey || configuredKeys.isNotEmpty;

  YouTubeAiSettings copyWith({
    YouTubeAiProvider? provider,
    String? apiKey,
    List<String>? apiKeys,
    Map<String, GeminiKeyState>? geminiKeyStates,
    String? baseUrl,
    String? model,
    String? accountLabel,
  }) {
    return YouTubeAiSettings(
      provider: provider ?? this.provider,
      apiKey: apiKey ?? this.apiKey,
      apiKeys: apiKeys ?? this.apiKeys,
      geminiKeyStates: geminiKeyStates ?? this.geminiKeyStates,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      accountLabel: accountLabel ?? this.accountLabel,
    );
  }
}

/// Global series SEO context, Studio defaults, and staggered scheduling cadence.
class ScheduleCadenceConfig {
  final YouTubePublishMode publishMode;
  final DateTime startLocal;
  final double intervalHours;
  final List<String> dailySlots;
  final int maxPerDay;
  final List<int> skipWeekdays;
  final List<String> skipDates;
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
  final bool excludeMovieNames;

  const ScheduleCadenceConfig({
    this.publishMode = YouTubePublishMode.dailySlots,
    required this.startLocal,
    this.intervalHours = 4.0,
    this.dailySlots = const ['08:30', '13:00', '18:00', '21:30'],
    this.maxPerDay = 4,
    this.skipWeekdays = const [],
    this.skipDates = const [],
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
    this.excludeMovieNames = true,
  });

  ScheduleCadenceConfig copyWith({
    YouTubePublishMode? publishMode,
    DateTime? startLocal,
    double? intervalHours,
    List<String>? dailySlots,
    int? maxPerDay,
    List<int>? skipWeekdays,
    List<String>? skipDates,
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
    bool? excludeMovieNames,
  }) {
    return ScheduleCadenceConfig(
      publishMode: publishMode ?? this.publishMode,
      startLocal: startLocal ?? this.startLocal,
      intervalHours: intervalHours ?? this.intervalHours,
      dailySlots: dailySlots ?? this.dailySlots,
      maxPerDay: maxPerDay ?? this.maxPerDay,
      skipWeekdays: skipWeekdays ?? this.skipWeekdays,
      skipDates: skipDates ?? this.skipDates,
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
      excludeMovieNames: excludeMovieNames ?? this.excludeMovieNames,
    );
  }
}
