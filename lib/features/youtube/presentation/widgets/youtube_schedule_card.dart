import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_studio_options_panel.dart';

/// Card for configuring series context, video format (Shorts vs Standard Video),
/// publishing visibility/scheduling cadence, Studio defaults, and batch AI SEO.
class YouTubeScheduleCard extends StatefulWidget {
  final ScheduleCadenceConfig cadence;
  final bool isGeneratingAi;
  final ValueChanged<ScheduleCadenceConfig> onCadenceChanged;
  final VoidCallback onGenerateAiAll;
  final VoidCallback onApplySchedule;

  const YouTubeScheduleCard({
    super.key,
    required this.cadence,
    required this.isGeneratingAi,
    required this.onCadenceChanged,
    required this.onGenerateAiAll,
    required this.onApplySchedule,
  });

  @override
  State<YouTubeScheduleCard> createState() => _YouTubeScheduleCardState();
}

class _YouTubeScheduleCardState extends State<YouTubeScheduleCard> {
  late final TextEditingController _seriesCtrl;
  late final TextEditingController _nicheCtrl;
  late final TextEditingController _intervalCtrl;
  late final TextEditingController _slotsCtrl;

  @override
  void initState() {
    super.initState();
    _seriesCtrl = TextEditingController(text: widget.cadence.seriesTitle);
    _nicheCtrl = TextEditingController(text: widget.cadence.niche);
    _intervalCtrl = TextEditingController(
      text: widget.cadence.intervalHours.toString(),
    );
    _slotsCtrl = TextEditingController(
      text: widget.cadence.dailySlots.join(', '),
    );
  }

  @override
  void didUpdateWidget(covariant YouTubeScheduleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cadence.seriesTitle != widget.cadence.seriesTitle &&
        _seriesCtrl.text != widget.cadence.seriesTitle) {
      _seriesCtrl.text = widget.cadence.seriesTitle;
    }
  }

  @override
  void dispose() {
    _seriesCtrl.dispose();
    _nicheCtrl.dispose();
    _intervalCtrl.dispose();
    _slotsCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickStartDateTime(BuildContext context) async {
    final now = DateTime.now();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: widget.cadence.startLocal.isAfter(now)
          ? widget.cadence.startLocal
          : now,
      firstDate: now.subtract(const Duration(days: 1)),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (pickedDate == null || !context.mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(widget.cadence.startLocal),
    );
    if (pickedTime == null) return;
    widget.onCadenceChanged(
      widget.cadence.copyWith(
        startLocal: DateTime(
          pickedDate.year,
          pickedDate.month,
          pickedDate.day,
          pickedTime.hour,
          pickedTime.minute,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.cadence;
    return SectionCard(
      title: 'AI Reach SEO & Schedule Cadence',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSeriesAndNicheRow(c),
          const SizedBox(height: AppTokens.spaceSm),
          _buildFormatSelector(context, c),
          const SizedBox(height: AppTokens.spaceSm),
          _buildPublishModeChips(context, c),
          if (c.publishMode.isScheduled) _buildScheduleTimingRow(context, c),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Auto-Create & Link Series Playlist'),
            value: c.autoCreatePlaylist,
            onChanged: (v) =>
                widget.onCadenceChanged(c.copyWith(autoCreatePlaylist: v)),
          ),
          YouTubeStudioOptionsPanel(
            cadence: c,
            onCadenceChanged: widget.onCadenceChanged,
          ),
          const SizedBox(height: AppTokens.spaceSm),
          _buildActionButtons(),
        ],
      ),
    );
  }

  Widget _buildSeriesAndNicheRow(ScheduleCadenceConfig c) {
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: TextField(
            controller: _seriesCtrl,
            decoration: const InputDecoration(
              labelText: 'Series / Video Title',
              isDense: true,
            ),
            onChanged: (v) =>
                widget.onCadenceChanged(c.copyWith(seriesTitle: v)),
          ),
        ),
        const SizedBox(width: AppTokens.spaceSm),
        Expanded(
          flex: 2,
          child: TextField(
            controller: _nicheCtrl,
            decoration:
                const InputDecoration(labelText: 'Niche', isDense: true),
            onChanged: (v) => widget.onCadenceChanged(c.copyWith(niche: v)),
          ),
        ),
      ],
    );
  }

  Widget _buildFormatSelector(BuildContext context, ScheduleCadenceConfig c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Video Format', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: AppTokens.spaceXs),
        SegmentedButton<YouTubeVideoFormat>(
          segments: YouTubeVideoFormat.values
              .map((f) => ButtonSegment(value: f, label: Text(f.label)))
              .toList(),
          selected: {c.videoFormat},
          onSelectionChanged: (s) =>
              widget.onCadenceChanged(c.copyWith(videoFormat: s.first)),
        ),
        const SizedBox(height: AppTokens.spaceXs),
        Text(
          'Auto detects vertical/square <=180s as #Shorts and landscape/longform as Standard Video.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _buildPublishModeChips(BuildContext context, ScheduleCadenceConfig c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Publish Visibility & Schedule',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        const SizedBox(height: AppTokens.spaceXs),
        Wrap(
          spacing: AppTokens.spaceXs,
          runSpacing: AppTokens.spaceXs,
          children: YouTubePublishMode.values.map((m) {
            return ChoiceChip(
              label: Text(m.label),
              selected: c.publishMode == m,
              onSelected: (_) =>
                  widget.onCadenceChanged(c.copyWith(publishMode: m)),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildScheduleTimingRow(
    BuildContext context,
    ScheduleCadenceConfig c,
  ) {
    final sl = c.startLocal;
    final startLabel = '${sl.year}-${sl.month.toString().padLeft(2, '0')}-'
        '${sl.day.toString().padLeft(2, '0')} '
        '${sl.hour.toString().padLeft(2, '0')}:${sl.minute.toString().padLeft(2, '0')}';

    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.spaceSm),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _pickStartDateTime(context),
              icon: const Icon(Icons.schedule_outlined, size: 18),
              label: Text('Start: $startLabel'),
            ),
          ),
          const SizedBox(width: AppTokens.spaceSm),
          SizedBox(
            width: 120,
            child: c.publishMode == YouTubePublishMode.interval
                ? TextField(
                    controller: _intervalCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Gap Hrs',
                      isDense: true,
                    ),
                    onChanged: (v) {
                      final hrs = double.tryParse(v);
                      if (hrs != null && hrs > 0) {
                        widget.onCadenceChanged(c.copyWith(intervalHours: hrs));
                      }
                    },
                  )
                : TextField(
                    controller: _slotsCtrl,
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
                      widget.onCadenceChanged(c.copyWith(dailySlots: list));
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons() {
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: widget.isGeneratingAi ? null : widget.onGenerateAiAll,
            icon: widget.isGeneratingAi
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome, size: 18),
            label: Text(
              widget.isGeneratingAi ? 'Analyzing...' : 'Generate AI SEO',
            ),
          ),
        ),
        const SizedBox(width: AppTokens.spaceSm),
        OutlinedButton.icon(
          onPressed: widget.onApplySchedule,
          icon: const Icon(Icons.update, size: 18),
          label: const Text('Apply'),
        ),
      ],
    );
  }
}
