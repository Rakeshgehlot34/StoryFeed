import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_daily_schedule_panel.dart';
import 'youtube_schedule_timing_row.dart';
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
    _slotsCtrl = TextEditingController();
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
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 340;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildSeriesAndNicheFields(c, isCompact),
              _buildSwitchTile(
                title: 'Block Movie & Show Names',
                subtitle:
                    'Hides film, series, actor & filenames from AI, titles, descriptions & tags',
                value: c.excludeMovieNames,
                onChanged: (v) =>
                    widget.onCadenceChanged(c.copyWith(excludeMovieNames: v)),
              ),
              const SizedBox(height: AppTokens.spaceXs),
              _buildFormatSelector(context, c),
              const SizedBox(height: AppTokens.spaceSm),
              YouTubePublishModeChips(
                cadence: c,
                onCadenceChanged: widget.onCadenceChanged,
              ),
              if (c.publishMode.isScheduled) ...[
                YouTubeScheduleTimingRow(
                  cadence: c,
                  intervalCtrl: _intervalCtrl,
                  isCompact: isCompact,
                  onPickStart: () => _pickStartDateTime(context),
                  onCadenceChanged: widget.onCadenceChanged,
                ),
                YouTubeDailySchedulePanel(
                  cadence: c,
                  extraSlotsCtrl: _slotsCtrl,
                  isCompact: isCompact,
                  onCadenceChanged: widget.onCadenceChanged,
                ),
              ],
              _buildSwitchTile(
                title: 'Auto-Create & Link Series Playlist',
                subtitle: 'Links Parts 1..N together to boost watch-time',
                value: c.autoCreatePlaylist,
                onChanged: (v) =>
                    widget.onCadenceChanged(c.copyWith(autoCreatePlaylist: v)),
              ),
              YouTubeStudioOptionsPanel(
                cadence: c,
                onCadenceChanged: widget.onCadenceChanged,
              ),
              const SizedBox(height: AppTokens.spaceSm),
              _buildActionButtons(isCompact),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSwitchTile({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) =>
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(title),
        subtitle: Text(subtitle),
        value: value,
        onChanged: onChanged,
      );

  Widget _buildSeriesAndNicheFields(ScheduleCadenceConfig c, bool isCompact) {
    final seriesField = TextField(
      controller: _seriesCtrl,
      decoration: InputDecoration(
        labelText: c.excludeMovieNames
            ? 'Safe Story Topic (No Movie Names)'
            : 'Series / Video Title',
        isDense: true,
      ),
      onChanged: (v) => widget.onCadenceChanged(c.copyWith(seriesTitle: v)),
    );
    final nicheField = TextField(
      controller: _nicheCtrl,
      decoration: const InputDecoration(labelText: 'Niche', isDense: true),
      onChanged: (v) => widget.onCadenceChanged(c.copyWith(niche: v)),
    );
    if (isCompact) {
      return Column(
        children: [
          seriesField,
          const SizedBox(height: AppTokens.spaceXs),
          nicheField,
        ],
      );
    }
    return Row(
      children: [
        Expanded(flex: 3, child: seriesField),
        const SizedBox(width: AppTokens.spaceSm),
        Expanded(flex: 2, child: nicheField),
      ],
    );
  }

  Widget _buildFormatSelector(BuildContext context, ScheduleCadenceConfig c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Video Format', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: AppTokens.spaceXs),
        Wrap(
          spacing: AppTokens.spaceXs,
          runSpacing: AppTokens.spaceXs,
          children: YouTubeVideoFormat.values.map((f) {
            return ChoiceChip(
              label: Text(f.label),
              selected: c.videoFormat == f,
              onSelected: (_) =>
                  widget.onCadenceChanged(c.copyWith(videoFormat: f)),
            );
          }).toList(),
        ),
        const SizedBox(height: AppTokens.spaceXs),
        Text(
          'Auto detects vertical/square <=180s as #Shorts and landscape/longform as Standard Video.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _buildActionButtons(bool isCompact) {
    final genBtn = FilledButton.icon(
      onPressed: widget.isGeneratingAi ? null : widget.onGenerateAiAll,
      icon: widget.isGeneratingAi
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.auto_awesome, size: 18),
      label: Text(widget.isGeneratingAi ? 'Analyzing...' : 'Generate AI SEO'),
    );
    final applyBtn = OutlinedButton.icon(
      onPressed: widget.onApplySchedule,
      icon: const Icon(Icons.update, size: 18),
      label: const Text('Apply'),
    );

    if (isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          genBtn,
          const SizedBox(height: AppTokens.spaceXs),
          applyBtn,
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: genBtn),
        const SizedBox(width: AppTokens.spaceSm),
        applyBtn,
      ],
    );
  }
}
