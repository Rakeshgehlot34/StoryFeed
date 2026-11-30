import 'models/youtube_publish_models.dart';

/// Pure normalizer enforcing official YouTube Studio & Data API v3 metadata constraints.
class YouTubeMetadataNormalizer {
  YouTubeMetadataNormalizer._();

  static const int maxTitleChars = 100;
  static const int maxDescriptionChars = 5000;
  static const int maxTagsTotalChars = 500;

  static const Map<String, String> categories = {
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

  static const Map<String, String> languages = {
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

  /// Determines whether a clip qualifies for YouTube Shorts optimization.
  static bool resolveIsShort(
    YouTubeVideoFormat format, {
    double durationSeconds = 0.0,
    int width = 0,
    int height = 0,
  }) {
    if (format == YouTubeVideoFormat.shorts) return true;
    if (format == YouTubeVideoFormat.standardVideo) return false;
    if (durationSeconds > 180.0) return false;
    if (width > 0 && height > 0 && width > height) return false;
    return true;
  }

  /// Resolves a user-entered language name or BCP-47 code to a valid Studio code.
  static String normalizeLanguageCode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (languages.containsKey(trimmed)) return trimmed;
    final lower = trimmed.toLowerCase();
    for (final entry in languages.entries) {
      if (entry.key.isNotEmpty &&
          (entry.key == lower || entry.value.toLowerCase().contains(lower))) {
        return entry.key;
      }
    }
    return '';
  }

  static YouTubeMetadataResult normalize({
    required String rawTitle,
    required String rawDescription,
    required List<String> rawTags,
    required String categoryId,
    required String seriesTitle,
    required int partIndex,
    required int totalParts,
    String playlistUrl = '',
    bool isShort = true,
    String defaultLanguage = '',
    String defaultAudioLanguage = '',
    String pinnedComment = '',
    bool containsSyntheticMedia = false,
    String source = 'gemini',
    String? note,
  }) {
    final cleanSeries =
        seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim().isEmpty
            ? 'Video'
            : seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim();

    var title = rawTitle.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (title.isEmpty) {
      final partTag = totalParts > 1 ? ' | Part $partIndex/$totalParts' : '';
      title = isShort ? '$cleanSeries$partTag #Shorts' : '$cleanSeries$partTag';
    }
    if (isShort && !title.toLowerCase().contains('#shorts')) {
      const suffix = ' #Shorts';
      if (title.length + suffix.length <= maxTitleChars) {
        title = '$title$suffix';
      } else {
        title =
            '${title.substring(0, maxTitleChars - suffix.length).trimRight()}$suffix';
      }
    }
    if (title.length > maxTitleChars) {
      title = title.substring(0, maxTitleChars).trimRight();
    }

    var desc = rawDescription.trim();
    if (desc.isEmpty) {
      final body = totalParts > 1
          ? 'Watch Part $partIndex of $totalParts from $cleanSeries!\nSubscribe for the next part.'
          : '$cleanSeries\nSubscribe for more videos!';
      desc = isShort ? '$body\n\n#Shorts #YouTubeShorts' : body;
    }
    if (playlistUrl.isNotEmpty && !desc.contains(playlistUrl)) {
      desc = '$desc\n\nFull Series Playlist: $playlistUrl';
    }
    if (isShort && !desc.toLowerCase().contains('#shorts')) {
      desc = '$desc\n#Shorts';
    }
    if (desc.length > maxDescriptionChars) {
      desc = desc.substring(0, maxDescriptionChars).trimRight();
    }

    final tags = <String>[];
    final seen = <String>{};
    var budget = 0;
    for (final raw in rawTags) {
      final clean =
          raw.replaceAll('#', '').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (clean.isEmpty || !seen.add(clean.toLowerCase())) continue;
      final cost = clean.length + (tags.isEmpty ? 0 : 1);
      if (budget + cost > maxTagsTotalChars) break;
      tags.add(clean);
      budget += cost;
    }
    if (isShort &&
        !seen.contains('shorts') &&
        budget + 7 <= maxTagsTotalChars) {
      tags.add('shorts');
    }

    final validCat = categories.containsKey(categoryId) ? categoryId : '24';
    final normLang = normalizeLanguageCode(defaultLanguage);
    final normAudLang = defaultAudioLanguage.trim().isNotEmpty
        ? normalizeLanguageCode(defaultAudioLanguage)
        : normLang;

    return YouTubeMetadataResult(
      title: title,
      description: desc,
      tags: tags,
      categoryId: validCat,
      defaultLanguage: normLang,
      defaultAudioLanguage: normAudLang,
      pinnedComment: pinnedComment.trim(),
      containsSyntheticMedia: containsSyntheticMedia,
      isShort: isShort,
      source: source,
      note: note,
    );
  }

  /// Smart template SEO builder when Gemini API key is unconfigured or unreachable.
  static YouTubeMetadataResult buildOfflineFallback({
    required String seriesTitle,
    required int partIndex,
    required int totalParts,
    required String niche,
    required String language,
    String audioLanguage = '',
    String playlistUrl = '',
    bool isShort = true,
  }) {
    final cleanSeries =
        seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim().isEmpty
            ? 'Video'
            : seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim();
    final isFinal = totalParts >= 2 && partIndex == totalParts;
    final hookTitle = totalParts > 1
        ? (isFinal
            ? '$cleanSeries — Finale Part $partIndex/$totalParts: The Ending'
            : '$cleanSeries — Part $partIndex/$totalParts • Wait For It')
        : '$cleanSeries | Full ${isShort ? "Short" : "Video"}';
    final nextLine = totalParts > 1
        ? (isFinal
            ? 'Thanks for watching the complete series! Share your reaction below.'
            : 'Part $partIndex of $totalParts — Subscribe so you do not miss Part ${partIndex + 1}!')
        : 'Subscribe for more high-quality uploads!';
    final nicheTag = niche.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final seriesTag = cleanSeries.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final tagsLine = isShort
        ? '#Shorts #${nicheTag.isEmpty ? "Viral" : nicheTag} #${seriesTag.isEmpty ? "Series" : seriesTag}'
        : '#${nicheTag.isEmpty ? "Entertainment" : nicheTag} #${seriesTag.isEmpty ? "Video" : seriesTag}';
    final langCode = normalizeLanguageCode(language);
    final rawTags = <String>[
      if (isShort) ...['shorts', 'youtubeshorts', 'viral shorts'],
      cleanSeries.toLowerCase(),
      totalParts > 1
          ? '${cleanSeries.toLowerCase()} part $partIndex'
          : '${cleanSeries.toLowerCase()} full video',
      niche.toLowerCase(),
      if (langCode.isNotEmpty) langCode else language.toLowerCase(),
    ];

    return normalize(
      rawTitle: hookTitle,
      rawDescription: '$cleanSeries\n$nextLine\n\n$tagsLine',
      rawTags: rawTags,
      categoryId: '24',
      seriesTitle: seriesTitle,
      partIndex: partIndex,
      totalParts: totalParts,
      playlistUrl: playlistUrl,
      isShort: isShort,
      defaultLanguage: langCode,
      defaultAudioLanguage: audioLanguage.isNotEmpty
          ? normalizeLanguageCode(audioLanguage)
          : langCode,
      pinnedComment: isFinal
          ? 'What did you think of the ending of $cleanSeries?'
          : 'Which moment from Part $partIndex was your favorite?',
      source: 'offline_fallback',
      note: 'Generated smart SEO template without Gemini API call.',
    );
  }
}
