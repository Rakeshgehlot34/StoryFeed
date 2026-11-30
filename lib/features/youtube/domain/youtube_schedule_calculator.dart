import 'models/youtube_publish_models.dart';

/// Computes future UTC ISO-8601 `publishAt` slots for staggered sequential publishing.
class YouTubeScheduleCalculator {
  YouTubeScheduleCalculator._();

  static const List<({String id, String label, String defaultTime})>
      standardWindows = [
    (id: 'morning', label: 'Morning', defaultTime: '08:30'),
    (id: 'afternoon', label: 'Afternoon', defaultTime: '13:00'),
    (id: 'evening', label: 'Evening', defaultTime: '18:00'),
    (id: 'night', label: 'Before Night', defaultTime: '21:30'),
  ];

  /// Classifies a local [DateTime] into a readable time-of-day period.
  static String classifyPeriodLabel(DateTime localTime) {
    final mins = localTime.hour * 60 + localTime.minute;
    if (mins < 12 * 60) return 'Morning';
    if (mins < 17 * 60) return 'Afternoon';
    if (mins < 20 * 60 + 30) return 'Evening';
    return 'Before Night';
  }

  /// Formats a wall-clock [DateTime] date as `YYYY-MM-DD`.
  static String formatYmd(DateTime wall) {
    final y = wall.year.toString().padLeft(4, '0');
    final m = wall.month.toString().padLeft(2, '0');
    final d = wall.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Generates [count] strictly future UTC ISO-8601 timestamps matching [config].
  /// Returns empty strings for immediate (`publicNow`, `unlistedNow`) or `privateDraft` modes.
  static List<String> computeTimestamps({
    required int count,
    required ScheduleCadenceConfig config,
    DateTime? nowUtcOverride,
  }) {
    if (count <= 0) return const [];
    if (!config.publishMode.isScheduled) {
      return List.filled(count, '');
    }

    final skipWdSet =
        config.skipWeekdays.where((w) => w >= 1 && w <= 7).toSet();
    if (skipWdSet.length >= 7) {
      throw ArgumentError(
        'Cannot skip all 7 weekdays — keep at least 1 active day.',
      );
    }
    final skipDateSet = config.skipDates
        .map((d) => d.trim())
        .where((d) => d.isNotEmpty)
        .toSet();
    final capPerDay = config.maxPerDay > 0 ? config.maxPerDay : 0;

    final nowUtc = (nowUtcOverride ?? DateTime.now()).toUtc();
    final minFutureUtc = nowUtc.add(const Duration(minutes: 5));
    var effectiveStartUtc = config.startLocal.toUtc();
    if (effectiveStartUtc.isBefore(minFutureUtc)) {
      effectiveStartUtc = minFutureUtc;
    }

    final localOffset = config.startLocal.timeZoneOffset;
    if (config.publishMode == YouTubePublishMode.dailySlots) {
      return _computeDailySlots(
        count: count,
        effectiveStartUtc: effectiveStartUtc,
        rawSlots: config.dailySlots,
        localOffset: localOffset,
        maxPerDay: capPerDay,
        skipWeekdays: skipWdSet,
        skipDates: skipDateSet,
      );
    }

    return _computeIntervalSlots(
      count: count,
      effectiveStartUtc: effectiveStartUtc,
      intervalHours: config.intervalHours,
      localOffset: localOffset,
      maxPerDay: capPerDay,
      skipWeekdays: skipWdSet,
      skipDates: skipDateSet,
    );
  }

  static bool _isDayBlocked(
    DateTime wallDay,
    Set<int> skipWeekdays,
    Set<String> skipDates,
  ) {
    return skipWeekdays.contains(wallDay.weekday) ||
        skipDates.contains(formatYmd(wallDay));
  }

  static List<String> _computeIntervalSlots({
    required int count,
    required DateTime effectiveStartUtc,
    required double intervalHours,
    required Duration localOffset,
    required int maxPerDay,
    required Set<int> skipWeekdays,
    required Set<String> skipDates,
  }) {
    final stepMinutes = (intervalHours * 60).round().clamp(15, 10080);
    final step = Duration(minutes: stepMinutes);
    final startWallRef = effectiveStartUtc.add(localOffset);
    var curUtc = effectiveStartUtc;
    final perDayCounts = <String, int>{};
    final results = <String>[];
    var safety = 0;
    final maxIter = count * 500 + 3650;

    while (results.length < count && safety < maxIter) {
      safety++;
      final curWall = curUtc.add(localOffset);
      final dayKey = formatYmd(curWall);
      final dayBlocked = _isDayBlocked(curWall, skipWeekdays, skipDates);
      final dayCapped =
          maxPerDay > 0 && (perDayCounts[dayKey] ?? 0) >= maxPerDay;
      if (dayBlocked || dayCapped) {
        var nextDayWall = DateTime.utc(
          curWall.year,
          curWall.month,
          curWall.day,
          startWallRef.hour,
          startWallRef.minute,
        ).add(const Duration(days: 1));
        var hops = 0;
        while (_isDayBlocked(nextDayWall, skipWeekdays, skipDates) &&
            hops < 3650) {
          nextDayWall = nextDayWall.add(const Duration(days: 1));
          hops++;
        }
        curUtc = nextDayWall.subtract(localOffset);
        if (curUtc.isBefore(effectiveStartUtc)) {
          curUtc = effectiveStartUtc;
        }
        continue;
      }
      results.add(_formatUtcIso(curUtc));
      perDayCounts[dayKey] = (perDayCounts[dayKey] ?? 0) + 1;
      curUtc = curUtc.add(step);
    }
    return results;
  }

  static List<String> _computeDailySlots({
    required int count,
    required DateTime effectiveStartUtc,
    required List<String> rawSlots,
    required Duration localOffset,
    required int maxPerDay,
    required Set<int> skipWeekdays,
    required Set<String> skipDates,
  }) {
    final parsed = <({int hour, int minute})>[];
    final seen = <String>{};
    for (final raw in rawSlots) {
      final m = RegExp(r'^\s*(\d{1,2}):(\d{2})\s*$').firstMatch(raw);
      if (m != null) {
        final hh = int.tryParse(m.group(1) ?? '');
        final mm = int.tryParse(m.group(2) ?? '');
        if (hh != null &&
            hh >= 0 &&
            hh <= 23 &&
            mm != null &&
            mm >= 0 &&
            mm <= 59) {
          final key = '$hh:$mm';
          if (seen.add(key)) {
            parsed.add((hour: hh, minute: mm));
          }
        }
      }
    }
    if (parsed.isEmpty) {
      parsed.addAll(const [
        (hour: 8, minute: 30),
        (hour: 13, minute: 0),
        (hour: 18, minute: 0),
        (hour: 21, minute: 30),
      ]);
    }
    parsed.sort(
      (a, b) => a.hour != b.hour ? a.hour - b.hour : a.minute - b.minute,
    );

    final startWall = effectiveStartUtc.add(localOffset);
    var dayWall = DateTime.utc(startWall.year, startWall.month, startWall.day);
    final results = <String>[];
    var checkedDays = 0;
    while (results.length < count && checkedDays < 3650) {
      checkedDays++;
      if (!_isDayBlocked(dayWall, skipWeekdays, skipDates)) {
        var placedToday = 0;
        for (final slot in parsed) {
          if (maxPerDay > 0 && placedToday >= maxPerDay) break;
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
            placedToday++;
            if (results.length >= count) break;
          }
        }
      }
      dayWall = dayWall.add(const Duration(days: 1));
    }
    return results;
  }

  static String _formatUtcIso(DateTime dt) {
    final u = dt.toUtc();
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}-${p2(u.month)}-${p2(u.day)}'
        'T${p2(u.hour)}:${p2(u.minute)}:${p2(u.second)}Z';
  }
}
