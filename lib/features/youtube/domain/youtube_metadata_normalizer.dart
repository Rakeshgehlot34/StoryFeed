import 'models/youtube_publish_models.dart';
import 'youtube_metadata_hooks.dart';
import 'youtube_metadata_sanitizer.dart';

/// Pure normalizer enforcing official YouTube Studio & Data API v3 metadata constraints.
class YouTubeMetadataNormalizer {
  YouTubeMetadataNormalizer._();

  static const int maxTitleChars = 100;
  static const int maxDescriptionChars = 5000;
  static const int maxTagsTotalChars = 500;

  static const Map<String, String> categories = kYouTubeCategories;
  static const Map<String, String> languages = kYouTubeLanguages;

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
    bool excludeMovieNames = true,
    Iterable<String> sourceNames = const [],
    Iterable<String> blockedTerms = const [],
    String niche = 'Entertainment',
  }) {
    final blocked = excludeMovieNames
        ? YouTubeMetadataSanitizer.collectBlockedTerms(
            sourceNames: sourceNames,
            explicitBlockedTerms: blockedTerms,
          )
        : const <String>[];
    final cleanSeries = YouTubeMetadataHooks.safeTopicLabel(
      seriesTitle,
      niche: niche,
      sourceNames: sourceNames,
      blockedTerms: blockedTerms,
      excludeMovieNames: excludeMovieNames,
    );

    final preTitle = excludeMovieNames
        ? YouTubeMetadataSanitizer.scrubText(rawTitle, blocked)
        : rawTitle;
    var title = preTitle.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (YouTubeMetadataSanitizer.stripHashtags(title).isEmpty) {
      final partTag = totalParts > 1 ? ' | Part $partIndex/$totalParts' : '';
      final safeBase = excludeMovieNames
          ? (totalParts > 1 ? 'Wait For That Twist' : 'Watch Till The Very End')
          : cleanSeries;
      title = isShort ? '$safeBase$partTag #Shorts' : '$safeBase$partTag';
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

    var desc = (excludeMovieNames
            ? YouTubeMetadataSanitizer.scrubText(rawDescription, blocked)
            : rawDescription)
        .trim();
    if (YouTubeMetadataSanitizer.stripHashtags(desc).isEmpty) {
      final body = totalParts > 1
          ? (excludeMovieNames
              ? 'Watch Part $partIndex of $totalParts! Wait for the unexpected twist.\nSubscribe so you do not miss the next part.'
              : 'Watch Part $partIndex of $totalParts from $cleanSeries!\nSubscribe for the next part.')
          : (excludeMovieNames
              ? 'Watch till the very end!\nSubscribe for more videos!'
              : '$cleanSeries\nSubscribe for more videos!');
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
    void tryAddTag(String raw) {
      final clean =
          raw.replaceAll('#', '').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (clean.isEmpty) return;
      if (excludeMovieNames &&
          YouTubeMetadataSanitizer.isBlockedTag(clean, blocked)) {
        return;
      }
      if (!seen.add(clean.toLowerCase())) return;
      final cost = clean.length + (tags.isEmpty ? 0 : 1);
      if (budget + cost > maxTagsTotalChars) return;
      tags.add(clean);
      budget += cost;
    }

    for (final raw in rawTags) {
      tryAddTag(raw);
    }
    if (isShort) tryAddTag('shorts');
    if (tags.length < 3 && excludeMovieNames) {
      for (final g in [
        if (isShort) ...['youtubeshorts', 'viral shorts'],
        'trending',
        'must watch',
        'storytime',
      ]) {
        tryAddTag(g);
      }
    }

    final validCat = categories.containsKey(categoryId) ? categoryId : '24';
    final normLang = normalizeLanguageCode(defaultLanguage);
    final normAudLang = defaultAudioLanguage.trim().isNotEmpty
        ? normalizeLanguageCode(defaultAudioLanguage)
        : normLang;
    final cleanPinned = (excludeMovieNames
            ? YouTubeMetadataSanitizer.scrubText(pinnedComment, blocked)
            : pinnedComment)
        .trim();

    return YouTubeMetadataResult(
      title: title,
      description: desc,
      tags: tags,
      categoryId: validCat,
      defaultLanguage: normLang,
      defaultAudioLanguage: normAudLang,
      pinnedComment: cleanPinned,
      detectedMediaNames: blocked,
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
    bool excludeMovieNames = true,
    Iterable<String> sourceNames = const [],
    Iterable<String> blockedTerms = const [],
  }) {
    final blocked = excludeMovieNames
        ? YouTubeMetadataSanitizer.collectBlockedTerms(
            sourceNames: sourceNames,
            explicitBlockedTerms: blockedTerms,
          )
        : const <String>[];
    final cleanSeries = excludeMovieNames
        ? ''
        : (seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim().isEmpty
            ? 'Video'
            : seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim());
    final isFinal = totalParts >= 2 && partIndex == totalParts;
    final nicheClean =
        YouTubeMetadataSanitizer.scrubText(niche, blocked).trim();
    final safeNiche = nicheClean.isEmpty ? 'Entertainment' : nicheClean;
    final hookTitle = YouTubeMetadataHooks.safeHookTitle(
      partIndex: partIndex,
      totalParts: totalParts,
      isShort: isShort,
      excludeMovieNames: excludeMovieNames,
      seriesTitle: seriesTitle,
      niche: safeNiche,
      blockedTerms: blocked,
    );
    final nextLine = totalParts > 1
        ? (isFinal
            ? 'Thanks for watching the complete series! Share your reaction below.'
            : 'Part $partIndex of $totalParts — Subscribe so you do not miss Part ${partIndex + 1}!')
        : 'Subscribe for more high-quality uploads!';
    final nicheTag = safeNiche.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final seriesTag = cleanSeries.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final tagsLine = isShort
        ? '#Shorts #${nicheTag.isEmpty ? "Viral" : nicheTag} #${!excludeMovieNames && seriesTag.isNotEmpty ? seriesTag : "MustWatch"}'
        : '#${nicheTag.isEmpty ? "Entertainment" : nicheTag} #${!excludeMovieNames && seriesTag.isNotEmpty ? seriesTag : "StoryTime"}';
    final langCode = normalizeLanguageCode(language);
    final rawTags = <String>[
      if (isShort) ...['shorts', 'youtubeshorts', 'viral shorts'],
      if (!excludeMovieNames) ...[
        cleanSeries.toLowerCase(),
        totalParts > 1
            ? '${cleanSeries.toLowerCase()} part $partIndex'
            : '${cleanSeries.toLowerCase()} full video',
      ] else ...[
        'trending',
        'must watch',
        'plot twist',
        'storytelling',
      ],
      safeNiche.toLowerCase(),
      if (langCode.isNotEmpty) langCode else language.toLowerCase(),
    ];

    return normalize(
      rawTitle: hookTitle,
      rawDescription: excludeMovieNames
          ? '$nextLine\n\n$tagsLine'
          : '$cleanSeries\n$nextLine\n\n$tagsLine',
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
          ? 'What did you think of that ending?'
          : 'Which moment from Part $partIndex was your favorite?',
      source: 'offline_fallback',
      note: 'Generated smart SEO template without Gemini API call.',
      excludeMovieNames: excludeMovieNames,
      sourceNames: sourceNames,
      blockedTerms: blockedTerms,
      niche: safeNiche,
    );
  }
}
