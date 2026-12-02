import '../domain/models/youtube_publish_models.dart';
import 'ai_provider_client.dart';

/// Tests Gemini multi-key failover pools or single OpenAI-compatible AI endpoints.
class GeminiKeyPoolTester {
  const GeminiKeyPoolTester._();

  static Future<
          ({bool ok, String message, Map<String, GeminiKeyState> keyStates})>
      testPool({
    required AiProviderClient client,
    required YouTubeAiSettings settings,
    required String defaultGeminiBaseUrl,
    required String defaultGeminiModel,
  }) async {
    if (settings.provider != YouTubeAiProvider.gemini) {
      final single = await client.testConnection(
        settings.copyWith(
          baseUrl: settings.baseUrl.isNotEmpty
              ? settings.baseUrl
              : settings.provider.defaultBaseUrl,
          model: settings.model.isNotEmpty
              ? settings.model
              : settings.provider.defaultModel,
        ),
      );
      return (
        ok: single.ok,
        message: single.message,
        keyStates: const <String, GeminiKeyState>{},
      );
    }

    final keys = settings.configuredKeys;
    if (keys.isEmpty) {
      return (
        ok: false,
        message: 'Add at least one Gemini API key (or select Offline SEO).',
        keyStates: const <String, GeminiKeyState>{},
      );
    }

    final effBase =
        settings.baseUrl.isNotEmpty ? settings.baseUrl : defaultGeminiBaseUrl;
    final effModel =
        settings.model.isNotEmpty ? settings.model : defaultGeminiModel;
    final updatedStates = Map<String, GeminiKeyState>.from(
      settings.geminiKeyStates,
    );
    final reports = <String>[];
    var workingCount = 0;

    for (var i = 0; i < keys.length; i++) {
      final k = keys[i];
      final res = await client.testConnection(
        YouTubeAiSettings(
          provider: YouTubeAiProvider.gemini,
          apiKey: k,
          baseUrl: effBase,
          model: effModel,
        ),
      );
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (res.ok) {
        workingCount++;
        updatedStates[k] = GeminiKeyState(
          status: GeminiKeyStatus.active,
          reason: 'Verified',
          updatedAtEpochMs: nowMs,
        );
        reports.add('Key ${i + 1} (${GeminiKeyPoolHelper.maskKey(k)}): Ready');
      } else {
        final codeMatch = RegExp(r'HTTP (\d{3})').firstMatch(res.message);
        final statusCode =
            codeMatch != null ? int.tryParse(codeMatch.group(1)!) : null;
        final kind = GeminiKeyPoolHelper.classifyFailure(
              statusCode: statusCode,
              message: res.message,
            ) ??
            GeminiKeyStatus.expired;
        updatedStates[k] = GeminiKeyState(
          status: kind,
          reason: res.message,
          updatedAtEpochMs: nowMs,
        );
        reports.add(
          'Key ${i + 1} (${GeminiKeyPoolHelper.maskKey(k)}): ${kind.label}',
        );
      }
    }

    return (
      ok: workingCount > 0,
      message:
          '$workingCount/${keys.length} key(s) ready — ${reports.join(' • ')}',
      keyStates: updatedStates,
    );
  }
}
