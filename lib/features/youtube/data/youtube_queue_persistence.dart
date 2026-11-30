import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/constants.dart';
import '../../output/domain/models/exported_clip.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';

/// Persists and restores editable YouTube upload queues in [SharedPreferences]
/// so interrupted or failed multi-clip upload sequences resume without restarting.
class YouTubeQueuePersistence {
  const YouTubeQueuePersistence();

  /// Builds initial publish queue items using offline smart SEO defaults cleanly.
  List<YouTubePublishItem> buildFallbackItems({
    required List<ExportedClip> clips,
    required String seriesLabel,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
  }) {
    return clips.map((clip) {
      final fallback = YouTubeMetadataNormalizer.buildOfflineFallback(
        seriesTitle: seriesLabel,
        partIndex: clip.partIndex,
        totalParts: clips.length,
        niche: cadence.niche,
        language: cadence.language,
        playlistUrl: playlistUrl,
      );
      return YouTubePublishItem(
        partIndex: clip.partIndex,
        totalParts: clips.length,
        clipPath: clip.path,
        clipName: clip.fileName,
        durationSeconds: clip.duration.inMilliseconds / 1000.0,
        title: fallback.title,
        description: fallback.description,
        tags: fallback.tags,
        categoryId: fallback.categoryId,
        aiSource: 'template',
      );
    }).toList();
  }

  Future<void> saveCheckpoint({
    required String seriesTitle,
    required String playlistId,
    required String playlistUrl,
    required List<YouTubePublishItem> items,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        AppConstants.prefKeyYouTubePublishQueue,
        jsonEncode({
          'seriesTitle': seriesTitle,
          'playlistId': playlistId,
          'playlistUrl': playlistUrl,
          'items': items.map((e) => e.toJson()).toList(),
        }),
      );
    } catch (_) {}
  }

  Future<Map<String, YouTubePublishItem>> loadSavedByClipName() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefKeyYouTubePublishQueue);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final rawItems = decoded['items'];
      if (rawItems is! List) return const {};
      final out = <String, YouTubePublishItem>{};
      for (final entry in rawItems) {
        if (entry is Map) {
          final parsed = YouTubePublishItem.fromJson(
            Map<String, Object?>.from(entry),
          );
          out[parsed.clipName] = parsed;
        }
      }
      return out;
    } catch (_) {
      return const {};
    }
  }
}
