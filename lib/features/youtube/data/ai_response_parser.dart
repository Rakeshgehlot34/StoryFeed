import 'dart:convert';

/// Parsed structured metadata returned from any supported AI provider.
typedef AiParsedMetadata = ({
  String title,
  String description,
  List<String> tags,
  String categoryId,
  String defaultLanguage,
  String defaultAudioLanguage,
  String pinnedComment,
  bool containsSyntheticMedia,
  List<String> detectedMediaNames,
});

/// Tolerant response parsers for Gemini native and OpenAI-compatible JSON outputs.
class AiResponseParser {
  AiResponseParser._();

  static AiParsedMetadata parseGeminiResponse(String rawBody) {
    final root = jsonDecode(rawBody);
    if (root is! Map) throw const FormatException('Invalid Gemini root.');
    final candidates = root['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      throw const FormatException('Gemini returned no candidates.');
    }
    final first = candidates.first;
    final content = first is Map ? first['content'] : null;
    final parts = content is Map ? content['parts'] : null;
    if (parts is! List || parts.isEmpty) {
      throw const FormatException('Gemini content missing parts.');
    }
    final text = parts.first is Map ? parts.first['text'] as String? ?? '' : '';
    return _decodeMetadataMap(_extractJsonMap(text));
  }

  static AiParsedMetadata parseOpenAiCompatResponse(String rawBody) {
    final root = jsonDecode(rawBody);
    if (root is! Map) throw const FormatException('Invalid AI JSON.');
    final choices = root['choices'];
    if (choices is! List || choices.isEmpty) {
      throw const FormatException('AI returned no choices.');
    }
    final msg = choices.first is Map ? choices.first['message'] : null;
    final text = msg is Map ? msg['content']?.toString() ?? '' : '';
    return _decodeMetadataMap(_extractJsonMap(text));
  }

  static Map<String, Object?> _extractJsonMap(String rawText) {
    var txt = rawText.trim();
    if (txt.startsWith('```')) {
      txt = txt.replaceFirst(
        RegExp(r'^```(?:json)?\s*', caseSensitive: false),
        '',
      );
      txt = txt.replaceFirst(RegExp(r'\s*```$'), '');
    }
    try {
      final d = jsonDecode(txt);
      if (d is Map) return Map<String, Object?>.from(d);
    } catch (_) {}
    final match = RegExp(r'\{[\s\S]*\}').firstMatch(txt);
    if (match != null) {
      final d = jsonDecode(match.group(0)!); // safe: regex match non-null
      if (d is Map) return Map<String, Object?>.from(d);
    }
    throw const FormatException('AI response missing valid JSON object.');
  }

  static AiParsedMetadata _decodeMetadataMap(Map<String, Object?> decoded) {
    final rawTags = decoded['tags'];
    final rawDetected = decoded['detectedMediaNames'];
    return (
      title: decoded['title']?.toString() ?? '',
      description: decoded['description']?.toString() ?? '',
      tags: rawTags is List
          ? rawTags.map((e) => e.toString()).toList()
          : const [],
      categoryId: decoded['categoryId']?.toString() ?? '24',
      defaultLanguage: decoded['defaultLanguage']?.toString() ?? '',
      defaultAudioLanguage: decoded['defaultAudioLanguage']?.toString() ?? '',
      pinnedComment: decoded['pinnedComment']?.toString() ?? '',
      containsSyntheticMedia:
          decoded['containsSyntheticMedia'] as bool? ?? false,
      detectedMediaNames: rawDetected is List
          ? rawDetected
              .map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList()
          : const [],
    );
  }
}
