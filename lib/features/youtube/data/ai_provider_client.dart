import 'dart:convert';
import 'dart:io';

import '../domain/models/youtube_publish_models.dart';
import 'ai_response_parser.dart';

export 'ai_response_parser.dart' show AiParsedMetadata;

/// Low-level HTTP transport for Google Gemini and OpenAI-compatible AI endpoints.
class AiProviderClient {
  const AiProviderClient();

  /// Verifies connectivity and credentials against the configured AI provider.
  Future<({bool ok, String message})> testConnection(
    YouTubeAiSettings settings,
  ) async {
    final provider = settings.provider;
    if (provider == YouTubeAiProvider.offline) {
      return (
        ok: true,
        message: 'Offline Smart SEO ready (no API key needed).',
      );
    }
    final key = settings.apiKey.trim();
    if (provider.requiresKey && key.isEmpty) {
      return (ok: false, message: 'Enter an API key for ${provider.label}.');
    }
    final base = settings.effectiveBaseUrl.replaceFirst(RegExp(r'/+$'), '');
    final model = settings.effectiveModel;

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final isGemini = provider == YouTubeAiProvider.gemini;
      final uri = isGemini
          ? Uri.parse('$base/models/$model:generateContent').replace(
              queryParameters: {'key': key},
            )
          : Uri.parse('$base/chat/completions');
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      if (!isGemini && key.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      }
      final bodyMap = isGemini
          ? {
              'contents': [
                {
                  'parts': [
                    {'text': 'Return exact JSON: {"ok": true}'},
                  ],
                },
              ],
              'generationConfig': {'responseMimeType': 'application/json'},
            }
          : {
              'model': model,
              'messages': [
                {
                  'role': 'user',
                  'content': 'Reply strictly JSON: {"ok": true}',
                },
              ],
              'max_tokens': 24,
            };
      req.write(jsonEncode(bodyMap));
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return (
          ok: true,
          message: '${provider.shortLabel} connected ($model).',
        );
      }
      return (
        ok: false,
        message: 'HTTP ${res.statusCode}: ${_shortErr(body)}',
      );
    } catch (e) {
      return (ok: false, message: 'Connection failed: $e');
    } finally {
      client.close(force: true);
    }
  }

  /// Requests structured YouTube SEO JSON from Gemini native API.
  Future<AiParsedMetadata> requestGemini({
    required String baseUrl,
    required String model,
    required String apiKey,
    required String prompt,
    required List<Map<String, Object?>> frameParts,
  }) async {
    final cleanBase = baseUrl.replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanBase/models/$model:generateContent').replace(
      queryParameters: {'key': apiKey},
    );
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
            'detectedMediaNames': {
              'type': 'ARRAY',
              'items': {'type': 'STRING'},
            },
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

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(payload));
      final res = await req.close().timeout(const Duration(seconds: 35));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw AiHttpException(
          statusCode: res.statusCode,
          body: _shortErr(body),
          uri: uri,
        );
      }
      return AiResponseParser.parseGeminiResponse(body);
    } finally {
      client.close(force: true);
    }
  }

  /// Requests structured YouTube SEO JSON from OpenAI-compatible `/chat/completions`,
  /// gracefully retrying without images/json-mode if the target model does not support them.
  Future<AiParsedMetadata> requestOpenAiCompat({
    required String baseUrl,
    required String model,
    required String apiKey,
    required String prompt,
    required List<Map<String, Object?>> frameParts,
  }) async {
    final cleanBase = baseUrl.replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanBase/chat/completions');
    final imageBlocks = <Map<String, Object?>>[
      for (final part in frameParts)
        if (part['inlineData'] case final Map<Object?, Object?> inline
            when (inline['data']?.toString() ?? '').isNotEmpty)
          {
            'type': 'image_url',
            'image_url': {
              'url':
                  'data:${inline['mimeType'] ?? 'image/jpeg'};base64,${inline['data']}',
            },
          },
    ];

    Future<AiParsedMetadata> send({
      required bool withImages,
      required bool withJsonFormat,
    }) async {
      final Object userContent = withImages && imageBlocks.isNotEmpty
          ? [
              ...imageBlocks,
              {'type': 'text', 'text': prompt},
            ]
          : prompt;
      final payload = <String, Object?>{
        'model': model,
        'messages': [
          {
            'role': 'system',
            'content':
                'Return strictly valid JSON only with keys: title, description, tags, categoryId, defaultLanguage, defaultAudioLanguage, pinnedComment, containsSyntheticMedia, detectedMediaNames. Never mention movie, web-series, TV show, novel, book, anime, actor, author, or character names inside title, description, tags, or pinnedComment.',
          },
          {'role': 'user', 'content': userContent},
        ],
        'temperature': 0.6,
      };
      if (withJsonFormat) payload['response_format'] = {'type': 'json_object'};
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      try {
        final req = await client.postUrl(uri);
        req.headers.contentType = ContentType.json;
        if (apiKey.trim().isNotEmpty) {
          req.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer ${apiKey.trim()}',
          );
        }
        req.write(jsonEncode(payload));
        final res = await req.close().timeout(const Duration(seconds: 40));
        final body = await res.transform(utf8.decoder).join();
        if (res.statusCode == 400 ||
            res.statusCode == 404 ||
            res.statusCode == 422) {
          throw _RetryableCompatException(res.statusCode, body);
        }
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw AiHttpException(
            statusCode: res.statusCode,
            body: _shortErr(body),
            uri: uri,
          );
        }
        return AiResponseParser.parseOpenAiCompatResponse(body);
      } finally {
        client.close(force: true);
      }
    }

    try {
      return await send(
        withImages: imageBlocks.isNotEmpty,
        withJsonFormat: true,
      );
    } on _RetryableCompatException {
      return send(withImages: false, withJsonFormat: false);
    }
  }

  static String _shortErr(String body) {
    final clean = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length > 120 ? '${clean.substring(0, 120)}...' : clean;
  }
}

/// Typed HTTP error preserving provider status code & brief message for key failover.
class AiHttpException implements Exception {
  final int statusCode;
  final String body;
  final Uri uri;

  const AiHttpException({
    required this.statusCode,
    required this.body,
    required this.uri,
  });

  @override
  String toString() => 'HTTP $statusCode: $body';
}

class _RetryableCompatException implements Exception {
  final int statusCode;
  final String body;
  const _RetryableCompatException(this.statusCode, this.body);
}
