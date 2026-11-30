import 'dart:convert';
import 'dart:io';

import '../../processing/domain/video_processor.dart';
import '../../screenshot/domain/models/screenshot_config.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';

/// Generates reach-optimized YouTube Shorts metadata using Google Gemini multimodal API
/// (analyzing clip keyframes via [VideoProcessor] without importing FFmpeg directly)
/// with deterministic offline fallback when disconnected or without an API key.
class GeminiMetadataService {
  final VideoProcessor videoProcessor;
  final String geminiBaseUrl;
  final String model;

  const GeminiMetadataService({
    required this.videoProcessor,
    this.geminiBaseUrl = 'https://generativelanguage.googleapis.com/v1beta',
    this.model = 'gemini-2.5-flash',
  });

  /// Produces SEO title, description, tags, and categoryId for a single exported Short.
  Future<YouTubeMetadataResult> generateForClip({
    required String geminiApiKey,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    String playlistUrl = '',
    String previousTitle = '',
  }) async {
    final cleanKey = geminiApiKey.trim();
    if (cleanKey.isEmpty) {
      return YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: cadence.seriesTitle,
        partIndex: item.partIndex,
        totalParts: item.totalParts,
        niche: cadence.niche,
        language: cadence.language,
        playlistUrl: playlistUrl,
        note: 'No Gemini API key set; generated smart offline SEO metadata.',
      );
    }

    final frameParts = await _extractSampleKeyframes(
      clipPath: item.clipPath,
      durationSeconds: item.durationSeconds,
    );

    final continuity = previousTitle.isNotEmpty
        ? 'Previous part title for continuity (do not repeat verbatim): $previousTitle.'
        : '';

    final prompt =
        'You are an expert YouTube Shorts SEO & retention strategist.\n'
        'Generate metadata for Part ${item.partIndex} of ${item.totalParts} of "${cadence.seriesTitle}".\n'
        'Niche: ${cadence.niche}. Language: ${cadence.language}.\n'
        'Duration: ${item.durationSeconds.toStringAsFixed(1)}s. Overlay badge: "${item.overlayLabel ?? ''}". $continuity\n'
        'Return strict JSON with keys:\n'
        '1. title (<=95 chars): Engaging curiosity/emotion hook + Part ${item.partIndex}/${item.totalParts} + #Shorts.\n'
        '2. description (<=1200 chars): 2-line hook + subscribe CTA + 3-5 niche hashtags including #Shorts.\n'
        '3. tags: Array of 8-14 search keywords (no # symbols, total combined characters < 450).\n'
        '4. categoryId: Best numeric category ID string (24 Entertainment, 1 Film, 22 Blogs, 27 Education, 20 Gaming, 28 Science/Tech, 23 Comedy, 10 Music, 17 Sports).';

    final partsList = <Map<String, Object?>>[
      ...frameParts,
      {'text': prompt},
    ];

    final payload = <String, Object?>{
      'contents': [
        {'parts': partsList},
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseSchema': {
          'type': 'OBJECT',
          'properties': {
            'title': {'type': 'STRING'},
            'description': {'type': 'STRING'},
            'tags': {
              'type': 'ARRAY',
              'items': {'type': 'STRING'},
            },
            'categoryId': {'type': 'STRING'},
          },
          'required': ['title', 'description', 'tags', 'categoryId'],
        },
        'temperature': 0.7,
      },
    };

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final uri = Uri.parse(
        '${geminiBaseUrl.replaceAll(RegExp(r'/+$'), '')}/models/$model:generateContent',
      ).replace(queryParameters: {'key': cleanKey});

      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(payload));
      final res = await req.close().timeout(const Duration(seconds: 35));
      final rawBody = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException('Gemini HTTP ${res.statusCode}: $rawBody');
      }

      final parsed = parseGeminiJsonResponse(rawBody);
      return YouTubeMetadataNormalizer.normalize(
        rawTitle: parsed.title,
        rawDescription: parsed.description,
        rawTags: parsed.tags,
        categoryId: parsed.categoryId,
        seriesTitle: cadence.seriesTitle,
        partIndex: item.partIndex,
        totalParts: item.totalParts,
        playlistUrl: playlistUrl,
        source: 'gemini',
      );
    } catch (e) {
      return YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: cadence.seriesTitle,
        partIndex: item.partIndex,
        totalParts: item.totalParts,
        niche: cadence.niche,
        language: cadence.language,
        playlistUrl: playlistUrl,
        note: 'Gemini unavailable ($e); used offline SEO fallback.',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Parses structured JSON returned by Gemini `generateContent`.
  static ({
    String title,
    String description,
    List<String> tags,
    String categoryId,
  }) parseGeminiJsonResponse(String rawResponseBody) {
    final decoded = jsonDecode(rawResponseBody);
    if (decoded is! Map) {
      throw const FormatException('Unexpected Gemini root response.');
    }
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty || candidates.first is! Map) {
      throw const FormatException('Gemini returned no candidates.');
    }
    final firstCand = Map<String, Object?>.from(candidates.first as Map);
    final content = firstCand['content'];
    if (content is! Map) {
      throw const FormatException('Gemini candidate missing content.');
    }
    final parts = content['parts'];
    if (parts is! List || parts.isEmpty || parts.first is! Map) {
      throw const FormatException('Gemini content missing parts.');
    }
    final textPart = (parts.first as Map)['text'] as String? ?? '';
    final jsonPayload = jsonDecode(textPart);
    if (jsonPayload is! Map) {
      throw const FormatException('Gemini text part is not valid JSON.');
    }
    final rawTags = jsonPayload['tags'];
    final tagList = rawTags is List
        ? rawTags.map((t) => t.toString()).toList()
        : const <String>[];
    return (
      title: jsonPayload['title'] as String? ?? '',
      description: jsonPayload['description'] as String? ?? '',
      tags: tagList,
      categoryId: jsonPayload['categoryId'] as String? ?? '24',
    );
  }

  Future<List<Map<String, Object?>>> _extractSampleKeyframes({
    required String clipPath,
    required double durationSeconds,
  }) async {
    if (clipPath.isEmpty || clipPath.startsWith('content://')) {
      return const [];
    }
    final file = File(clipPath);
    if (!await file.exists()) return const [];

    final dur = durationSeconds > 1.0 ? durationSeconds : 10.0;
    const fractions = [0.15, 0.50, 0.85];
    final frames = <Map<String, Object?>>[];

    for (final frac in fractions) {
      final ts = (dur * frac).clamp(0.2, (dur - 0.3).clamp(0.2, dur));
      String? tempImgPath;
      try {
        tempImgPath = await videoProcessor.captureSingleFrame(
          inputPath: clipPath,
          timestampSeconds: ts,
          format: ScreenshotImageFormat.jpeg,
          jpegQuality: 75,
        );
        final imgFile = File(tempImgPath);
        if (await imgFile.exists()) {
          final bytes = await imgFile.readAsBytes();
          if (bytes.length > 256) {
            frames.add({
              'inlineData': {
                'mimeType': 'image/jpeg',
                'data': base64Encode(bytes),
              },
            });
          }
        }
      } catch (_) {
      } finally {
        if (tempImgPath != null) {
          try {
            final f = File(tempImgPath);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      }
    }
    return frames;
  }
}
