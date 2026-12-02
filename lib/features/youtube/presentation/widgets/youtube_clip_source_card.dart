import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../data/youtube_clip_source_loader.dart';

/// Card inside YouTube Publish allowing users to pick a folder (SAF / Movies / Download),
/// multi-select split videos, or choose an existing device folder (including Web splits).
class YouTubeClipSourceCard extends StatelessWidget {
  final String loadedSourceTitle;
  final int loadedCount;
  final bool isLoadingSource;
  final VoidCallback onPickFolder;
  final VoidCallback onPickVideos;
  final VoidCallback onOpenDeviceFolders;
  final VoidCallback? onClearQueue;

  const YouTubeClipSourceCard({
    super.key,
    required this.loadedSourceTitle,
    required this.loadedCount,
    required this.isLoadingSource,
    required this.onPickFolder,
    required this.onPickVideos,
    required this.onOpenDeviceFolders,
    this.onClearQueue,
  });

  /// Shows a bottom sheet listing detected device video folders for one-tap loading.
  static Future<void> showDeviceFoldersSheet(
    BuildContext context, {
    required List<DeviceVideoFolderSummary> folders,
    required ValueChanged<DeviceVideoFolderSummary> onSelected,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Choose Device Video Folder',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Select a Mobile output folder or copied Web-split folder.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                if (folders.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'No video folders detected automatically. Tap "Choose Folder" or "Pick Videos" instead.',
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: folders.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (c, i) {
                        final f = folders[i];
                        return ListTile(
                          leading: const Icon(Icons.folder_copy_outlined),
                          title: Text(f.displayName),
                          subtitle: Text(
                            '${f.pathOrRelPath} • ${f.clipCount} clip(s)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () {
                            Navigator.of(ctx).pop();
                            onSelected(f);
                          },
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Card(
      elevation: 0,
      color: cs.surfaceContainerHighest.withValues(alpha: 0.3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceSm + 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.folder_open_rounded, color: cs.primary, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Load Any Video or Folder (No Split Needed)',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (loadedCount > 0 && onClearQueue != null)
                  TextButton(
                    onPressed: onClearQueue,
                    child: const Text('Clear'),
                  ),
              ],
            ),
            Text(
              loadedCount > 0
                  ? 'Loaded: ${loadedSourceTitle.isNotEmpty ? loadedSourceTitle : 'Custom Clips'} ($loadedCount video(s))'
                  : 'Pick full videos directly without splitting, choose a Web/mobile split folder, or browse device folders for AI SEO & scheduling.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppTokens.spaceSm),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: isLoadingSource ? null : onPickFolder,
                  icon: const Icon(Icons.create_new_folder_outlined, size: 17),
                  label: const Text('Choose Folder'),
                ),
                FilledButton.tonalIcon(
                  onPressed: isLoadingSource ? null : onPickVideos,
                  icon: const Icon(Icons.video_library_outlined, size: 17),
                  label: const Text('Pick Videos'),
                ),
                OutlinedButton.icon(
                  onPressed: isLoadingSource ? null : onOpenDeviceFolders,
                  icon: const Icon(Icons.perm_media_outlined, size: 17),
                  label: const Text('Device Folders'),
                ),
              ],
            ),
            if (isLoadingSource) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
    );
  }
}
