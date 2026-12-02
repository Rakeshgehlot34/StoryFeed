import '../../processing/domain/video_processor.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';
import 'ai_provider_client.dart';
import 'gemini_key_tester.dart';
import 'gemini_prompt_helper.dart';

/// Generates complete YouTube Studio metadata via Google Gemini (with multi-key failover),
/// OpenAI, Groq, OpenRouter, Ollama, or custom endpoints, with smart offline SEO fallback.
class GeminiMetadataService {
  final VideoProcessor videoProcessor;
  final String geminiBaseUrl;
  final String model;
  final AiProviderClient client;

  const GeminiMetadataService({
    required this.videoProcessor,
    this.geminiBaseUrl = 'https://generativelanguage.googleapis.com/v1beta',
    this.model = 'gemini-3-flash-preview',
    this.client = const AiProviderClient(),
  });

  /// Verifies AI provider credentials & endpoint reachability before queueing.
  Future<({bool ok, String message})> testConnection(
    YouTubeAiSettings settings,
  ) async {
    final poolRes = await testConnectionPool(settings);
    return (ok: poolRes.ok, message: poolRes.message);
  }

  /// Verifies all configured keys (supporting multi-key Gemini testing) and updates states.
  Future<({bool ok, String message, Map<String, GeminiKeyState> keyStates})>
      testConnectionPool(YouTubeAiSettings settings) =>
          GeminiKeyPoolTester.testPool(
            client: client,
            settings: settings,
            defaultGeminiBaseUrl: geminiBaseUrl,
            defaultGeminiModel: model,
          );

  /// Produces SEO metadata and auto-switches Gemini keys on expiry/quota exhaustion
  /// until all configured keys are exhausted (then uses offline fallback until reset).
  Future<YouTubeMetadataResult> generateForClip({
    required String geminiApiKey,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    YouTubeAiSettings? aiSettings,
    String playlistUrl = '',
    String previousTitle = '',
    void Function(Map<String, GeminiKeyState> updatedStates)?
        onKeyStatesUpdated,
  }) async {
    final isShort = item.resolveIsShort(cadence);
    final effectiveLang = item.effectiveLanguage(cadence);
    final provider = aiSettings?.provider ?? YouTubeAiProvider.gemini;

    final configuredKeys = provider == YouTubeAiProvider.gemini
        ? GeminiKeyPoolHelper.mergeKeys(
            aiSettings?.apiKeys ?? const [],
            aiSettings?.apiKey.trim().isNotEmpty == true
                ? aiSettings!.apiKey // safe: non-empty checked above
                : geminiApiKey,
          )
        : [
            if ((aiSettings?.apiKey ?? '').trim().isNotEmpty)
              aiSettings!.apiKey.trim(), // safe: non-empty checked above
          ];

    final currentStates = Map<String, GeminiKeyState>.from(
      aiSettings?.geminiKeyStates ?? const {},
    );
    final candidateKeys = provider == YouTubeAiProvider.gemini
        ? [
            for (final k in configuredKeys)
              if (currentStates[k]?.isBlocked != true) k,
          ]
        : configuredKeys;

    if (provider == YouTubeAiProvider.offline ||
        (provider.requiresKey && configuredKeys.isEmpty) ||
        (provider == YouTubeAiProvider.gemini && candidateKeys.isEmpty)) {
      return _offlineFallback(
        item: item,
        cadence: cadence,
        effectiveLang: effectiveLang,
        playlistUrl: playlistUrl,
        isShort: isShort,
      );
    }

    final frameParts = await GeminiPromptHelper.extractSampleKeyframes(
      videoProcessor: videoProcessor,
      clipPath: item.clipPath,
      durationSeconds: item.durationSeconds,
    );
    final prompt = GeminiPromptHelper.buildPrompt(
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

    if (provider == YouTubeAiProvider.gemini) {
      return _runGeminiWithFailover(
        candidateKeys: candidateKeys,
        currentStates: currentStates,
        baseUrl: effBase,
        model: effModel,
        prompt: prompt,
        frameParts: frameParts,
        item: item,
        cadence: cadence,
        effectiveLang: effectiveLang,
        playlistUrl: playlistUrl,
        isShort: isShort,
        onKeyStatesUpdated: onKeyStatesUpdated,
      );
    }

    try {
      final parsed = await client.requestOpenAiCompat(
        baseUrl: effBase,
        model: effModel,
        apiKey: candidateKeys.isNotEmpty ? candidateKeys.first : '',
        prompt: prompt,
        frameParts: frameParts,
      );
      return _normalizeParsed(
        parsed: parsed,
        item: item,
        cadence: cadence,
        effectiveLang: effectiveLang,
        playlistUrl: playlistUrl,
        isShort: isShort,
        source: provider.name,
      );
    } catch (_) {
      return _offlineFallback(
        item: item,
        cadence: cadence,
        effectiveLang: effectiveLang,
        playlistUrl: playlistUrl,
        isShort: isShort,
      );
    }
  }

  Future<YouTubeMetadataResult> _runGeminiWithFailover({
    required List<String> candidateKeys,
    required Map<String, GeminiKeyState> currentStates,
    required String baseUrl,
    required String model,
    required String prompt,
    required List<Map<String, Object?>> frameParts,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    required String effectiveLang,
    required String playlistUrl,
    required bool isShort,
    void Function(Map<String, GeminiKeyState> updatedStates)?
        onKeyStatesUpdated,
  }) async {
    for (var i = 0; i < candidateKeys.length; i++) {
      final key = candidateKeys[i];
      try {
        final parsed = await client.requestGemini(
          baseUrl: baseUrl,
          model: model,
          apiKey: key,
          prompt: prompt,
          frameParts: frameParts,
        );
        return _normalizeParsed(
          parsed: parsed,
          item: item,
          cadence: cadence,
          effectiveLang: effectiveLang,
          playlistUrl: playlistUrl,
          isShort: isShort,
          source: YouTubeAiProvider.gemini.name,
          note: i > 0
              ? 'Switched to Gemini key ${GeminiKeyPoolHelper.maskKey(key)}.'
              : null,
        );
      } catch (err) {
        final statusCode = err is AiHttpException ? err.statusCode : null;
        final msg = err.toString();
        final classified = GeminiKeyPoolHelper.classifyFailure(
          statusCode: statusCode,
          message: msg,
        );
        if (classified != null) {
          currentStates[key] = GeminiKeyState(
            status: classified,
            reason: msg,
            updatedAtEpochMs: DateTime.now().millisecondsSinceEpoch,
          );
          onKeyStatesUpdated?.call(Map.unmodifiable(currentStates));
        }
      }
    }
    return _offlineFallback(
      item: item,
      cadence: cadence,
      effectiveLang: effectiveLang,
      playlistUrl: playlistUrl,
      isShort: isShort,
    );
  }

  YouTubeMetadataResult _normalizeParsed({
    required AiParsedMetadata parsed,
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    required String effectiveLang,
    required String playlistUrl,
    required bool isShort,
    required String source,
    String? note,
  }) =>
      YouTubeMetadataNormalizer.normalize(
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
        source: source,
        note: note,
        excludeMovieNames: cadence.excludeMovieNames,
        sourceNames: [item.clipName],
        blockedTerms: {...item.blockedTerms, ...parsed.detectedMediaNames},
        niche: cadence.niche,
      );

  YouTubeMetadataResult _offlineFallback({
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    required String effectiveLang,
    required String playlistUrl,
    required bool isShort,
  }) =>
      YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: cadence.seriesTitle,
        partIndex: item.partIndex,
        totalParts: item.totalParts,
        niche: cadence.niche,
        language: effectiveLang,
        audioLanguage: item.effectiveAudioLanguage(cadence),
        playlistUrl: playlistUrl,
        isShort: isShort,
        excludeMovieNames: cadence.excludeMovieNames,
        sourceNames: [item.clipName],
        blockedTerms: item.blockedTerms,
      );
}
