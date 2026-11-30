import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';

/// Configuration card for AI SEO context and sequential YouTube scheduling cadence.
class YouTubeScheduleCard extends StatefulWidget {
  final ScheduleCadenceConfig cadence;
  final bool isGeneratingAi;
  final ValueChanged<ScheduleCadenceConfig> onCadenceChanged;
  final VoidCallback onGenerateAi;
  final VoidCallback onApplySchedule;

  const YouTubeScheduleCard({
    super.key,
    required this.cadence,
    required this.isGeneratingAi,
    required this.onCadenceChanged,
    required this.onGenerateAi,
    required this.onApplySchedule,
  });

  @override
  State<YouTubeScheduleCard> createState() => _YouTubeScheduleCardState();
}

class _YouTubeScheduleCardState extends State<YouTubeScheduleCard> {
  late final TextEditingController _seriesCtrl;
  late final TextEditingController _nicheCtrl;
  late final TextEditingController _langCtrl;
  late final TextEditingController _intervalCtrl;
  late final TextEditingController _slotsCtrl;

  @override
  void initState() {
    super.initState();
    _seriesCtrl = TextEditingController(text: widget.cadence.seriesTitle);
    _nicheCtrl = TextEditingController(text: widget.cadence.niche);
    _langCtrl = TextEditingController(text: widget.cadence.language);
    _intervalCtrl = TextEditingController(
      text: widget.cadence.intervalHours.toStringAsFixed(1),
    );
    _slotsCtrl = TextEditingController(
      text: widget.cadence.dailySlots.join(', '),
    );
  }

  @override
  void didUpdateWidget(covariant YouTubeScheduleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cadence.seriesTitle != widget.cadence.seriesTitle &&
        _seriesCtrl.text.isEmpty) {
      _seriesCtrl.text = widget.cadence.seriesTitle;
    }
  }

  @override
  void dispose() {
    _seriesCtrl.dispose();
    _nicheCtrl.dispose();
    _langCtrl.dispose();
    _intervalCtrl.dispose();
    _slotsCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickStartDateTime(BuildContext context) async {
    final now = DateTime.now();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: widget.cadence.startLocal,
      firstDate: now,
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
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final c = widget.cadence;

    return Card(
      elevation: 0,
      color: cs.surfaceContainerHighest.withValues(alpha: 0.3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'AI Reach SEO & Schedule Cadence',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _seriesCtrl,
              decoration: const InputDecoration(
                labelText: 'Series / Movie Title',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) =>
                  widget.onCadenceChanged(c.copyWith(seriesTitle: v)),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _nicheCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Niche',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) =>
                        widget.onCadenceChanged(c.copyWith(niche: v)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _langCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Language',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) =>
                        widget.onCadenceChanged(c.copyWith(language: v)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<YouTubePublishMode>(
              segments: const [
                ButtonSegment(
                  value: YouTubePublishMode.interval,
                  label: Text('Interval'),
                ),
                ButtonSegment(
                  value: YouTubePublishMode.dailySlots,
                  label: Text('Daily Slots'),
                ),
                ButtonSegment(
                  value: YouTubePublishMode.privateDraft,
                  label: Text('Draft'),
                ),
              ],
              selected: {c.publishMode},
              onSelectionChanged: (sel) => widget.onCadenceChanged(
                c.copyWith(publishMode: sel.first),
              ),
            ),
            if (c.publishMode != YouTubePublishMode.privateDraft) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.calendar_today_rounded, size: 15),
                      label: Text(
                        '${c.startLocal.month}/${c.startLocal.day} ${c.startLocal.hour.toString().padLeft(2, '0')}:${c.startLocal.minute.toString().padLeft(2, '0')}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onPressed: () => _pickStartDateTime(context),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (c.publishMode == YouTubePublishMode.interval)
                    Expanded(
                      child: TextField(
                        controller: _intervalCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Gap (Hours)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          final parsed = double.tryParse(v);
                          if (parsed != null && parsed >= 0.25) {
                            widget.onCadenceChanged(
                              c.copyWith(intervalHours: parsed),
                            );
                          }
                        },
                      ),
                    )
                  else
                    Expanded(
                      child: TextField(
                        controller: _slotsCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Slots (HH:MM, ...)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          final list = v
                              .split(',')
                              .map((s) => s.trim())
                              .where((s) => s.isNotEmpty)
                              .toList();
                          if (list.isNotEmpty) {
                            widget.onCadenceChanged(
                              c.copyWith(dailySlots: list),
                            );
                          }
                        },
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Auto-Create & Link Series Playlist'),
              value: c.createSeriesPlaylist,
              onChanged: (v) =>
                  widget.onCadenceChanged(c.copyWith(createSeriesPlaylist: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Made for Kids (COPPA)'),
              value: c.madeForKids,
              onChanged: (v) =>
                  widget.onCadenceChanged(c.copyWith(madeForKids: v)),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    icon: widget.isGeneratingAi
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome, size: 16),
                    label: Text(
                      widget.isGeneratingAi
                          ? 'Analyzing...'
                          : 'Generate AI SEO',
                    ),
                    onPressed:
                        widget.isGeneratingAi ? null : widget.onGenerateAi,
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: widget.onApplySchedule,
                  child: const Text('Apply Schedule'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
