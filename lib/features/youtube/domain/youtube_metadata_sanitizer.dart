/// Deterministic copyright-safe scrubber that strips movie, web-series, actor,
/// rip/release, and raw filename/folder names from YouTube metadata fields.
class YouTubeMetadataSanitizer {
  const YouTubeMetadataSanitizer._();

  static final Set<
      String> _safeGenericWords = ('the a an of in on at to for and or by with from is it my our this that '
          'you your part parts ep episode episodes clip clips video videos short '
          'shorts reel reels story storyfeed storytime series full scene scenes '
          'moment moments highlight highlights final finale ending twist action '
          'drama comedy thriller horror suspense emotional emotion motivational '
          'motivation romance love revenge mystery gaming tech music entertainment '
          'vlog news sports viral trending watch wait must new best top official '
          'audio language english hindi tamil telugu malayalam kannada spanish '
          'french hd uhd 4k 2k 1080p 720p 480p 360p mp4 mkv mov webm avi m4v local '
          'folder output outputs split unsplit shortsseries youtubeshorts '
          'viralshorts status')
      .split(' ')
      .toSet();

  static const Set<String> _blockedSingleTags = {
    'movie',
    'movies',
    'film',
    'films',
    'cinema',
    'webseries',
    'web series',
    'novel',
    'novels',
    'audiobook',
    'bollywood',
    'tollywood',
    'kollywood',
    'hollywood',
    'netflix',
    'prime video',
    'amazon prime',
    'hotstar',
  };

  static final RegExp _releaseNoisePattern = RegExp(
    r'\b(?:'
    r'hindi\s+dubbed\s+(?:full\s+)?(?:movie|web\s*series|series|show)|tamil\s+full\s+movie|'
    r'telugu\s+full\s+movie|malayalam\s+full\s+movie|kannada\s+full\s+movie|'
    r'dubbed\s+(?:movie|web\s*series|series)|full\s+(?:movie|web\s*series|episode|novel|audiobook)|'
    r'new\s+(?:movie|web\s*series|novel)(?:\s+\d{4})?|'
    r'movie\s+(?:scene|clip|recap|explained|review|summary)|recap\s+movie|film\s+(?:scene|recap|explained)|'
    r'web\s*series(?:\s+(?:scene|clip|recap|explained|summary|episode|review))?|'
    r'(?:light\s+|web\s+)?novels?(?:\s+(?:summary|recap|explained|review|chapter))?|'
    r'book\s+summary|audio\s*books?|anime\s+(?:recap|explained)|'
    r'tv\s+shows?|ott\s+series|full\s+episodes?|season\s+\d+(?:\s+episode\s+\d+)?|episode\s+\d+|'
    r'movies?|films?|manhwas?|mangas?|k[- ]?dramas?|c[- ]?dramas?|'
    r'official\s+trailer|official\s+teaser|'
    r'web[- ]?dl|webrip|hdrip|blu[- ]?ray|brrip|dvdrip|camrip|predvd|'
    r'x264|x265|hevc|hdts|1080p|720p|480p'
    r')\b',
    caseSensitive: false,
  );

  static final RegExp _blockedMediaHashtagPattern = RegExp(
    r'#(?:[a-zA-Z0-9_]*\b)?(?:'
    r'movies?|films?|cinema|webseries|tvseries|tvshow|'
    r'novels?|lightnovels?|webnovels?|audiobooks?|manhwa|manga|kdrama|cdrama|anime|'
    r'movierecap|moviescene|movieclip|webseriesexplained|fullepisode|'
    r'tollywood|bollywood|kollywood|hollywood|mollywood|sandalwood|'
    r'netflix|primevideo|hotstar|jiocinema|zee5|sonyliv)\b',
    caseSensitive: false,
  );

  /// Extracts cleaned phrase variants that look like source/movie/series names.
  static List<String> collectBlockedTerms({
    Iterable<String> sourceNames = const [],
    Iterable<String> explicitBlockedTerms = const [],
  }) {
    final terms = <String>{};
    for (final raw in sourceNames) {
      _addSourceCandidates(raw, terms, includeSingleWords: true);
    }
    for (final raw in explicitBlockedTerms) {
      _addSourceCandidates(raw, terms, includeSingleWords: true);
    }
    final list = terms.toList()..sort((a, b) => b.length.compareTo(a.length));
    return list;
  }

  static void _addSourceCandidates(
    String raw,
    Set<String> out, {
    required bool includeSingleWords,
  }) {
    var clean = raw.trim();
    if (clean.isEmpty) return;
    clean = clean
        .replaceFirst(
          RegExp(
            r'\.(?:mp4|mov|mkv|webm|avi|m4v|ts|flv)$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceFirst(
          RegExp(r'_part_\d+(?:_short)?(?:_\d+)?$', caseSensitive: false),
          '',
        )
        .replaceFirst(RegExp(r'_\d{8,}$'), '')
        .replaceAll(RegExp(r'[()\[\]{}]+'), ' ')
        .replaceAll(RegExp(r'[_.+\-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty) return;

    final rawWords = clean.split(' ').where((w) => w.isNotEmpty).toList();
    if (rawWords.isEmpty) return;

    final hasNonGenericWord = rawWords.any((w) => !_isSafeOrYearToken(w));
    if (!hasNonGenericWord) return;

    if (clean.length >= 3) out.add(clean);

    final noYearWords = rawWords.where((w) => !_isFourDigitYear(w)).toList();
    if (noYearWords.isNotEmpty) {
      final noYear = noYearWords.join(' ');
      if (noYear.length >= 3 &&
          noYearWords.any((w) => !_isSafeOrYearToken(w))) {
        out.add(noYear);
      }
      final joined = noYearWords.join().replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      if (joined.length >= 5) out.add(joined);
    }

    final joinedWithYear = clean.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    if (joinedWithYear.length >= 5) out.add(joinedWithYear);

    if (!includeSingleWords) return;
    for (var i = 0; i < noYearWords.length; i++) {
      final w = noYearWords[i];
      if (_isDistinctiveWord(w)) out.add(w);
      if (i + 1 < noYearWords.length &&
          !_safeGenericWords.contains(w.toLowerCase()) &&
          RegExp(r'^(?:\d{1,2}|II|III|IV)$', caseSensitive: false)
              .hasMatch(noYearWords[i + 1])) {
        out.add('$w ${noYearWords[i + 1]}');
      }
    }
  }

  static bool _isFourDigitYear(String token) =>
      RegExp(r'^(?:19|20)\d{2}$').hasMatch(token);

  static bool _isSafeOrYearToken(String token) {
    final lower = token.toLowerCase();
    return _safeGenericWords.contains(lower) ||
        RegExp(r'^\d+$').hasMatch(lower);
  }

  static bool _isDistinctiveWord(String token) {
    if (_isSafeOrYearToken(token)) return false;
    final lettersOnly = token.replaceAll(RegExp(r'[^a-zA-Z]'), '');
    if (lettersOnly.length >= 4) return true;
    return token.length >= 3 && token == token.toUpperCase();
  }

  /// Strips hashtags, spaced/joined blocked titles, and piracy/release noise.
  static String scrubText(
    String input,
    List<String> blockedTerms, {
    bool stripReleaseTags = true,
  }) {
    var out = input;
    if (out.trim().isEmpty) return '';

    for (final term in blockedTerms) {
      final words = term
          .split(RegExp(r'[\s_.\-]+'))
          .where((w) => w.isNotEmpty)
          .map(RegExp.escape)
          .toList();
      if (words.isEmpty) continue;

      final compact = term.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      if (compact.length >= 3) {
        out = out.replaceAll(
          RegExp(
            '#${RegExp.escape(compact)}(?:\\d{4})?\\b',
            caseSensitive: false,
          ),
          ' ',
        );
        out = out.replaceAll(
          RegExp('\\b${RegExp.escape(compact)}\\b', caseSensitive: false),
          ' ',
        );
      }
      final sepJoined = words.join(r'[\s_.\-]*');
      out = out.replaceAll(
        RegExp(
          '(?:^|(?<=[^a-zA-Z0-9]))$sepJoined(?:\\s*[\\(\\[]?(?:19|20)\\d{2}[\\)\\]]?)?(?=\$|[^a-zA-Z0-9])',
          caseSensitive: false,
        ),
        ' ',
      );
    }

    if (stripReleaseTags) {
      out = out.replaceAll(_blockedMediaHashtagPattern, ' ');
      out = out.replaceAll(_releaseNoisePattern, ' ');
    }

    return _cleanupPunctuation(out);
  }

  static String _cleanupPunctuation(String text) {
    var out = text.replaceAll(RegExp(r'[<>]+'), '');
    out = out.replaceAll(RegExp(r'\(\s*(?:(?:19|20)\d{2})?\s*\)'), ' ');
    out = out.replaceAll(RegExp(r'\[\s*(?:(?:19|20)\d{2})?\s*\]'), ' ');
    out = out.replaceAllMapped(
      RegExp(
        r'\bPart\s+(\d+)\s*:\s*[-—–:|•,\s]*Part\s+\1\s*:',
        caseSensitive: false,
      ),
      (m) => 'Part ${m.group(1)}:',
    );
    out = out.replaceAll(
      RegExp(
        r'\bPart\s+\d+(?:/\d+)?\s*[-—–:|•,]+\s*(?=#|$)',
        caseSensitive: false,
      ),
      ' ',
    );
    out = out.replaceAll(RegExp(r'\s*[-—–:|•,/]+\s+(?=#)'), ' ');
    out = out.replaceAll(RegExp(r'\s*[:|•—–-]{2,}\s*'), ' — ');
    out = out.replaceAllMapped(
      RegExp(r'([:|•—–-])\s*([:|•—–-])'),
      (m) => '${m.group(1)} ',
    );

    final cleanedLines = <String>[];
    for (final rawLine in out.split('\n')) {
      var line = rawLine.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
      line = line.replaceFirst(RegExp(r'^[\s\-—–:|•,/]+'), '');
      line = line.replaceFirst(RegExp(r'[\s\-—–:|•,/]+$'), '');
      line = line.replaceAll(
        RegExp(r'^Part\s+\d+\s*:\s*$', caseSensitive: false),
        '',
      );
      if (line.isNotEmpty) cleanedLines.add(line);
    }
    return cleanedLines.join('\n').trim();
  }

  /// Strips hashtags so callers can check if meaningful non-tag prose remains.
  static String stripHashtags(String text) => text
      .replaceAll(RegExp(r'#[a-zA-Z0-9_]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Returns true when [tag] contains a blocked movie/source term or rip token.
  static bool isBlockedTag(
    String tag,
    List<String> blockedTerms, {
    bool stripReleaseTags = true,
  }) {
    final normalized = tag
        .replaceAll('#', '')
        .replaceAll(RegExp(r'[\s_.\-]+'), ' ')
        .trim()
        .toLowerCase();
    if (normalized.isEmpty) return true;
    final compact = normalized.replaceAll(RegExp(r'[^a-z0-9]'), '');

    if (stripReleaseTags &&
        (_releaseNoisePattern.hasMatch(normalized) ||
            _blockedSingleTags.contains(normalized))) {
      return true;
    }

    for (final term in blockedTerms) {
      final lowTerm = term.toLowerCase();
      final compactTerm = lowTerm.replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (compactTerm.length >= 4 && compact.contains(compactTerm)) {
        return true;
      }
      final esc = RegExp.escape(lowTerm);
      if (RegExp('(?:^|\\b)$esc(?:\\b|\$)', caseSensitive: false)
          .hasMatch(normalized)) {
        return true;
      }
    }
    return false;
  }
}
