import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../../../shared/services/app_messenger.dart';
import '../../../../shared/widgets/empty_state.dart';
import '../../../../shared/widgets/info_banner.dart';
import '../../../../shared/widgets/primary_button.dart';
import '../../../output/domain/models/exported_clip.dart';
import '../../../output/presentation/controllers/output_controller.dart';
import '../../../plan_review/presentation/controllers/plan_controller.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../controllers/youtube_publish_controller.dart';
import '../controllers/youtube_publish_state.dart';
import '../widgets/youtube_edit_item_dialog.dart';
import '../widgets/youtube_queue_item_card.dart';
import '../widgets/youtube_recovery_dialog.dart';
import '../widgets/youtube_schedule_card.dart';
import '../widgets/youtube_setup_card.dart';

/// Screen for generating AI metadata (Shorts & Standard Videos), configuring full
/// YouTube Studio upload properties, and scheduling sequential YouTube uploads.
class YouTubePublishScreen extends ConsumerStatefulWidget {
  final List<ExportedClip> initialClips;
  final String? seriesBaseName;

  const YouTubePublishScreen({
    super.key,
    this.initialClips = const [],
    this.seriesBaseName,
  });

  @override
  ConsumerState<YouTubePublishScreen> createState() =>
      _YouTubePublishScreenState();
}

class _YouTubePublishScreenState extends ConsumerState<YouTubePublishScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final clips = widget.initialClips.isNotEmpty
          ? widget.initialClips
          : (ref.read(exportedClipsProvider).valueOrNull ?? const []);
      if (clips.isNotEmpty) {
        final plan = ref.read(planReviewControllerProvider);
        unawaited(
          ref.read(youtubePublishControllerProvider.notifier).loadClipsQueue(
                clips,
                seriesBaseName: widget.seriesBaseName ?? plan?.baseName,
              ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(youtubePublishControllerProvider);
    final ctrl = ref.read(youtubePublishControllerProvider.notifier);

    ref.listen<YouTubePublishState>(youtubePublishControllerProvider, (
      prev,
      next,
    ) {
      final banner = next.statusBanner;
      if (banner != null && banner != prev?.statusBanner) {
        AppMessenger.showInfo(context, banner);
      }
      final failedPart = next.failedPartIndex;
      if (failedPart != null && failedPart != prev?.failedPartIndex) {
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => YouTubeRecoveryDialog(
              failedPartIndex: failedPart,
              publishedCount: next.publishedCount,
              errorMessage: next.lastErrorMessage ?? 'Upload failed.',
              onRetryFromHere: () => ctrl.retryFailedPart(failedPart),
              onSkipAndContinue: () =>
                  ctrl.skipFailedPartAndContinue(failedPart),
            ),
          ),
        );
      }
    });

    return Scaffold(
      appBar: AppBar(title: const Text('YouTube & AI Publish')),
      body: st.items.isEmpty
          ? const EmptyState(
              icon: Icons.video_library_outlined,
              title: 'No Exported Clips Yet',
              message:
                  'Export or select clips first to generate AI metadata & publish to YouTube Studio.',
            )
          : _buildContent(context, st, ctrl),
    );
  }

  Widget _buildContent(
    BuildContext context,
    YouTubePublishState st,
    YouTubePublishController ctrl,
  ) {
    return ListView(
      padding: const EdgeInsets.all(AppTokens.spaceMd),
      children: [
        YouTubeSetupCard(
          channelInfo: st.channelInfo,
          initialClientId: st.clientId,
          initialGeminiKey: st.geminiApiKey,
          isConnecting: st.isConnecting,
          onSaveKeys: (cid, gkey) =>
              ctrl.saveCredentials(clientId: cid, geminiKey: gkey),
          onConnect: ctrl.connectChannel,
          onDisconnect: ctrl.disconnectChannel,
        ),
        const SizedBox(height: AppTokens.spaceSm),
        YouTubeScheduleCard(
          cadence: st.cadence,
          isGeneratingAi: st.isGeneratingAi,
          onCadenceChanged: ctrl.updateCadence,
          onGenerateAiAll: ctrl.generateAllAiMetadata,
          onApplySchedule: ctrl.recalculateSchedule,
        ),
        if (st.isUploading) ...[
          const SizedBox(height: AppTokens.spaceSm),
          _buildUploadProgressCard(context, st),
        ],
        if (st.playlistUrl.isNotEmpty) ...[
          const SizedBox(height: AppTokens.spaceSm),
          InfoBanner(
            message: 'Series Playlist Created: ${st.playlistUrl}',
            type: InfoBannerType.info,
          ),
        ],
        const SizedBox(height: AppTokens.spaceMd),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
            onEdit: () => _openEditDialog(context, item, st.cadence, ctrl),
          ),
        ),
        const SizedBox(height: AppTokens.spaceMd),
        PrimaryButton(
          label: 'Upload & Publish Selected One-by-One',
          icon: Icons.rocket_launch_outlined,
          isLoading: st.isUploading,
          onPressed: st.isUploading ? null : () => ctrl.startUploadQueue(),
        ),
        const SizedBox(height: AppTokens.spaceLg),
      ],
    );
  }

  Widget _buildUploadProgressCard(
    BuildContext context,
    YouTubePublishState st,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Uploading Part ${st.activeUploadPartIndex ?? ''}...',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: AppTokens.spaceXs),
            LinearProgressIndicator(value: st.activeUploadProgress),
          ],
        ),
      ),
    );
  }

  void _openEditDialog(
    BuildContext context,
    YouTubePublishItem item,
    ScheduleCadenceConfig cadence,
    YouTubePublishController ctrl,
  ) {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => YouTubeEditItemDialog(
          item: item,
          cadence: cadence,
          onRegenerateAi: (fmt) => ctrl.regenerateSingleItemAi(
            item.partIndex,
            overrideFormat: fmt,
          ),
          onExtractAutoThumb: () =>
              ctrl.extractAutoThumbnailForItem(item.partIndex),
          onSave: (patch) => ctrl.updateItemMetadata(item.partIndex, patch),
        ),
      ),
    );
  }
}
