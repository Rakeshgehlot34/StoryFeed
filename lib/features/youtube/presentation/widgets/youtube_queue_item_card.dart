import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_schedule_calculator.dart';

/// Queue list card showing clip part, SHORT/VIDEO format badge, schedule time,
/// thumbnail/AI-disclosure indicators, upload status pill, and quick edit button.
class YouTubeQueueItemCard extends StatelessWidget {
  final YouTubePublishItem item;
  final ScheduleCadenceConfig cadence;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;

  const YouTubeQueueItemCard({
    super.key,
    required this.item,
    required this.cadence,
    required this.onToggle,
    required this.onEdit,
  });

  String _formatVisibility() {
    final effMode = item.effectivePublishMode(cadence);
    if (effMode == YouTubePublishMode.publicNow) return 'Public Now';
    if (effMode == YouTubePublishMode.unlistedNow) return 'Unlisted Now';
    if (effMode == YouTubePublishMode.privateDraft ||
        item.publishAtUtc.isEmpty) {
      return 'Private Draft';
    }
    final dt = DateTime.tryParse(item.publishAtUtc)?.toLocal();
    if (dt == null) return item.publishAtUtc;
    final period = YouTubeScheduleCalculator.classifyPeriodLabel(dt);
    return '${dt.month}/${dt.day} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')} '
        '($period)';
  }

  ({Color bg, Color fg, String label}) _statusColors(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return switch (item.status) {
      YouTubeItemStatus.pending => (
          bg: cs.surfaceContainerHighest,
          fg: cs.onSurfaceVariant,
          label: 'PENDING',
        ),
      YouTubeItemStatus.aiReady => (
          bg: cs.tertiaryContainer,
          fg: cs.onTertiaryContainer,
          label: switch (item.aiSource) {
            'gemini' => 'GEMINI AI',
            'openai' => 'OPENAI AI',
            'groq' => 'GROQ AI',
            'openrouter' => 'OPENROUTER',
            'ollama' => 'OLLAMA AI',
            'custom' => 'CUSTOM AI',
            _ => 'SEO READY',
          },
        ),
      YouTubeItemStatus.uploading => (
          bg: cs.primaryContainer,
          fg: cs.onPrimaryContainer,
          label: 'UPLOADING',
        ),
      YouTubeItemStatus.published => (
          bg: Colors.green.withValues(alpha: 0.2),
          fg: Colors.greenAccent,
          label: item.publishAtUtc.isEmpty ? 'UPLOADED' : 'SCHEDULED',
        ),
      YouTubeItemStatus.failed => (
          bg: cs.errorContainer,
          fg: cs.onErrorContainer,
          label: 'FAILED',
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final badge = _statusColors(context);
    final fmtLabel = item.resolveIsShort(cadence) ? 'SHORT' : 'VIDEO';
    final flags = <String>[
      if (item.customThumbnailPath.isNotEmpty) 'Thumb',
      if (item.effectiveSyntheticMedia(cadence)) 'AI-Disc',
      if (item.pinnedComment.isNotEmpty) 'Comment',
    ];
    final extra = flags.isEmpty ? '' : ' • ${flags.join(' • ')}';

    return Card(
      margin: const EdgeInsets.only(bottom: AppTokens.spaceSm),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        side: BorderSide(
          color: item.status == YouTubeItemStatus.failed
              ? cs.error
              : (item.selected ? cs.primary : cs.outlineVariant),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.spaceSm,
          vertical: AppTokens.spaceXs,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Checkbox(
                  value: item.selected,
                  onChanged: (val) => onToggle(val ?? false),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.totalParts > 1
                            ? 'Part ${item.partIndex}: ${item.title}'
                            : item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '[$fmtLabel] ${_formatVisibility()} • ${item.tags.length} tags$extra',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.exceedsShortsCap &&
                                item.effectiveFormat(cadence) !=
                                    YouTubeVideoFormat.standardVideo
                            ? 'Length: ${item.formattedDurationWithMs} • >180s uploads as Video'
                            : 'Length: ${item.formattedDurationWithMs}${item.width > 0 && item.height > 0 ? ' • ${item.width}×${item.height}' : ''}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontSize: 11,
                              color: item.exceedsShortsCap &&
                                      item.effectiveFormat(cadence) !=
                                          YouTubeVideoFormat.standardVideo
                                  ? cs.error
                                  : cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppTokens.spaceXs),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: badge.bg,
                        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                      ),
                      child: Text(
                        badge.label,
                        style: TextStyle(
                          color: badge.fg,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      tooltip: 'Edit Clip Studio Metadata',
                      onPressed: onEdit,
                    ),
                  ],
                ),
              ],
            ),
            if (item.errorMessage.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 44, bottom: 4),
                child: Text(
                  'Issue: ${item.errorMessage}',
                  style: TextStyle(color: cs.error, fontSize: 11),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
