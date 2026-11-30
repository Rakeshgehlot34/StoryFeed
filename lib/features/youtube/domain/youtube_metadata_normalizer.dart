import 'models/youtube_publish_models.dart';

/// Enforces YouTube Data API v3 character quotas and `#Shorts` discoverability markers.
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
    '28': 'Science & Technology',
    '23': 'Comedy',
    '10': 'Music',
    '17': 'Sports',
  };

  /// Normalizes title, description, tags, and category ID cleanly inside YouTube caps.
  static YouTubeMetadataResult normalize({
    required String rawTitle,
    required String rawDescription,
    required List<String> rawTags,
    required String categoryId,
    required String seriesTitle,
    required int partIndex,
    required int totalParts,
    String playlistUrl = '',
    String source = 'gemini',
    String? note,
  }) {
    final cleanSeries = seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim();
    var title = rawTitle.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (title.isEmpty) {
      title =
          '${cleanSeries.isEmpty ? 'Short' : cleanSeries} | Part $partIndex/$totalParts #Shorts';
    }
    if (!title.toLowerCase().contains('#shorts')) {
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

    var description = rawDescription.trim();
    if (description.isEmpty) {
      description = 'Watch Part $partIndex of $totalParts from $cleanSeries!\n'
          'Subscribe so you never miss the next part.\n\n#Shorts #YouTubeShorts';
    }
    if (playlistUrl.isNotEmpty && !description.contains(playlistUrl)) {
      description = '$description\n\nFull Series Playlist: $playlistUrl';
    }
    if (!description.toLowerCase().contains('#shorts')) {
      description = '$description\n#Shorts';
    }
    if (description.length > maxDescriptionChars) {
      description = description.substring(0, maxDescriptionChars).trimRight();
    }

    final tags = <String>[];
    final seen = <String>{};
    var budget = 0;
    for (final raw in rawTags) {
      final cleanTag =
          raw.replaceAll('#', '').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleanTag.isEmpty || seen.contains(cleanTag.toLowerCase())) continue;
      final cost = cleanTag.length + (tags.isEmpty ? 0 : 1);
      if (budget + cost > maxTagsTotalChars) break;
      seen.add(cleanTag.toLowerCase());
      tags.add(cleanTag);
      budget += cost;
    }
    if (!seen.contains('shorts') && budget + 7 <= maxTagsTotalChars) {
      tags.add('shorts');
    }

    final validCat =
        categories.containsKey(categoryId.trim()) ? categoryId.trim() : '24';

    return YouTubeMetadataResult(
      title: title,
      description: description,
      tags: tags,
      categoryId: validCat,
      source: source,
      note: note,
    );
  }

  /// Generates smart SEO metadata locally without network/API dependency.
  static YouTubeMetadataResult buildOfflineFallback({
    required String seriesTitle,
    required int partIndex,
    required int totalParts,
    required String niche,
    required String language,
    String playlistUrl = '',
    String? note,
  }) {
    final cleanSeries = seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim();
    final baseSeries = cleanSeries.isEmpty ? 'StorySeries' : cleanSeries;
    final isFinal = totalParts >= 2 && partIndex == totalParts;

    final rawTitle = isFinal
        ? '$baseSeries — Finale Part $partIndex/$totalParts: The Ending #Shorts'
        : '$baseSeries — Part $partIndex/$totalParts • Wait For The Twist #Shorts';

    final ctaLine = isFinal
        ? 'Thank you for watching the complete series! Comment your favorite moment.'
        : 'Part $partIndex of $totalParts — Subscribe for Part ${partIndex + 1}!';

    final nicheTag = niche.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final seriesTag = baseSeries.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final rawDesc = '$baseSeries | Part $partIndex of $totalParts\n'
        '$ctaLine\n\n'
        '#Shorts #${nicheTag.isEmpty ? 'Entertainment' : nicheTag} #${seriesTag.isEmpty ? 'Series' : seriesTag}';

    final rawTags = <String>[
      'shorts',
      'youtubeshorts',
      baseSeries.toLowerCase(),
      '${baseSeries.toLowerCase()} part $partIndex',
      niche.toLowerCase().trim(),
      language.toLowerCase().trim(),
      'viral shorts',
      'storytelling',
    ];

    return normalize(
      rawTitle: rawTitle,
      rawDescription: rawDesc,
      rawTags: rawTags,
      categoryId: '24',
      seriesTitle: baseSeries,
      partIndex: partIndex,
      totalParts: totalParts,
      playlistUrl: playlistUrl,
      source: 'offline_fallback',
      note: note,
    );
  }
}
