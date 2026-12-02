import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/constants.dart';
import '../../../core/utils/storage_bridge.dart';
import '../../processing/domain/video_processor.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';

/// Persisted record of a clip already uploaded to YouTube so reloading folders
/// remembers uploaded parts across sessions and different active queues.
class YouTubePublishedLedgerEntry {
  final String clipName;
  final String channelId;
  final String videoId;
  final String studioUrl;
  final String publishAtUtc;
  final int durationMs;
  final int uploadedAtEpochMs;

  const YouTubePublishedLedgerEntry({
    required this.clipName,
    required this.channelId,
    required this.videoId,
    required this.studioUrl,
    required this.publishAtUtc,
    this.durationMs = 0,
    this.uploadedAtEpochMs = 0,
  });

  Map<String, Object?> toJson() => {
        'clipName': clipName,
        'channelId': channelId,
        'videoId': videoId,
        'studioUrl': studioUrl,
        'publishAtUtc': publishAtUtc,
        'durationMs': durationMs,
        'uploadedAtEpochMs': uploadedAtEpochMs,
      };

  static YouTubePublishedLedgerEntry? fromJson(Map<String, Object?>? map) {
    if (map == null) return null;
    final clipName = (map['clipName'] as String? ?? '').trim();
    final videoId = (map['videoId'] as String? ?? '').trim();
    if (clipName.isEmpty || videoId.isEmpty) return null;
    return YouTubePublishedLedgerEntry(
      clipName: clipName,
      channelId: (map['channelId'] as String? ?? '').trim(),
      videoId: videoId,
      studioUrl: (map['studioUrl'] as String? ?? '').trim(),
      publishAtUtc: (map['publishAtUtc'] as String? ?? '').trim(),
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      uploadedAtEpochMs: (map['uploadedAtEpochMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Manages a capped history of uploaded clips in SharedPreferences.
class YouTubePublishedLedger {
  const YouTubePublishedLedger();

  static const int _maxEntries = 500;

  static String _keyFor(String clipName, String channelId) =>
      '${channelId.trim()}|${clipName.trim()}';

  Future<Map<String, YouTubePublishedLedgerEntry>> loadByClipName({
    String channelId = '',
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefKeyYouTubePublishedLedger);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final out = <String, YouTubePublishedLedgerEntry>{};
      final cleanChannel = channelId.trim();
      for (final val in decoded.values) {
        if (val is Map) {
          final entry = YouTubePublishedLedgerEntry.fromJson(
            Map<String, Object?>.from(val),
          );
          if (entry == null) continue;
          if (cleanChannel.isEmpty ||
              entry.channelId.isEmpty ||
              entry.channelId == cleanChannel) {
            out[entry.clipName] = entry;
          }
        }
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  Future<void> recordPublished(
    YouTubePublishItem item, {
    String channelId = '',
  }) async {
    if (item.videoId.trim().isEmpty || item.clipName.trim().isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefKeyYouTubePublishedLedger);
      final map = <String, Object?>{};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          map.addAll(Map<String, Object?>.from(decoded));
        }
      }
      final k = _keyFor(item.clipName, channelId);
      map.remove(k);
      map[k] = YouTubePublishedLedgerEntry(
        clipName: item.clipName,
        channelId: channelId.trim(),
        videoId: item.videoId.trim(),
        studioUrl: item.studioUrl,
        publishAtUtc: item.publishAtUtc,
        durationMs: (item.durationSeconds * 1000).round(),
        uploadedAtEpochMs: DateTime.now().millisecondsSinceEpoch,
      ).toJson();
      while (map.length > _maxEntries) {
        map.remove(map.keys.first);
      }
      await prefs.setString(
        AppConstants.prefKeyYouTubePublishedLedger,
        jsonEncode(map),
      );
    } catch (_) {}
  }

  /// Merges saved per-clip draft edits or persistent uploaded status while
  /// preserving freshly probed clipPath, millisecond duration, and dimensions.
  static YouTubePublishItem mergeSavedState(
    YouTubePublishItem fresh,
    Map<String, YouTubePublishItem> savedByName,
    Map<String, YouTubePublishedLedgerEntry> ledgerByName,
  ) {
    final saved = savedByName[fresh.clipName];
    if (saved != null) {
      return saved.copyWith(
        clipPath: fresh.clipPath,
        durationSeconds:
            fresh.durationSeconds > 0 ? fresh.durationSeconds : null,
        width: fresh.width > 0 ? fresh.width : null,
        height: fresh.height > 0 ? fresh.height : null,
      );
    }
    final ledger = ledgerByName[fresh.clipName];
    if (ledger != null) {
      return fresh.copyWith(
        selected: false,
        status: YouTubeItemStatus.published,
        videoId: ledger.videoId,
        studioUrl: ledger.studioUrl,
        publishAtUtc: ledger.publishAtUtc,
      );
    }
    return fresh;
  }

  /// Sanitizes queued items against blocked movie, show, and source filename terms.
  static List<YouTubePublishItem> sanitizeQueueItems({
    required List<YouTubePublishItem> items,
    required ScheduleCadenceConfig cadence,
    required String playlistUrl,
    String sourceTitle = '',
  }) {
    if (!cadence.excludeMovieNames) return items;
    return items.map((it) {
      final norm = YouTubeMetadataNormalizer.normalize(
        rawTitle: it.title,
        rawDescription: it.description,
        rawTags: it.tags,
        categoryId: it.categoryId,
        seriesTitle: cadence.seriesTitle,
        partIndex: it.partIndex,
        totalParts: it.totalParts,
        playlistUrl: playlistUrl,
        isShort: it.resolveIsShort(cadence),
        defaultLanguage: it.effectiveLanguage(cadence),
        defaultAudioLanguage: it.effectiveAudioLanguage(cadence),
        pinnedComment: it.pinnedComment,
        containsSyntheticMedia: it.effectiveSyntheticMedia(cadence),
        source: it.aiSource,
        excludeMovieNames: true,
        sourceNames: [if (sourceTitle.isNotEmpty) sourceTitle, it.clipName],
        blockedTerms: it.blockedTerms,
        niche: cadence.niche,
      );
      return it.copyWith(
        title: norm.title,
        description: norm.description,
        tags: norm.tags,
        pinnedComment: norm.pinnedComment,
      );
    }).toList();
  }

  /// Fast native header probe first (0 temp copy on Android SAF/MediaStore),
  /// falling back to [VideoProcessor.getMetadata] for local paths/precision.
  static Future<List<YouTubePublishItem>> probeMissingDimensions(
    List<YouTubePublishItem> items,
    VideoProcessor processor,
  ) async {
    var changed = false;
    final updated = List<YouTubePublishItem>.from(items);
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.width > 0 && item.height > 0 && item.durationSeconds > 0.001) {
        continue;
      }
      if (item.clipPath.isEmpty ||
          (!item.clipPath.startsWith('content://') &&
              !await File(item.clipPath).exists())) {
        continue;
      }
      try {
        var probedDur = 0.0;
        var nextW = item.width;
        var nextH = item.height;
        if (Platform.isAndroid) {
          final hdr = await StorageBridge.probeMediaHeader(item.clipPath);
          if (hdr != null) {
            if (hdr.durationMs > 0) probedDur = hdr.durationMs / 1000.0;
            if (nextW <= 0 && hdr.width > 0) nextW = hdr.width;
            if (nextH <= 0 && hdr.height > 0) nextH = hdr.height;
          }
        }
        if (nextW <= 0 || nextH <= 0 || probedDur <= 0.001) {
          final meta = await processor.getMetadata(item.clipPath);
          if (meta.duration.inMilliseconds > 0) {
            probedDur = meta.duration.inMilliseconds / 1000.0;
          }
          if (nextW <= 0 && meta.width > 0) nextW = meta.width;
          if (nextH <= 0 && meta.height > 0) nextH = meta.height;
        }
        final nextDur = probedDur > 0.001 ? probedDur : item.durationSeconds;
        if (nextW != item.width ||
            nextH != item.height ||
            (nextDur - item.durationSeconds).abs() > 0.0005) {
          updated[i] = item.copyWith(
            width: nextW,
            height: nextH,
            durationSeconds: nextDur,
          );
          changed = true;
        }
      } catch (_) {}
    }
    return changed ? updated : const [];
  }
}
