"""Anti-copyright / no-movie-name sanitizer for Web Tester YouTube metadata."""

import re

SAFE_GENERIC_WORDS = frozenset({
    "the", "a", "an", "of", "in", "on", "at", "to", "for", "and", "or", "by",
    "with", "from", "is", "it", "my", "our", "this", "that", "you", "your",
    "part", "parts", "ep", "episode", "episodes", "clip", "clips", "video",
    "videos", "short", "shorts", "reel", "reels", "story", "storyfeed",
    "storytime", "series", "full", "scene", "scenes", "moment", "moments",
    "highlight", "highlights", "final", "finale", "ending", "twist", "action",
    "drama", "comedy", "thriller", "horror", "suspense", "emotional", "emotion",
    "motivational", "motivation", "romance", "love", "revenge", "mystery",
    "gaming", "tech", "music", "entertainment", "vlog", "news", "sports",
    "viral", "trending", "watch", "wait", "must", "new", "best", "top",
    "official", "audio", "language", "english", "hindi", "tamil", "telugu",
    "malayalam", "kannada", "spanish", "french", "hd", "uhd", "4k", "2k",
    "1080p", "720p", "480p", "360p", "mp4", "mkv", "mov", "webm", "avi",
    "m4v", "local", "folder", "output", "outputs", "split", "unsplit",
    "shortsseries", "youtubeshorts", "viralshorts", "status",
})

BLOCKED_SINGLE_TAGS = frozenset({
    "movie", "movies", "film", "films", "cinema", "webseries", "web series",
    "novel", "novels", "audiobook", "bollywood", "tollywood", "kollywood",
    "hollywood", "netflix", "prime video", "amazon prime", "hotstar",
})

RELEASE_NOISE_RE = re.compile(
    r"\b(?:"
    r"hindi\s+dubbed\s+(?:full\s+)?(?:movie|web\s*series|series|show)|tamil\s+full\s+movie|"
    r"telugu\s+full\s+movie|malayalam\s+full\s+movie|kannada\s+full\s+movie|"
    r"dubbed\s+(?:movie|web\s*series|series)|full\s+(?:movie|web\s*series|episode|novel|audiobook)|"
    r"new\s+(?:movie|web\s*series|novel)(?:\s+\d{4})?|"
    r"movie\s+(?:scene|clip|recap|explained|review|summary)|recap\s+movie|film\s+(?:scene|recap|explained)|"
    r"web\s*series(?:\s+(?:scene|clip|recap|explained|summary|episode|review))?|"
    r"(?:light\s+|web\s+)?novels?(?:\s+(?:summary|recap|explained|review|chapter))?|"
    r"book\s+summary|audio\s*books?|anime\s+(?:recap|explained)|"
    r"tv\s+shows?|ott\s+series|full\s+episodes?|season\s+\d+(?:\s+episode\s+\d+)?|episode\s+\d+|"
    r"movies?|films?|manhwas?|mangas?|k[- ]?dramas?|c[- ]?dramas?|"
    r"official\s+trailer|official\s+teaser|"
    r"web[- ]?dl|webrip|hdrip|blu[- ]?ray|brrip|dvdrip|camrip|predvd|"
    r"x264|x265|hevc|hdts|1080p|720p|480p"
    r")\b",
    flags=re.IGNORECASE,
)

BLOCKED_MEDIA_HASHTAG_RE = re.compile(
    r"#(?:movies?|films?|cinema|webseries|tvseries|tvshow|"
    r"novels?|lightnovels?|webnovels?|audiobooks?|"
    r"manhwa|manga|kdrama|cdrama|anime|"
    r"movierecap|moviescene|movieclip|webseriesexplained|fullepisode|"
    r"tollywood|bollywood|kollywood|hollywood|mollywood|sandalwood|"
    r"netflix|primevideo|hotstar|jiocinema|zee5|sonyliv)\b",
    flags=re.IGNORECASE,
)


def _is_four_digit_year(tok: str) -> bool:
    return bool(re.match(r"^(?:19|20)\d{2}$", tok))


def _is_safe_or_year(tok: str) -> bool:
    low = tok.lower()
    return low in SAFE_GENERIC_WORDS or low.isdigit()


def _is_distinctive_word(tok: str) -> bool:
    if _is_safe_or_year(tok):
        return False
    letters = re.sub(r"[^a-zA-Z]", "", tok)
    if len(letters) >= 4:
        return True
    return len(tok) >= 3 and tok == tok.upper()


def _add_candidates(raw: str, out: set):
    clean = str(raw or "").strip()
    if not clean:
        return
    clean = re.sub(r"\.(?:mp4|mov|mkv|webm|avi|m4v|ts|flv)$", "", clean, flags=re.I)
    clean = re.sub(r"_part_\d+(?:_short)?(?:_\d+)?$", "", clean, flags=re.I)
    clean = re.sub(r"_\d{8,}$", "", clean)
    clean = re.sub(r"[()\[\]{}]+", " ", clean)
    clean = re.sub(r"[_.+\-]+", " ", clean)
    clean = re.sub(r"\s+", " ", clean).strip()
    if not clean:
        return

    words = [w for w in clean.split(" ") if w]
    if not words or not any(not _is_safe_or_year(w) for w in words):
        return

    if len(clean) >= 3:
        out.add(clean)

    no_year = [w for w in words if not _is_four_digit_year(w)]
    if no_year:
        ny_phrase = " ".join(no_year)
        if len(ny_phrase) >= 3 and any(not _is_safe_or_year(w) for w in no_year):
            out.add(ny_phrase)
        ny_compact = re.sub(r"[^a-zA-Z0-9]", "", ny_phrase)
        if len(ny_compact) >= 5:
            out.add(ny_compact)

    full_compact = re.sub(r"[^a-zA-Z0-9]", "", clean)
    if len(full_compact) >= 5:
        out.add(full_compact)

    for idx, w in enumerate(no_year):
        if _is_distinctive_word(w):
            out.add(w)
        if (
            idx + 1 < len(no_year)
            and w.lower() not in SAFE_GENERIC_WORDS
            and re.match(r"^(?:\d{1,2}|II|III|IV)$", no_year[idx + 1], flags=re.I)
        ):
            out.add(f"{w} {no_year[idx + 1]}")


def collect_blocked_terms(source_names=None, explicit_blocked_terms=None) -> list:
    terms = set()
    for raw in source_names or ():
        _add_candidates(raw, terms)
    for raw in explicit_blocked_terms or ():
        _add_candidates(raw, terms)
    return sorted(terms, key=len, reverse=True)


def scrub_text(text: str, blocked_terms: list, *, strip_release_tags: bool = True) -> str:
    out = str(text or "")
    if not out.strip():
        return ""
    for term in blocked_terms or ():
        words = [re.escape(w) for w in re.split(r"[\s_.\-]+", term) if w]
        if not words:
            continue
        compact = re.sub(r"[^a-zA-Z0-9]", "", term)
        if len(compact) >= 3:
            out = re.sub(rf"#{re.escape(compact)}(?:\d{{4}})?\b", " ", out, flags=re.I)
            out = re.sub(rf"\b{re.escape(compact)}\b", " ", out, flags=re.I)
        sep_joined = r"[\s_.\-]*".join(words)
        out = re.sub(
            rf"(?:^|(?<=[^a-zA-Z0-9])){sep_joined}(?:\s*[\(\[]?(?:19|20)\d{{2}}[\)\]]?)?(?=$|[^a-zA-Z0-9])",
            " ",
            out,
            flags=re.I,
        )
    if strip_release_tags:
        out = BLOCKED_MEDIA_HASHTAG_RE.sub(" ", out)
        out = RELEASE_NOISE_RE.sub(" ", out)
    return _cleanup_punctuation(out)


def _cleanup_punctuation(text: str) -> str:
    out = re.sub(r"\(\s*(?:(?:19|20)\d{2})?\s*\)", " ", text)
    out = re.sub(r"\[\s*(?:(?:19|20)\d{2})?\s*\]", " ", out)
    out = re.sub(r"\bPart\s+(\d+)\s*:\s*[-—–:|•,\s]*Part\s+\1\s*:", r"Part \1:", out, flags=re.I)
    out = re.sub(r"\bPart\s+\d+(?:/\d+)?\s*[-—–:|•,]+\s*(?=#|$)", " ", out, flags=re.I)
    out = re.sub(r"\s*[-—–:|•,/]+\s+(?=#)", " ", out)
    out = re.sub(r"\s*[:|•—–-]{2,}\s*", " — ", out)
    out = re.sub(r"([:|•—–-])\s*([:|•—–-])", r"\1 ", out)

    cleaned = []
    for raw_line in out.split("\n"):
        line = re.sub(r"[ \t]+", " ", raw_line).strip()
        line = re.sub(r"^[\s\-—–:|•,/]+", "", line)
        line = re.sub(r"[\s\-—–:|•,/]+$", "", line)
        line = re.sub(r"^Part\s+\d+\s*:\s*$", "", line, flags=re.I)
        if line:
            cleaned.append(line)
    return "\n".join(cleaned).strip()


def strip_hashtags(text: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"#[a-zA-Z0-9_]+", " ", str(text or ""))).strip()


def is_blocked_tag(tag: str, blocked_terms: list, *, strip_release_tags: bool = True) -> bool:
    norm = re.sub(r"[\s_.\-]+", " ", str(tag or "").replace("#", "")).strip().lower()
    if not norm:
        return True
    compact = re.sub(r"[^a-z0-9]", "", norm)
    if strip_release_tags and (RELEASE_NOISE_RE.search(norm) or norm in BLOCKED_SINGLE_TAGS):
        return True
    for term in blocked_terms or ():
        low = term.lower()
        comp_t = re.sub(r"[^a-z0-9]", "", low)
        if len(comp_t) >= 4 and comp_t in compact:
            return True
        esc = re.escape(low)
        if re.search(rf"(?:^|\b){esc}(?:\b|$)", norm, flags=re.I):
            return True
    return False


def derive_safe_playlist_title(series_title: str = "", niche: str = "Entertainment", *, exclude_movie_names: bool = True, source_names=None, blocked_terms=None) -> str:
    if not exclude_movie_names and str(series_title or "").strip():
        return f"{str(series_title).strip()} — Full Series"
    blocked = collect_blocked_terms(source_names=source_names, explicit_blocked_terms=blocked_terms)
    cleaned = scrub_text(re.sub(r"[_-]+", " ", str(series_title or "")).strip(), blocked)
    if cleaned and len(cleaned) >= 3 and not cleaned.isdigit():
        return f"{cleaned} — Full Series"
    clean_niche = scrub_text(re.sub(r"[_-]+", " ", str(niche or "Entertainment")), blocked).strip()
    topic = f"{clean_niche} Clips" if clean_niche else "Trending Clips"
    return f"{topic} — Full Series"

