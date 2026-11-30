import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';

/// Responsive start timestamp picker and interval-hours / daily-slots editor.
class YouTubeScheduleTimingRow extends StatelessWidget {
  final ScheduleCadenceConfig cadence;
  final TextEditingController intervalCtrl;
  final TextEditingController slotsCtrl;
  final bool isCompact;
  final VoidCallback onPickStart;
  final ValueChanged<ScheduleCadenceConfig> onCadenceChanged;

  const YouTubeScheduleTimingRow({
    super.key,
    required this.cadence,
    required this.intervalCtrl,
    required this.slotsCtrl,
    required this.isCompact,
    required this.onPickStart,
    required this.onCadenceChanged,
  });

  @override
  Widget build(BuildContext context) {
    final sl = cadence.startLocal;
    final startLabel = '${sl.year}-${sl.month.toString().padLeft(2, '0')}-'
        '${sl.day.toString().padLeft(2, '0')} '
        '${sl.hour.toString().padLeft(2, '0')}:${sl.minute.toString().padLeft(2, '0')}';

    final startBtn = OutlinedButton.icon(
      onPressed: onPickStart,
      icon: const Icon(Icons.schedule_outlined, size: 18),
      label: Text('Start: $startLabel', overflow: TextOverflow.ellipsis),
    );
    final gapOrSlots = cadence.publishMode == YouTubePublishMode.interval
        ? TextField(
            controller: intervalCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Gap Hrs',
              isDense: true,
            ),
            onChanged: (v) {
              final hrs = double.tryParse(v);
              if (hrs != null && hrs > 0) {
                onCadenceChanged(cadence.copyWith(intervalHours: hrs));
              }
            },
          )
        : TextField(
            controller: slotsCtrl,
            decoration: const InputDecoration(
              labelText: 'Daily HH:MM',
              isDense: true,
            ),
            onChanged: (v) {
              final list = v
                  .split(',')
                  .map((e) => e.trim())
                  .where((e) => e.isNotEmpty)
                  .toList();
              onCadenceChanged(cadence.copyWith(dailySlots: list));
            },
          );

    if (isCompact) {
      return Padding(
        padding: const EdgeInsets.only(top: AppTokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            startBtn,
            const SizedBox(height: AppTokens.spaceXs),
            gapOrSlots,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.spaceSm),
      child: Row(
        children: [
          Expanded(flex: 3, child: startBtn),
          const SizedBox(width: AppTokens.spaceSm),
          Expanded(flex: 2, child: gapOrSlots),
        ],
      ),
    );
  }
}

