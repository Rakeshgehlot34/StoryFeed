import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/constants.dart';
import '../../../core/database/app_database.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';

/// Persists generated & edited YouTube SEO metadata per clip in [AppDatabase]
/// SQLite (`youtube_seo_cache`) so queued or un-uploaded clips never need
/// re-running AI SEO across folder switches, restarts, or deferred uploads.
class YouTubeSeoCacheRepository {
  static const String _backupPrefKey = 'pref_yt_seo_cache_map_v1';
  static const int _maxBackupEntries = 400;

  final AppDatabase? database;

  const YouTubeSeoCacheRepository({this.database});

  static String _cacheKey(String clipName, String channelId) =>
      '${channelId.trim()}|${clipName.trim()}';

  static bool shouldPersist(YouTubePublishItem item) =>
      item.status == YouTubeItemStatus.aiReady ||
      item.status == YouTubeItemStatus.published ||
      (item.aiSource.isNotEmpty && item.aiSource != 'template') ||
      item.pinnedComment.isNotEmpty ||
      item.customThumbnailPath.isNotEmpty;

  static bool hasReusableSeo(YouTubePublishItem item) =>
      item.status == YouTubeItemStatus.aiReady ||
      (item.aiSource.isNotEmpty && item.aiSource != 'template');

  Future<Map<String, YouTubePublishItem>> loadForClipNames(
    Iterable<String> clipNames, {
    String channelId = '',
  }) async {
    final fromDb = await loadFromDatabase(clipNames, channelId: channelId);
    if (fromDb.isNotEmpty) return fromDb;
    return loadFromPrefsCache(clipNames, channelId: channelId);
  }

  /// Queries SQLite `youtube_seo_cache` for cached item metadata.
  Future<Map<String, YouTubePublishItem>> loadFromDatabase(
    Iterable<String> clipNames, {
    String channelId = '',
  }) async {
    final wanted =
        clipNames.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    if (wanted.isEmpty) return const {};
    final db = database;
    if (db == null) return const {};

    final out = <String, YouTubePublishItem>{};
    try {
      final cleanCh = channelId.trim();
      final placeholders = List.filled(wanted.length, '?').join(',');
      final args = <Variable<Object>>[
        for (final name in wanted) Variable<String>(name),
      ];
      final rows = await db
          .customSelect(
            'SELECT clip_name, channel_id, payload_json '
            'FROM youtube_seo_cache '
            'WHERE clip_name IN ($placeholders) '
            'ORDER BY updated_at ASC',
            variables: args,
          )
          .get();
      for (final row in rows) {
        final rowCh = (row.read<String>('channel_id')).trim();
        if (cleanCh.isNotEmpty && rowCh.isNotEmpty && rowCh != cleanCh) {
          continue;
        }
        final rawJson = row.read<String>('payload_json');
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          final parsed = YouTubePublishItem.fromJson(
            Map<String, Object?>.from(decoded),
          );
          out[parsed.clipName] = parsed;
        }
      }
    } catch (_) {}
    return out;
  }

  /// Fast synchronous-friendly lookup from the SharedPreferences SEO mirror.
  Future<Map<String, YouTubePublishItem>> loadFromPrefsCache(
    Iterable<String> clipNames, {
    String channelId = '',
  }) async {
    final wanted =
        clipNames.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    if (wanted.isEmpty) return const {};

    final out = <String, YouTubePublishItem>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_backupPrefKey);
      if (raw == null || raw.isEmpty) return out;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return out;
      final cleanCh = channelId.trim();
      for (final entry in decoded.values) {
        if (entry is! Map) continue;
        final rowCh = (entry['channelId'] as String? ?? '').trim();
        if (cleanCh.isNotEmpty && rowCh.isNotEmpty && rowCh != cleanCh) {
          continue;
        }
        final itemMap = entry['item'];
        if (itemMap is! Map) continue;
        final parsed = YouTubePublishItem.fromJson(
          Map<String, Object?>.from(itemMap),
        );
        if (wanted.contains(parsed.clipName)) {
          out[parsed.clipName] = parsed;
        }
      }
    } catch (_) {}
    return out;
  }

  Future<void> upsertItems(
    Iterable<YouTubePublishItem> items, {
    String channelId = '',
    String sourceKey = '',
  }) async {
    final persistable = [
      for (final item in items)
        if (item.clipName.trim().isNotEmpty && shouldPersist(item)) item,
    ];
    if (persistable.isEmpty) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cleanCh = channelId.trim();
    final db = database;
    if (db != null) {
      try {
        for (final item in persistable) {
          final key = _cacheKey(item.clipName, cleanCh);
          await db.customInsert(
            'INSERT OR REPLACE INTO youtube_seo_cache '
            '(cache_key, clip_name, source_key, channel_id, payload_json, has_ai_seo, updated_at) '
            'VALUES (?, ?, ?, ?, ?, ?, ?)',
            variables: [
              Variable<String>(key),
              Variable<String>(item.clipName.trim()),
              Variable<String>(sourceKey.trim()),
              Variable<String>(cleanCh),
              Variable<String>(jsonEncode(item.toJson())),
              Variable<int>(hasReusableSeo(item) ? 1 : 0),
              Variable<int>(nowMs),
            ],
          );
        }
      } catch (_) {}
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_backupPrefKey);
      final map = <String, Object?>{};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) map.addAll(Map<String, Object?>.from(decoded));
      }
      for (final item in persistable) {
        final key = _cacheKey(item.clipName, cleanCh);
        map.remove(key);
        map[key] = {
          'channelId': cleanCh,
          'sourceKey': sourceKey.trim(),
          'updatedAt': nowMs,
          'item': item.toJson(),
        };
      }
      while (map.length > _maxBackupEntries) {
        map.remove(map.keys.first);
      }
      await prefs.setString(_backupPrefKey, jsonEncode(map));
    } catch (_) {}
  }

  /// Persists active queue checkpoint and upserts reusable SEO entries.
  Future<void> saveQueueSnapshot({
    required String seriesTitle,
    required String playlistId,
    required String playlistUrl,
    required List<YouTubePublishItem> items,
    String channelId = '',
    String sourceKey = '',
  }) async {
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
    await upsertItems(
      items,
      channelId: channelId,
      sourceKey: sourceKey.isNotEmpty ? sourceKey : seriesTitle,
    );
  }

  /// Normalizes and merges an edited [YouTubeItemPatch] onto [item].
  static YouTubePublishItem patchItem({
    required YouTubePublishItem item,
    required YouTubeItemPatch patch,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
  }) {
    final withFmt = item.copyWith(
      videoFormatOverride: () => patch.videoFormatOverride,
    );
    final norm = YouTubeMetadataNormalizer.normalize(
      rawTitle: patch.title,
      rawDescription: patch.description,
      rawTags: patch.tags,
      categoryId: patch.categoryId,
      seriesTitle: cadence.seriesTitle,
      partIndex: item.partIndex,
      totalParts: item.totalParts,
      playlistUrl: playlistUrl,
      isShort: withFmt.resolveIsShort(cadence),
      defaultLanguage: patch.defaultLanguage,
      defaultAudioLanguage: patch.defaultAudioLanguage,
      pinnedComment: patch.pinnedComment,
      containsSyntheticMedia:
          patch.containsSyntheticMedia ?? cadence.containsSyntheticMedia,
      source: item.aiSource,
      excludeMovieNames: cadence.excludeMovieNames,
      sourceNames: [item.clipName],
      blockedTerms: item.blockedTerms,
      niche: cadence.niche,
    );
    return withFmt.copyWith(
      title: norm.title,
      description: norm.description,
      tags: norm.tags,
      categoryId: norm.categoryId,
      defaultLanguage: patch.defaultLanguage,
      defaultAudioLanguage: patch.defaultAudioLanguage,
      publishModeOverride: () => patch.publishModeOverride,
      licenseOverride: () => patch.licenseOverride,
      recordingDate: patch.recordingDate,
      madeForKids: () => patch.madeForKids,
      containsSyntheticMedia: () => patch.containsSyntheticMedia,
      hasPaidPromotion: () => patch.hasPaidPromotion,
      embeddable: () => patch.embeddable,
      publicStatsViewable: () => patch.publicStatsViewable,
      notifySubscribers: () => patch.notifySubscribers,
      customThumbnailPath: patch.customThumbnailPath,
      pinnedComment: patch.pinnedComment,
      publishAtUtc: patch.publishAtUtc.trim(),
    );
  }

  /// Loads legacy/latest single-queue checkpoint items keyed by `clipName`.
  static Future<Map<String, YouTubePublishItem>>
      loadCheckpointByClipName() async {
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
