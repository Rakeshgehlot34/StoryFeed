/// Tracks runtime validity/exhaustion of an individual Gemini API key.
enum GeminiKeyStatus {
  active,
  exhausted,
  expired;

  static GeminiKeyStatus fromName(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    for (final v in GeminiKeyStatus.values) {
      if (v.name == clean) return v;
    }
    return GeminiKeyStatus.active;
  }

  String get label => switch (this) {
        GeminiKeyStatus.active => 'Ready',
        GeminiKeyStatus.exhausted => 'Quota Used',
        GeminiKeyStatus.expired => 'Expired / Invalid',
      };
}

/// Persisted health state for a single Gemini API key until explicitly reset.
class GeminiKeyState {
  final GeminiKeyStatus status;
  final String reason;
  final int updatedAtEpochMs;

  const GeminiKeyState({
    this.status = GeminiKeyStatus.active,
    this.reason = '',
    this.updatedAtEpochMs = 0,
  });

  bool get isBlocked => status != GeminiKeyStatus.active;

  Map<String, Object?> toJson() => {
        'status': status.name,
        'reason': reason,
        'updatedAtEpochMs': updatedAtEpochMs,
      };

  factory GeminiKeyState.fromJson(Map<String, Object?> json) => GeminiKeyState(
        status: GeminiKeyStatus.fromName(json['status'] as String?),
        reason: json['reason'] as String? ?? '',
        updatedAtEpochMs: (json['updatedAtEpochMs'] as num?)?.toInt() ?? 0,
      );
}

/// Pure parsing, masking, and HTTP error classification utilities for Gemini API keys.
class GeminiKeyPoolHelper {
  const GeminiKeyPoolHelper._();

  /// Parses one or more comma/newline/semicolon-separated keys into a deduplicated list.
  static List<String> parseKeys(String raw) {
    final out = <String>[];
    final seen = <String>{};
    for (final part in raw.split(RegExp(r'[\r\n,;]+'))) {
      final clean = part.trim();
      if (clean.isNotEmpty && seen.add(clean)) {
        out.add(clean);
      }
    }
    return out;
  }

  /// Combines explicit list entries and legacy single/delimited key string cleanly.
  static List<String> mergeKeys(List<String> keys, String singleRaw) {
    final out = <String>[];
    final seen = <String>{};
    for (final entry in [...keys, ...parseKeys(singleRaw)]) {
      final clean = entry.trim();
      if (clean.isNotEmpty && seen.add(clean)) {
        out.add(clean);
      }
    }
    return out;
  }

  /// Masks an API key for safe display in settings and status banners.
  static String maskKey(String key) {
    final clean = key.trim();
    if (clean.isEmpty) return '';
    if (clean.length <= 8) return '${clean.substring(0, 2)}***';
    return '${clean.substring(0, 4)}...${clean.substring(clean.length - 4)}';
  }

  /// Classifies whether an API error means the key is expired/invalid vs quota-exhausted.
  static GeminiKeyStatus? classifyFailure({
    int? statusCode,
    required String message,
  }) {
    final lower = message.toLowerCase();
    if (statusCode == 429 ||
        lower.contains('resource_exhausted') ||
        lower.contains('quota') ||
        lower.contains('rate limit') ||
        lower.contains('too many requests')) {
      return GeminiKeyStatus.exhausted;
    }
    if (statusCode == 400 ||
        statusCode == 401 ||
        statusCode == 403 ||
        lower.contains('expired') ||
        lower.contains('api_key_invalid') ||
        lower.contains('api key not valid') ||
        lower.contains('permission_denied') ||
        lower.contains('unauthorized')) {
      return GeminiKeyStatus.expired;
    }
    return null;
  }
}
