import 'dart:convert';
import 'dart:io';

import '../../processing/domain/video_processor.dart';
import '../../screenshot/domain/models/screenshot_config.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';
import 'ai_provider_client.dart';

/// Generates complete YouTube Studio metadata via Google Gemini, OpenAI,
/// Groq, OpenRouter, Ollama, or custom OpenAI-compatible AI endpoints
/// (completely independent from YouTube OAuth), with smart offline SEO fallback.
class GeminiMetadataService {
  final VideoProcessor videoProcessor;
  final String geminiBaseUrl;
  final String model;
  final AiProviderClient client;

  const GeminiMetadataService({
    required this.videoProcessor,
    this.geminiBaseUrl = 'https://generativelanguage.googleapis.com/v1beta',
    this.model = 'gemini-2.5-flash',
    this.client = const AiProviderClient(),
  });

  /// Verifies AI provider credentials & endpoint reachability before queueing.
  Future<({bool ok, String message})> testConnection(
    YouTubeAiSettings settings,
  ) {
    final eff = YouTubeAiSettings(
      provider: settings.provider,
      apiKey: settings.apiKey,
      baseUrl: settings.baseUrl.isNotEmpty
          ? settings.baseUrl
          : (settings.provider == YouTubeAiProvider.gemini
              ? geminiBaseUrl
              : settings.provider.defaultBaseUrl),
      model: settings.model.isNotEmpty
          ? settings.model
          : (settings.provider == YouTubeAiProvider.gemini
              ? model
              : settings.provider.defaultModel),
      accountLabel: settings.accountLabel,
    );
    return client.testConnection(eff);
  }

  /// Produces SEO title, description, tags, categoryId, languages, pinnedComment,
  /// and AI disclosure hint tailored to YouTube Shorts or standard videos.
  Future<YouTubeMetadataResult> generateForClip({
    required String geminiApiKey,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    YouTubeAiSettings? aiSettings,
    String playlistUrl = '',
    String previousTitle = '',
  }) async {
    final isShort = item.resolveIsShort(cadence);
    final effectiveLang = item.effectiveLanguage(cadence);
    final provider = aiSettings?.provider ?? YouTubeAiProvider.gemini;
    final cleanKey = (aiSettings?.apiKey.trim().isNotEmpty == true
            ? aiSettings!.apiKey // safe: checked non-null and non-empty above
            : (provider == YouTubeAiProvider.gemini ? geminiApiKey : ''))
        .trim();

    if (provider == YouTubeAiProvider.offline ||
        (provider.requiresKey && cleanKey.isEmpty)) {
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
    final prompt = _buildPrompt(
      item: item,
      cadence: cadence,
      isShort: isShort,
      effectiveLang: effectiveLang,
      previousTitle: previousTitle,
    );

    final effBase = (aiSettings != null && aiSettings.baseUrl.trim().isNotEmpty)
        ? aiSettings.baseUrl.trim()
        : (provider == YouTubeAiProvider.gemini
            ? geminiBaseUrl
            : provider.defaultBaseUrl);
    final effModel = (aiSettings != null && aiSettings.model.trim().isNotEmpty)
        ? aiSettings.model.trim()
        : (provider == YouTubeAiProvider.gemini
            ? model
            : provider.defaultModel);

    try {
      final parsed = provider == YouTubeAiProvider.gemini
          ? await client.requestGemini(
              baseUrl: effBase,
              model: effModel,
              apiKey: cleanKey,
              prompt: prompt,
              frameParts: frameParts,
            )
          : await client.requestOpenAiCompat(
              baseUrl: effBase,
              model: effModel,
              apiKey: cleanKey,
              prompt: prompt,
              frameParts: frameParts,
            );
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
        source: provider.name,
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
    }
  }

  static String _buildPrompt({
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    required bool isShort,
    required String effectiveLang,
    required String previousTitle,
  }) {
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

    return 'You are an expert YouTube Studio growth, CTR, and SEO strategist.\n'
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
