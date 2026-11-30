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
import '../widgets/youtube_ai_config_card.dart';
import '../widgets/youtube_edit_item_dialog.dart';
import '../widgets/youtube_queue_item_card.dart';
import '../widgets/youtube_recovery_dialog.dart';
import '../widgets/youtube_schedule_card.dart';
import '../widgets/youtube_setup_card.dart';

/// Responsive screen for generating AI metadata, configuring YouTube Studio
/// options, and publishing/scheduling clips sequentially across phones & tablets.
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
      body: SafeArea(
        child: st.items.isEmpty
            ? const EmptyState(
                icon: Icons.video_library_outlined,
                title: 'No Exported Clips Yet',
                message:
                    'Export or select clips first to generate AI metadata & publish to YouTube Studio.',
              )
            : LayoutBuilder(
                builder: (ctx, constraints) =>
                    _buildResponsiveBody(ctx, constraints.maxWidth, st, ctrl),
              ),
      ),
    );
  }

  Widget _buildResponsiveBody(
    BuildContext context,
    double width,
    YouTubePublishState st,
    YouTubePublishController ctrl,
  ) {
    if (width >= 840) {
      return Padding(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 390,
              child: ListView(children: _buildConfigCards(context, st, ctrl)),
            ),
            const SizedBox(width: AppTokens.spaceMd),
            Expanded(
              child: ListView(children: _buildQueueSection(context, st, ctrl)),
            ),
          ],
        ),
      );
    }

    final pad = width < 360 ? AppTokens.spaceSm : AppTokens.spaceMd;
    final list = ListView(
      padding: EdgeInsets.all(pad),
      children: [
        ..._buildConfigCards(context, st, ctrl),
        const SizedBox(height: AppTokens.spaceMd),
        ..._buildQueueSection(context, st, ctrl),
      ],
    );
    if (width >= 600) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: list,
        ),
      );
    }
    return list;
  }

  List<Widget> _buildConfigCards(
    BuildContext context,
    YouTubePublishState st,
    YouTubePublishController ctrl,
  ) {
    return [
      YouTubeSetupCard(
        channelInfo: st.channelInfo,
        initialClientId: st.clientId,
        isConnecting: st.isConnecting,
        onSaveClientId: ctrl.saveOAuthClientId,
        onConnect: ctrl.connectChannel,
        onDisconnect: ctrl.disconnectChannel,
      ),
      const SizedBox(height: AppTokens.spaceSm),
      YouTubeAiConfigCard(
        initialSettings: st.aiSettings,
        isTestingAi: st.isTestingAi,
        aiTestResult: st.aiTestResult,
        onSaveAi: ctrl.saveAiSettings,
        onTestAi: ctrl.testAiConnection,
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
    ];
  }

  List<Widget> _buildQueueSection(
    BuildContext context,
    YouTubePublishState st,
    YouTubePublishController ctrl,
  ) {
    return [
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
    ];
  }

  Widget _buildUploadProgressCard(
    BuildContext context,
    YouTubePublishState st,
  ) {
    final pct = (st.activeUploadProgress * 100).round();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Uploading Part ${st.activeUploadPartIndex ?? ''} ($pct%)...',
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
