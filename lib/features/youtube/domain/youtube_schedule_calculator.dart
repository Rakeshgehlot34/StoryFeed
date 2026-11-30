import 'models/youtube_publish_models.dart';

/// Pure deterministic scheduler computing sequential future UTC ISO-8601 `publishAt`
/// timestamps (`YYYY-MM-DDTHH:MM:SSZ`) for YouTube Data API v3 staggered Shorts drops.
class YouTubeScheduleCalculator {
  YouTubeScheduleCalculator._();

  /// Computes [count] chronological future UTC ISO timestamps matching [config].
  /// Returns empty strings when [config.publishMode] is [YouTubePublishMode.privateDraft].
  static List<String> computeTimestamps({
    required int count,
    required ScheduleCadenceConfig config,
    DateTime? nowUtcOverride,
  }) {
    if (count <= 0) return const [];
    if (config.publishMode == YouTubePublishMode.privateDraft) {
      return List.filled(count, '');
    }

    final nowUtc = (nowUtcOverride ?? DateTime.now()).toUtc();
    final minFutureUtc = nowUtc.add(const Duration(minutes: 5));
    var effectiveStartUtc = config.startLocal.toUtc();
    if (effectiveStartUtc.isBefore(minFutureUtc)) {
      effectiveStartUtc = minFutureUtc;
    }

    if (config.publishMode == YouTubePublishMode.dailySlots &&
        config.dailySlots.isNotEmpty) {
      return _computeDailySlots(
        count: count,
        effectiveStartUtc: effectiveStartUtc,
        rawSlots: config.dailySlots,
        localOffset: config.startLocal.timeZoneOffset,
      );
    }

    final stepMinutes = (config.intervalHours * 60).round().clamp(15, 10080);
    final step = Duration(minutes: stepMinutes);
    final results = <String>[];
    var cursor = effectiveStartUtc;
    for (int i = 0; i < count; i++) {
      results.add(_formatUtcIso(cursor));
      cursor = cursor.add(step);
    }
    return results;
  }

  static List<String> _computeDailySlots({
    required int count,
    required DateTime effectiveStartUtc,
    required List<String> rawSlots,
    required Duration localOffset,
  }) {
    final parsed = <({int hour, int minute})>[];
    for (final raw in rawSlots) {
      final m = RegExp(r'^\s*(\d{1,2}):(\d{2})\s*$').firstMatch(raw);
      if (m != null) {
        final hh = int.tryParse(m.group(1) ?? '');
        final mm = int.tryParse(m.group(2) ?? '');
        if (hh != null &&
            mm != null &&
            hh >= 0 &&
            hh <= 23 &&
            mm >= 0 &&
            mm <= 59) {
          parsed.add((hour: hh, minute: mm));
        }
      }
    }
    parsed.sort(
      (a, b) => a.hour != b.hour ? a.hour - b.hour : a.minute - b.minute,
    );
    if (parsed.isEmpty) {
      parsed.addAll(const [(hour: 12, minute: 0), (hour: 18, minute: 0)]);
    }

    final startWall = effectiveStartUtc.add(localOffset);
    var dayWall = DateTime.utc(startWall.year, startWall.month, startWall.day);
    final results = <String>[];

    while (results.length < count) {
      for (final slot in parsed) {
        final candidateWall = DateTime.utc(
          dayWall.year,
          dayWall.month,
          dayWall.day,
          slot.hour,
          slot.minute,
        );
        final candidateUtc = candidateWall.subtract(localOffset);
        if (!candidateUtc.isBefore(effectiveStartUtc)) {
          results.add(_formatUtcIso(candidateUtc));
          if (results.length >= count) break;
        }
      }
      dayWall = dayWall.add(const Duration(days: 1));
    }
    return results;
  }

  static String _formatUtcIso(DateTime dt) {
    final u = dt.toUtc();
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}-${p2(u.month)}-${p2(u.day)}T'
        '${p2(u.hour)}:${p2(u.minute)}:${p2(u.second)}Z';
  }
}
