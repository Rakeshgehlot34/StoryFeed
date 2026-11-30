import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';

/// Responsive start timestamp picker and optional interval-hours editor.
class YouTubeScheduleTimingRow extends StatelessWidget {
  final ScheduleCadenceConfig cadence;
  final TextEditingController intervalCtrl;
  final bool isCompact;
  final VoidCallback onPickStart;
  final ValueChanged<ScheduleCadenceConfig> onCadenceChanged;

  const YouTubeScheduleTimingRow({
    super.key,
    required this.cadence,
    required this.intervalCtrl,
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
      label: Text(
        'Start Not Before: $startLabel',
        overflow: TextOverflow.ellipsis,
      ),
    );

    if (cadence.publishMode != YouTubePublishMode.interval) {
      return Padding(
        padding: const EdgeInsets.only(top: AppTokens.spaceSm),
        child: startBtn,
      );
    }

    final gapField = TextField(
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
    );

    if (isCompact) {
      return Padding(
        padding: const EdgeInsets.only(top: AppTokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            startBtn,
            const SizedBox(height: AppTokens.spaceXs),
            gapField,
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
          Expanded(flex: 2, child: gapField),
        ],
      ),
    );
  }
}
