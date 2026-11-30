import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/constants.dart';
import '../domain/models/youtube_publish_models.dart';

/// Persisted OAuth token bundle stored strictly in app-private storage.
class YouTubeTokenRecord {
  final String clientId;
  final String accessToken;
  final String refreshToken;
  final int expiresAtEpochSec;
  final String channelId;
  final String channelTitle;
  final String connectedAt;

  const YouTubeTokenRecord({
    required this.clientId,
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAtEpochSec,
    this.channelId = '',
    this.channelTitle = '',
    this.connectedAt = '',
  });

  bool get isExpired =>
      DateTime.now().millisecondsSinceEpoch ~/ 1000 >= expiresAtEpochSec;

  YouTubeChannelInfo toChannelInfo() => YouTubeChannelInfo(
        channelId: channelId,
        channelTitle: channelTitle.isNotEmpty
            ? channelTitle
            : 'Connected YouTube Channel',
        connectedAt: connectedAt,
      );

  Map<String, Object?> toJson() => {
        'clientId': clientId,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'expiresAtEpochSec': expiresAtEpochSec,
        'channelId': channelId,
        'channelTitle': channelTitle,
        'connectedAt': connectedAt,
      };

  static YouTubeTokenRecord? fromJson(Map<String, Object?>? json) {
    if (json == null) return null;
    final token = json['accessToken'] as String? ?? '';
    if (token.isEmpty) return null;
    return YouTubeTokenRecord(
      clientId: json['clientId'] as String? ?? '',
      accessToken: token,
      refreshToken: json['refreshToken'] as String? ?? '',
      expiresAtEpochSec: (json['expiresAtEpochSec'] as num?)?.toInt() ?? 0,
      channelId: json['channelId'] as String? ?? '',
      channelTitle: json['channelTitle'] as String? ?? '',
      connectedAt: json['connectedAt'] as String? ?? '',
    );
  }
}

/// Manages local user credentials (OAuth Client ID, Gemini Key, and tokens) inside app-private directories.
class YouTubeCredentialsStore {
  final Directory? overrideDirectory;

  const YouTubeCredentialsStore({this.overrideDirectory});

  Future<File> _tokenFile() async {
    final dir = overrideDirectory ?? await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, 'shorts_yt_tokens_v1.json'));
  }

  Future<String> getGeminiApiKey() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(AppConstants.prefKeyGeminiApiKey) ?? '';
  }

  Future<void> saveGeminiApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConstants.prefKeyGeminiApiKey, key.trim());
  }

  Future<String> getClientId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(AppConstants.prefKeyYouTubeClientId) ?? '';
  }

  Future<void> saveClientId(String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConstants.prefKeyYouTubeClientId, clientId.trim());
  }

  Future<YouTubeTokenRecord?> readTokens() async {
    try {
      final f = await _tokenFile();
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is Map) {
        return YouTubeTokenRecord.fromJson(Map<String, Object?>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  Future<
      ({
        String geminiKey,
        String clientId,
        YouTubeChannelInfo? channel,
        YouTubeAiSettings aiSettings,
      })> loadSnapshot() async {
    final g = await getGeminiApiKey();
    final c = await getClientId();
    final t = await readTokens();
    final ai = await getAiSettings();
    return (
      geminiKey: g,
      clientId: c,
      channel: t?.toChannelInfo(),
      aiSettings: ai,
    );
  }

  Future<YouTubeAiSettings> getAiSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final provider = YouTubeAiProvider.fromName(
      prefs.getString(AppConstants.prefKeyAiProvider),
    );
    final rawAiKey = prefs.getString(AppConstants.prefKeyAiApiKey) ?? '';
    final legacyGemini =
        prefs.getString(AppConstants.prefKeyGeminiApiKey) ?? '';
    final effectiveKey = rawAiKey.isNotEmpty
        ? rawAiKey
        : (provider == YouTubeAiProvider.gemini ? legacyGemini : '');
    return YouTubeAiSettings(
      provider: provider,
      apiKey: effectiveKey,
      baseUrl: prefs.getString(AppConstants.prefKeyAiBaseUrl) ?? '',
      model: prefs.getString(AppConstants.prefKeyAiModel) ?? '',
      accountLabel: prefs.getString(AppConstants.prefKeyAiAccountLabel) ?? '',
    );
  }

  Future<void> saveAiSettings(YouTubeAiSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppConstants.prefKeyAiProvider,
      settings.provider.name,
    );
    await prefs.setString(AppConstants.prefKeyAiApiKey, settings.apiKey.trim());
    await prefs.setString(
      AppConstants.prefKeyAiBaseUrl,
      settings.baseUrl.trim(),
    );
    await prefs.setString(AppConstants.prefKeyAiModel, settings.model.trim());
    await prefs.setString(
      AppConstants.prefKeyAiAccountLabel,
      settings.accountLabel.trim(),
    );
    if (settings.provider == YouTubeAiProvider.gemini &&
        settings.apiKey.trim().isNotEmpty) {
      await prefs.setString(
        AppConstants.prefKeyGeminiApiKey,
        settings.apiKey.trim(),
      );
    }
  }

  Future<void> saveAll({
    required String clientId,
    required String geminiKey,
    YouTubeAiSettings? aiSettings,
  }) async {
    await saveClientId(clientId);
    if (aiSettings != null) {
      await saveAiSettings(aiSettings);
    } else {
      await saveGeminiApiKey(geminiKey);
    }
  }

  Future<void> saveTokens(YouTubeTokenRecord record) async {
    final f = await _tokenFile();
    await f.writeAsString(jsonEncode(record.toJson()), flush: true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppConstants.prefKeyYouTubeChannelTitle,
      record.channelTitle,
    );
  }

  Future<void> clearTokens() async {
    try {
      final f = await _tokenFile();
      if (await f.exists()) await f.delete();
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConstants.prefKeyYouTubeChannelTitle);
  }
}
