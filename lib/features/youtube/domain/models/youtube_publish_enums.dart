/// Publishing visibility and scheduling strategies for YouTube Studio uploads.
enum YouTubePublishMode {
  interval,
  dailySlots,
  publicNow,
  unlistedNow,
  privateDraft;

  String get label => switch (this) {
        YouTubePublishMode.interval => 'Every N Hrs',
        YouTubePublishMode.dailySlots => 'Local Windows',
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
    if (raw == null || raw.isEmpty) return YouTubePublishMode.dailySlots;
    if (raw == 'daily_slots') return YouTubePublishMode.dailySlots;
    for (final val in values) {
      if (val.name == raw || val.apiPrivacyStatus == raw) return val;
    }
    return YouTubePublishMode.dailySlots;
  }
}

/// Selectable AI metadata providers completely independent of the YouTube Google account.
enum YouTubeAiProvider {
  gemini,
  openai,
  groq,
  openrouter,
  ollama,
  custom,
  offline;

  String get label => switch (this) {
        YouTubeAiProvider.gemini => 'Google Gemini (Separate Account)',
        YouTubeAiProvider.openai => 'OpenAI (ChatGPT / GPT-4o)',
        YouTubeAiProvider.groq => 'Groq (Fast Free-Tier Llama)',
        YouTubeAiProvider.openrouter => 'OpenRouter (Multi-Model)',
        YouTubeAiProvider.ollama => 'Ollama (Local Free AI)',
        YouTubeAiProvider.custom => 'Custom OpenAI-Compatible API',
        YouTubeAiProvider.offline => 'Offline Smart SEO (No Key)',
      };

  String get shortLabel => switch (this) {
        YouTubeAiProvider.gemini => 'Gemini',
        YouTubeAiProvider.openai => 'OpenAI',
        YouTubeAiProvider.groq => 'Groq',
        YouTubeAiProvider.openrouter => 'OpenRouter',
        YouTubeAiProvider.ollama => 'Ollama',
        YouTubeAiProvider.custom => 'Custom',
        YouTubeAiProvider.offline => 'Offline',
      };

  String get defaultBaseUrl => switch (this) {
        YouTubeAiProvider.gemini =>
          'https://generativelanguage.googleapis.com/v1beta',
        YouTubeAiProvider.openai => 'https://api.openai.com/v1',
        YouTubeAiProvider.groq => 'https://api.groq.com/openai/v1',
        YouTubeAiProvider.openrouter => 'https://openrouter.ai/api/v1',
        YouTubeAiProvider.ollama => 'http://localhost:11434/v1',
        YouTubeAiProvider.custom => 'https://api.openai.com/v1',
        YouTubeAiProvider.offline => '',
      };

  String get defaultModel => switch (this) {
        YouTubeAiProvider.gemini => 'gemini-2.5-flash',
        YouTubeAiProvider.openai => 'gpt-4o-mini',
        YouTubeAiProvider.groq => 'llama-3.3-70b-versatile',
        YouTubeAiProvider.openrouter => 'google/gemini-2.0-flash-001',
        YouTubeAiProvider.ollama => 'qwen2.5:7b',
        YouTubeAiProvider.custom => 'gpt-4o-mini',
        YouTubeAiProvider.offline => '',
      };

  bool get requiresKey => switch (this) {
        YouTubeAiProvider.gemini ||
        YouTubeAiProvider.openai ||
        YouTubeAiProvider.groq ||
        YouTubeAiProvider.openrouter =>
          true,
        YouTubeAiProvider.ollama ||
        YouTubeAiProvider.custom ||
        YouTubeAiProvider.offline =>
          false,
      };

  bool get usesCustomEndpoint =>
      this != YouTubeAiProvider.gemini && this != YouTubeAiProvider.offline;

  static YouTubeAiProvider fromName(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final val in values) {
      if (val.name.toLowerCase() == normalized) return val;
    }
    return YouTubeAiProvider.gemini;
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

/// Official YouTube Studio Data API category lookup table.
const Map<String, String> kYouTubeCategories = {
  '24': 'Entertainment',
  '1': 'Film & Animation',
  '22': 'People & Blogs',
  '27': 'Education',
  '20': 'Gaming',
  '28': 'Science & Tech',
  '23': 'Comedy',
  '10': 'Music',
  '17': 'Sports',
  '26': 'Howto & Style',
  '25': 'News & Politics',
  '2': 'Autos & Vehicles',
  '15': 'Pets & Animals',
  '19': 'Travel & Events',
};

/// Official YouTube Studio metadata BCP-47 language lookup table.
const Map<String, String> kYouTubeLanguages = {
  '': 'Auto / Channel Default',
  'en': 'English (en)',
  'hi': 'Hindi (hi)',
  'ta': 'Tamil (ta)',
  'te': 'Telugu (te)',
  'ml': 'Malayalam (ml)',
  'kn': 'Kannada (kn)',
  'es': 'Spanish (es)',
  'pt': 'Portuguese (pt)',
  'fr': 'French (fr)',
  'de': 'German (de)',
  'ar': 'Arabic (ar)',
  'ja': 'Japanese (ja)',
};
