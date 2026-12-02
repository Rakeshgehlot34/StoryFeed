import 'youtube_metadata_sanitizer.dart';

/// Builds copyright-safe generic hook titles, playlists, and topic labels
/// without exposing movie, series, actor, or raw filename terms.
class YouTubeMetadataHooks {
  const YouTubeMetadataHooks._();

  /// Derives a safe generic topic label without exposing blocked source names.
  static String safeTopicLabel(
    String seriesTitle, {
    String niche = 'Entertainment',
    Iterable<String> sourceNames = const [],
    Iterable<String> blockedTerms = const [],
    bool excludeMovieNames = true,
  }) {
    if (!excludeMovieNames) {
      final cleaned = seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim();
      return cleaned.isEmpty ? 'Video' : cleaned;
    }
    final blocked = YouTubeMetadataSanitizer.collectBlockedTerms(
      sourceNames: sourceNames,
      explicitBlockedTerms: blockedTerms,
    );
    var cleaned = YouTubeMetadataSanitizer.scrubText(
      seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim(),
      blocked,
    );
    if (cleaned.length < 3 || RegExp(r'^\d+$').hasMatch(cleaned)) {
      cleaned = '';
    }
    if (cleaned.isNotEmpty) return cleaned;
    final safeNiche = YouTubeMetadataSanitizer.scrubText(niche, blocked).trim();
    return safeNiche.isNotEmpty && safeNiche.toLowerCase() != 'entertainment'
        ? '$safeNiche Story'
        : 'Trending Story';
  }

  /// Derives a copyright-safe playlist title without movie or source names.
  static String deriveSafePlaylistTitle({
    required String seriesTitle,
    required String niche,
    bool excludeMovieNames = true,
  }) {
    if (!excludeMovieNames && seriesTitle.trim().isNotEmpty) {
      return '${seriesTitle.trim()} — Full Series';
    }
    final cleanNiche = YouTubeMetadataSanitizer.scrubText(
      niche.replaceAll(RegExp(r'[_-]+'), ' '),
      const [],
    ).trim();
    final topic = cleanNiche.isEmpty ? 'Trending Clips' : '$cleanNiche Clips';
    return '$topic — Full Series';
  }

  /// Builds a copyright-safe hook title without movie or filename leaks.
  static String safeHookTitle({
    required int partIndex,
    required int totalParts,
    required bool isShort,
    required bool excludeMovieNames,
    required String seriesTitle,
    required String niche,
    required List<String> blockedTerms,
  }) {
    final cleanSeries =
        seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim().isEmpty
            ? 'Video'
            : seriesTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim();
    final safeNiche =
        YouTubeMetadataSanitizer.scrubText(niche, blockedTerms).trim();
    final label = safeNiche.isEmpty ? 'Entertainment' : safeNiche;
    final isFinal = totalParts >= 2 && partIndex == totalParts;
    if (!excludeMovieNames) {
      if (totalParts > 1) {
        return isFinal
            ? '$cleanSeries — Finale Part $partIndex/$totalParts: The Ending'
            : '$cleanSeries — Part $partIndex/$totalParts • Wait For It';
      }
      return '$cleanSeries | Full ${isShort ? "Short" : "Video"}';
    }
    if (totalParts > 1) {
      return isFinal
          ? 'Finale Part $partIndex/$totalParts • Unbelievable Ending'
          : 'Part $partIndex/$totalParts • Wait For That Moment';
    }
    return isShort
        ? 'Watch Till The Very End 🔥'
        : '$label Highlight • Watch Till The End';
  }
}
