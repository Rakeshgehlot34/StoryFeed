import 'dart:convert';
import 'dart:io';

import '../../processing/domain/video_processor.dart';
import '../../screenshot/domain/models/screenshot_config.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';

/// Generates complete YouTube Studio metadata via Google Gemini multimodal API
/// (analyzing clip keyframes via [VideoProcessor] without importing FFmpeg directly)
/// with deterministic smart SEO fallback when offline or unconfigured.
class GeminiMetadataService {
  final VideoProcessor videoProcessor;
  final String geminiBaseUrl;
  final String model;

  const GeminiMetadataService({
    required this.videoProcessor,
    this.geminiBaseUrl = 'https://generativelanguage.googleapis.com/v1beta',
    this.model = 'gemini-2.5-flash',
  });

  /// Produces SEO title, description, tags, categoryId, languages, pinnedComment,
  /// and AI disclosure hint tailored to YouTube Shorts or standard videos.
  Future<YouTubeMetadataResult> generateForClip({
    required String geminiApiKey,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    String playlistUrl = '',
    String previousTitle = '',
  }) async {
    final isShort = item.resolveIsShort(cadence);
    final effectiveLang = item.effectiveLanguage(cadence);
    final cleanKey = geminiApiKey.trim();
    if (cleanKey.isEmpty) {
      return YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: cadence.seriesTitle,
        partIndex: item.partIndex,
        totalParts: item.totalParts,
        niche: cadence.niche,
        language: effectiveLang,
        audioLanguage: item.effectiveAudioLanguage(cadence),
        playlistUrl: playlistUrl,
        isShort: isShort,
      );
    }

    final frameParts = await _extractSampleKeyframes(
      clipPath: item.clipPath,
      durationSeconds: item.durationSeconds,
    );

    final formatDesc = isShort
        ? 'vertical/square YouTube Short (include #Shorts cleanly)'
        : 'standard YouTube video (optimize long-form CTR; do NOT force #Shorts)';
    final dimsNote = (item.width > 0 && item.height > 0)
        ? 'Resolution: ${item.width}x${item.height}. '
        : '';
    final continuityNote = previousTitle.isEmpty
        ? ''
        : 'Previous episode title (keep continuity without repeating verbatim): "$previousTitle". ';
    final catGuide = YouTubeMetadataNormalizer.categories.entries
        .map((e) => '${e.key}=${e.value}')
        .join(', ');

    final prompt =
        'You are an expert YouTube Studio growth, CTR, and SEO strategist.\n'
        'Analyze the keyframes and generate complete upload metadata for a $formatDesc.\n'
        'Series/Project: "${cadence.seriesTitle}". Part ${item.partIndex} of ${item.totalParts}.\n'
        'Niche: ${cadence.niche}. Preferred Language Code: $effectiveLang. '
        'Duration: ${item.durationSeconds.toStringAsFixed(1)}s. $dimsNote$continuityNote\n\n'
        'Return strict JSON with ALL fields populated based on observed visuals & context:\n'
        '- title (<= 95 chars): High-CTR hook.\n'
        '- description (<= 1500 chars): Engaging hook + part summary + CTA + niche hashtags.\n'
        '- tags (10-15 high-volume search keywords, <= 450 chars combined).\n'
        '- categoryId: Exact ID string from [$catGuide].\n'
        '- defaultLanguage: BCP-47 code (e.g. "en", "hi", "ta", "es").\n'
        '- defaultAudioLanguage: Spoken audio BCP-47 code.\n'
        '- pinnedComment: Question or hook to pin as first comment.\n'
        '- containsSyntheticMedia: true ONLY if visuals show synthetic AI/CGI media.\n';

    final payload = {
      'contents': [
        {
          'parts': [
            ...frameParts,
            {'text': prompt},
          ],
        },
      ],
      'generationConfig': {
        'temperature': 0.55,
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
            'defaultLanguage': {'type': 'STRING'},
            'defaultAudioLanguage': {'type': 'STRING'},
            'pinnedComment': {'type': 'STRING'},
            'containsSyntheticMedia': {'type': 'BOOLEAN'},
          },
          'required': [
            'title',
            'description',
            'tags',
            'categoryId',
            'defaultLanguage',
            'defaultAudioLanguage',
            'pinnedComment',
            'containsSyntheticMedia',
          ],
        },
      },
    };

    final uri =
        Uri.parse('$geminiBaseUrl/models/$model:generateContent').replace(
      queryParameters: {'key': cleanKey},
    );
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(payload));
      final res = await req.close().timeout(const Duration(seconds: 35));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final parsed = _parseGeminiJson(body);
        return YouTubeMetadataNormalizer.normalize(
          rawTitle: parsed.title,
          rawDescription: parsed.description,
          rawTags: parsed.tags,
          categoryId: parsed.categoryId,
          seriesTitle: cadence.seriesTitle,
          partIndex: item.partIndex,
          totalParts: item.totalParts,
          playlistUrl: playlistUrl,
          isShort: isShort,
          defaultLanguage: parsed.defaultLanguage.isNotEmpty
              ? parsed.defaultLanguage
              : effectiveLang,
          defaultAudioLanguage: parsed.defaultAudioLanguage.isNotEmpty
              ? parsed.defaultAudioLanguage
              : item.effectiveAudioLanguage(cadence),
          pinnedComment: parsed.pinnedComment,
          containsSyntheticMedia: parsed.containsSyntheticMedia,
          source: 'gemini',
        );
      }
      return YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: cadence.seriesTitle,
        partIndex: item.partIndex,
        totalParts: item.totalParts,
        niche: cadence.niche,
        language: effectiveLang,
        audioLanguage: item.effectiveAudioLanguage(cadence),
        playlistUrl: playlistUrl,
        isShort: isShort,
      );
    } catch (_) {
      return YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: cadence.seriesTitle,
        partIndex: item.partIndex,
        totalParts: item.totalParts,
        niche: cadence.niche,
        language: effectiveLang,
        audioLanguage: item.effectiveAudioLanguage(cadence),
        playlistUrl: playlistUrl,
        isShort: isShort,
      );
    } finally {
      client.close(force: true);
    }
  }

  static ({
    String title,
    String description,
    List<String> tags,
    String categoryId,
    String defaultLanguage,
    String defaultAudioLanguage,
    String pinnedComment,
    bool containsSyntheticMedia,
  }) _parseGeminiJson(String rawBody) {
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
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('Invalid Gemini JSON part.');
    }
    final rawTags = decoded['tags'];
    return (
      title: decoded['title'] as String? ?? '',
      description: decoded['description'] as String? ?? '',
      tags: rawTags is List
          ? rawTags.map((e) => e.toString()).toList()
          : const [],
      categoryId: decoded['categoryId']?.toString() ?? '24',
      defaultLanguage: decoded['defaultLanguage'] as String? ?? '',
      defaultAudioLanguage: decoded['defaultAudioLanguage'] as String? ?? '',
      pinnedComment: decoded['pinnedComment'] as String? ?? '',
      containsSyntheticMedia:
          decoded['containsSyntheticMedia'] as bool? ?? false,
    );
  }

  Future<List<Map<String, Object?>>> _extractSampleKeyframes({
    required String clipPath,
    required double durationSeconds,
  }) async {
    if (clipPath.isEmpty || durationSeconds <= 0.5) return const [];
    final file = File(clipPath);
    if (!await file.exists()) return const [];

    final frames = <Map<String, Object?>>[];
    Directory? tmpDir;
    try {
      tmpDir = await Directory.systemTemp.createTemp('yt_ai_');
      const fractions = [0.15, 0.50, 0.85];
      for (var i = 0; i < fractions.length; i++) {
        final ts = (durationSeconds * fractions[i])
            .clamp(0.2, (durationSeconds - 0.3).clamp(0.2, durationSeconds));
        final outFile = '${tmpDir.path}/f_$i.jpg';
        final captured = await videoProcessor.captureSingleFrame(
          inputPath: clipPath,
          timestampSeconds: ts,
          format: ScreenshotImageFormat.jpeg,
          jpegQuality: 70,
          outputFilePath: outFile,
        );
        final imgFile = File(captured);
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
      }
    } catch (_) {
    } finally {
      if (tmpDir != null) {
        try {
          await tmpDir.delete(recursive: true);
        } catch (_) {}
      }
    }
    return frames;
  }
}
