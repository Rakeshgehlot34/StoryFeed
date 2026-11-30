import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';

/// Card representing one Short inside the editable YouTube publishing queue.
class YouTubeQueueItemCard extends StatelessWidget {
  final YouTubePublishItem item;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;

  const YouTubeQueueItemCard({
    super.key,
    required this.item,
    required this.onToggle,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isFailed = item.status == YouTubeItemStatus.failed;
    final isPublished = item.status == YouTubeItemStatus.published;

    final badgeColor = switch (item.status) {
      YouTubeItemStatus.published => Colors.green,
      YouTubeItemStatus.failed => cs.error,
      YouTubeItemStatus.uploading => cs.primary,
      YouTubeItemStatus.aiReady => Colors.deepPurpleAccent,
      YouTubeItemStatus.pending => cs.onSurfaceVariant,
    };
    final badgeLabel = switch (item.status) {
      YouTubeItemStatus.published =>
        item.publishAtUtc != null ? 'SCHEDULED' : 'UPLOADED',
      YouTubeItemStatus.failed => 'FAILED',
      YouTubeItemStatus.uploading => 'UPLOADING',
      YouTubeItemStatus.aiReady =>
        item.aiSource == 'gemini' ? 'GEMINI AI' : 'SEO READY',
      YouTubeItemStatus.pending => 'PENDING',
    };

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: isFailed ? cs.errorContainer.withValues(alpha: 0.16) : cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isFailed
              ? cs.error
              : isPublished
                  ? Colors.green.withValues(alpha: 0.6)
                  : item.selected
                      ? cs.primary.withValues(alpha: 0.5)
                      : cs.outlineVariant.withValues(alpha: 0.4),
          width: (isFailed || isPublished || item.selected) ? 1.4 : 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Checkbox(
                  value: item.selected,
                  onChanged: isPublished ? null : (v) => onToggle(v ?? false),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Part ${item.partIndex}: ${item.title}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${_formatSlot(item.publishAtUtc)} • ${item.tags.length} tags',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    badgeLabel,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: badgeColor,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Edit Title, Description & Tags',
                  icon: const Icon(Icons.edit_outlined, size: 19),
                  onPressed: onEdit,
                ),
              ],
            ),
            if (item.errorMessage != null && item.errorMessage!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 12, top: 4),
                child: Text(
                  item.errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatSlot(String? isoUtc) {
    if (isoUtc == null || isoUtc.isEmpty) return 'Private Draft';
    final parsed = DateTime.tryParse(isoUtc)?.toLocal();
    if (parsed == null) return isoUtc;
    return '${parsed.month}/${parsed.day} ${parsed.hour.toString().padLeft(2, '0')}:${parsed.minute.toString().padLeft(2, '0')}';
  }
}
