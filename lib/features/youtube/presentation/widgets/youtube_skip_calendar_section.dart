import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../../../shared/services/app_messenger.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_schedule_calculator.dart';

/// Responsive selector for active/skipped weekdays (`Mon..Sun`) and specific skip dates.
class YouTubeSkipCalendarSection extends StatelessWidget {
  final ScheduleCadenceConfig cadence;
  final ValueChanged<ScheduleCadenceConfig> onCadenceChanged;

  const YouTubeSkipCalendarSection({
    super.key,
    required this.cadence,
    required this.onCadenceChanged,
  });

  static const _weekdays = [
    (id: 1, label: 'Mon'),
    (id: 2, label: 'Tue'),
    (id: 3, label: 'Wed'),
    (id: 4, label: 'Thu'),
    (id: 5, label: 'Fri'),
    (id: 6, label: 'Sat'),
    (id: 7, label: 'Sun'),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Active Days (Tap a day to skip)',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        const SizedBox(height: AppTokens.spaceXs),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: _weekdays.map((wd) {
            final isSkipped = cadence.skipWeekdays.contains(wd.id);
            return FilterChip(
              label: Text(
                wd.label,
                style: TextStyle(
                  decoration: isSkipped ? TextDecoration.lineThrough : null,
                ),
              ),
              selected: !isSkipped,
              onSelected: (active) => _toggleWeekday(context, wd.id, active),
            );
          }).toList(),
        ),
        const SizedBox(height: AppTokens.spaceSm),
        _buildSkipDates(context),
      ],
    );
  }

  void _toggleWeekday(BuildContext context, int id, bool active) {
    final next = List<int>.from(cadence.skipWeekdays);
    if (active) {
      next.remove(id);
    } else {
      if (next.length >= 6) {
        AppMessenger.showInfo(
          context,
          'Keep at least 1 active publishing day per week.',
        );
        return;
      }
      next.add(id);
    }
    next.sort();
    onCadenceChanged(cadence.copyWith(skipWeekdays: next));
  }

  Widget _buildSkipDates(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppTokens.spaceSm,
          children: [
            Text(
              'Skip Specific Dates',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            TextButton.icon(
              icon: const Icon(Icons.event_busy_outlined, size: 16),
              label: const Text('+ Add Skip Date'),
              onPressed: () => _pickSkipDate(context),
            ),
          ],
        ),
        if (cadence.skipDates.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: cadence.skipDates.map((d) {
              return InputChip(
                label: Text(d),
                onDeleted: () {
                  final next =
                      cadence.skipDates.where((item) => item != d).toList();
                  onCadenceChanged(cadence.copyWith(skipDates: next));
                },
              );
            }).toList(),
          ),
      ],
    );
  }

  Future<void> _pickSkipDate(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now.subtract(const Duration(days: 1)),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (picked == null) return;
    final ymd = YouTubeScheduleCalculator.formatYmd(picked);
    if (!cadence.skipDates.contains(ymd)) {
      final next = [...cadence.skipDates, ymd]..sort();
      onCadenceChanged(cadence.copyWith(skipDates: next));
    }
  }
}

