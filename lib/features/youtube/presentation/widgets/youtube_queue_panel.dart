import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../../../shared/widgets/info_banner.dart';
import '../../../../shared/widgets/primary_button.dart';
import '../../data/youtube_clip_source_loader.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../controllers/youtube_publish_controller.dart';
import '../controllers/youtube_publish_state.dart';
import 'youtube_clip_source_card.dart';
import 'youtube_queue_item_card.dart';

/// Queue and clip-source panel for YouTubePublishScreen (keeps screen < 260 lines).
class YouTubeQueuePanel extends StatelessWidget {
  final YouTubePublishState st;
  final YouTubePublishController ctrl;
  final void Function(YouTubePublishItem item) onEditItem;

  const YouTubeQueuePanel({
    super.key,
    required this.st,
    required this.ctrl,
    required this.onEditItem,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        YouTubeClipSourceCard(
          loadedSourceTitle: st.loadedSourceTitle,
          loadedCount: st.items.length,
          isLoadingSource: st.isLoadingSource,
          onPickFolder: ctrl.pickFolderToPublish,
          onPickVideos: ctrl.pickMultipleVideosToPublish,
          onOpenDeviceFolders: () => _openDeviceFoldersPicker(context),
          onClearQueue: st.items.isNotEmpty ? ctrl.clearQueue : null,
        ),
        const SizedBox(height: AppTokens.spaceSm),
        if (st.items.isEmpty) ...[
          const InfoBanner(
            message:
                'Configure your YouTube OAuth & Gemini API key(s) above, then choose a split folder or videos to schedule uploads.',
            type: InfoBannerType.info,
          ),
          const SizedBox(height: AppTokens.spaceLg),
        ] else ...[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppTokens.spaceSm,
            runSpacing: AppTokens.spaceXs,
            children: [
              Text(
                'Publish Queue (${st.items.length} clips • ${st.publishedCount} scheduled)',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              TextButton(
                onPressed: ctrl.selectPendingOnly,
                child: const Text('Select Remaining'),
              ),
            ],
          ),
          ...st.items.map(
            (item) => YouTubeQueueItemCard(
              item: item,
              cadence: st.cadence,
              onToggle: (sel) => ctrl.toggleSelection(item.partIndex, sel),
              onEdit: () => onEditItem(item),
            ),
          ),
          const SizedBox(height: AppTokens.spaceMd),
          if (st.isPaused) ...[
            InfoBanner(
              message:
                  'Upload queue paused. Saved progress (${st.publishedCount}/${st.items.length} scheduled) is preserved — resume anytime.',
              type: InfoBannerType.warning,
            ),
            const SizedBox(height: AppTokens.spaceSm),
            PrimaryButton(
              label: 'Resume Upload Queue',
              icon: Icons.play_arrow_rounded,
              onPressed: ctrl.resumeUploadQueue,
            ),
          ] else if (st.isUploading) ...[
            Row(
              children: [
                const Expanded(
                  child: PrimaryButton(
                    label: 'Uploading Queue...',
                    icon: Icons.rocket_launch_outlined,
                    isLoading: true,
                    onPressed: null,
                  ),
                ),
                const SizedBox(width: AppTokens.spaceSm),
                OutlinedButton.icon(
                  onPressed: st.pauseRequested ? null : ctrl.pauseUploadQueue,
                  icon: const Icon(Icons.pause_rounded),
                  label: Text(st.pauseRequested ? 'Pausing...' : 'Pause'),
                ),
              ],
            ),
          ] else
            PrimaryButton(
              label: 'Upload & Publish Selected One-by-One',
              icon: Icons.rocket_launch_outlined,
              onPressed: () => ctrl.startUploadQueue(),
            ),
          const SizedBox(height: AppTokens.spaceLg),
        ],
      ],
    );
  }

  Future<void> _openDeviceFoldersPicker(BuildContext context) async {
    final List<DeviceVideoFolderSummary> folders =
        await ctrl.listDeviceFolders();
    if (!context.mounted) return;
    await YouTubeClipSourceCard.showDeviceFoldersSheet(
      context,
      folders: folders,
      onSelected: (f) => unawaited(ctrl.loadDeviceFolderToPublish(f)),
    );
  }
}
