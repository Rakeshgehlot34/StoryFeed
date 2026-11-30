import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_schedule_calculator.dart';
import 'youtube_skip_calendar_section.dart';

/// Responsive local-time window selector (Morning, Afternoon, Evening, Before Night),
/// Max/Day cap, and weekday/date skip rules.
class YouTubeDailySchedulePanel extends StatefulWidget {
  final ScheduleCadenceConfig cadence;
  final TextEditingController extraSlotsCtrl;
  final bool isCompact;
  final ValueChanged<ScheduleCadenceConfig> onCadenceChanged;

  const YouTubeDailySchedulePanel({
    super.key,
    required this.cadence,
    required this.extraSlotsCtrl,
    required this.isCompact,
    required this.onCadenceChanged,
  });

  @override
  State<YouTubeDailySchedulePanel> createState() =>
      _YouTubeDailySchedulePanelState();
}

class _YouTubeDailySchedulePanelState extends State<YouTubeDailySchedulePanel> {
  final Map<String, ({bool enabled, String time})> _windows = {
    for (final w in YouTubeScheduleCalculator.standardWindows)
      w.id: (enabled: true, time: w.defaultTime),
  };

  @override
  void initState() {
    super.initState();
    _seedWindowsFromCadence(widget.cadence.dailySlots);
  }

  void _seedWindowsFromCadence(List<String> slots) {
    const std = YouTubeScheduleCalculator.standardWindows;
    if (slots.length == std.length &&
        slots.every((s) => std.any((w) => w.defaultTime == s))) {
      return;
    }
    final slotSet = slots.toSet();
    for (final w in std) {
      _windows[w.id] = (
        enabled: slotSet.contains(w.defaultTime),
        time: w.defaultTime,
      );
    }
  }

  void _syncSlotsToCadence() {
    final combined = <String>{
      for (final entry in _windows.values)
        if (entry.enabled) entry.time,
    };
    for (final raw in widget.extraSlotsCtrl.text.split(',')) {
      final trimmed = raw.trim();
      if (RegExp(r'^\d{1,2}:\d{2}$').hasMatch(trimmed)) {
        final p = trimmed.split(':');
        final hh = int.tryParse(p[0]);
        final mm = int.tryParse(p[1]);
        if (hh != null && hh <= 23 && mm != null && mm <= 59) {
          combined.add('${p[0].padLeft(2, '0')}:${p[1]}');
        }
      }
    }
    final sorted = combined.toList()..sort();
    widget.onCadenceChanged(widget.cadence.copyWith(dailySlots: sorted));
  }

  Future<void> _pickWindowTime(String id, String currentTime) async {
    final p = currentTime.split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: int.tryParse(p[0]) ?? 9,
        minute: int.tryParse(p[1]) ?? 0,
      ),
    );
    if (picked == null) return;
    final formatted =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() => _windows[id] = (enabled: true, time: formatted));
    _syncSlotsToCadence();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.cadence;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (c.publishMode == YouTubePublishMode.dailySlots) ...[
          const SizedBox(height: AppTokens.spaceSm),
          Text(
            'Daily Local Time Windows (Your Device Time)',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: AppTokens.spaceXs),
          ...YouTubeScheduleCalculator.standardWindows.map(_buildWindowRow),
          const SizedBox(height: AppTokens.spaceXs),
          TextField(
            controller: widget.extraSlotsCtrl,
            decoration: const InputDecoration(
              labelText: 'Extra Custom Times (Optional HH:MM)',
              hintText: 'e.g. 10:15, 22:30',
              isDense: true,
            ),
            onChanged: (_) => _syncSlotsToCadence(),
          ),
        ],
        const SizedBox(height: AppTokens.spaceSm),
        _buildMaxPerDayRow(context, c),
        const SizedBox(height: AppTokens.spaceSm),
        YouTubeSkipCalendarSection(
          cadence: c,
          onCadenceChanged: widget.onCadenceChanged,
        ),
      ],
    );
  }

  Widget _buildWindowRow(({String id, String label, String defaultTime}) w) {
    final state = _windows[w.id] ?? (enabled: true, time: w.defaultTime);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Checkbox(
            visualDensity: VisualDensity.compact,
            value: state.enabled,
            onChanged: (v) {
              setState(
                () => _windows[w.id] = (enabled: v ?? false, time: state.time),
              );
              _syncSlotsToCadence();
            },
          ),
          Expanded(
            child: Text(
              w.label,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            ),
            onPressed:
                state.enabled ? () => _pickWindowTime(w.id, state.time) : null,
            child: Text(state.time),
          ),
        ],
      ),
    );
  }

  Widget _buildMaxPerDayRow(BuildContext context, ScheduleCadenceConfig c) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppTokens.spaceSm,
      runSpacing: AppTokens.spaceXs,
      children: [
        Text(
          'Max Videos / Day: ${c.maxPerDay}',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Decrease daily limit',
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: c.maxPerDay > 1
                  ? () => widget.onCadenceChanged(
                        c.copyWith(maxPerDay: c.maxPerDay - 1),
                      )
                  : null,
            ),
            Text('${c.maxPerDay}'),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Increase daily limit',
              icon: const Icon(Icons.add_circle_outline),
              onPressed: c.maxPerDay < 24
                  ? () => widget.onCadenceChanged(
                        c.copyWith(maxPerDay: c.maxPerDay + 1),
                      )
                  : null,
            ),
          ],
        ),
      ],
    );
  }
}
