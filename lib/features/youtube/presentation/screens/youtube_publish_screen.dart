import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../../../shared/services/app_messenger.dart';
import '../../../../shared/widgets/info_banner.dart';
import '../../../output/domain/models/exported_clip.dart';
import '../../../output/presentation/controllers/output_controller.dart';
import '../../../plan_review/presentation/controllers/plan_controller.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../controllers/youtube_publish_controller.dart';
import '../controllers/youtube_publish_state.dart';
import '../widgets/youtube_ai_config_card.dart';
import '../widgets/youtube_edit_item_dialog.dart';
import '../widgets/youtube_queue_panel.dart';
import '../widgets/youtube_recovery_dialog.dart';
import '../widgets/youtube_schedule_card.dart';
import '../widgets/youtube_setup_card.dart';

/// Responsive screen for configuring YouTube OAuth + multi-key Gemini AI, picking
/// folders/videos, scheduling Shorts/videos, and streaming sequential uploads.
class YouTubePublishScreen extends ConsumerStatefulWidget {
  final List<ExportedClip> initialClips;
  final String? seriesBaseName;
  final bool directUpload;

  const YouTubePublishScreen({
    super.key,
    this.initialClips = const [],
    this.seriesBaseName,
    this.directUpload = false,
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
      if (widget.initialClips.isNotEmpty) {
        final plan = ref.read(planReviewControllerProvider);
        unawaited(
          ref.read(youtubePublishControllerProvider.notifier).loadClipsQueue(
                widget.initialClips,
                seriesBaseName: widget.seriesBaseName ?? plan?.baseName,
              ),
        );
      } else if (!widget.directUpload) {
        final existing =
            ref.read(exportedClipsProvider).valueOrNull ?? const [];
        final st = ref.read(youtubePublishControllerProvider);
        if (existing.isNotEmpty && st.items.isEmpty) {
          final plan = ref.read(planReviewControllerProvider);
          unawaited(
            ref.read(youtubePublishControllerProvider.notifier).loadClipsQueue(
                  existing,
                  seriesBaseName: plan?.baseName,
                ),
          );
        }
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
        child: LayoutBuilder(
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
    final queuePanel = YouTubeQueuePanel(
      st: st,
      ctrl: ctrl,
      onEditItem: (item) => _openEditDialog(context, item, st.cadence, ctrl),
    );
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
            Expanded(child: ListView(children: [queuePanel])),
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
        queuePanel,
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
        onResetKeyStates: ctrl.resetGeminiKeyStates,
      ),
      if (st.items.isNotEmpty) ...[
        const SizedBox(height: AppTokens.spaceSm),
        YouTubeScheduleCard(
          cadence: st.cadence,
          isGeneratingAi: st.isGeneratingAi,
          onCadenceChanged: ctrl.updateCadence,
          onGenerateAiAll: ctrl.generateAllAiMetadata,
          onApplySchedule: ctrl.recalculateSchedule,
        ),
      ],
      if (st.isUploading) ...[
        const SizedBox(height: AppTokens.spaceSm),
        _buildUploadProgressCard(context, st, ctrl),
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

  Widget _buildUploadProgressCard(
    BuildContext context,
    YouTubePublishState st,
    YouTubePublishController ctrl,
  ) {
    final pct = (st.activeUploadProgress * 100).round();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Uploading Part ${st.activeUploadPartIndex ?? ''} ($pct%)...',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                TextButton.icon(
                  onPressed: st.pauseRequested ? null : ctrl.pauseUploadQueue,
                  icon: const Icon(Icons.pause_rounded, size: 18),
                  label: Text(st.pauseRequested ? 'Pausing...' : 'Pause'),
                ),
              ],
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
