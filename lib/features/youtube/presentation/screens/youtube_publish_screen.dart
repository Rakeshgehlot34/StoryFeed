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
import '../widgets/youtube_edit_item_dialog.dart';
import '../widgets/youtube_queue_item_card.dart';
import '../widgets/youtube_recovery_dialog.dart';
import '../widgets/youtube_schedule_card.dart';
import '../widgets/youtube_setup_card.dart';

/// Screen for generating Gemini AI Shorts metadata and scheduling sequential
/// one-by-one uploads to YouTube Studio.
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
      final base = widget.seriesBaseName ??
          ref.read(planReviewControllerProvider)?.baseName ??
          (clips.isNotEmpty ? clips.first.fileName : 'ShortsSeries');
      if (clips.isNotEmpty) {
        ref
            .read(youtubePublishControllerProvider.notifier)
            .loadClipsQueue(clips, base);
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
      if (next.failedPartIndex != null &&
          prev?.failedPartIndex != next.failedPartIndex &&
          mounted) {
        final failedPart = next.failedPartIndex!;
        showDialog<void>(
          context: context,
          builder: (_) => YouTubeRecoveryDialog(
            failedPartIndex: failedPart,
            publishedCount: next.publishedCount,
            errorMessage: next.lastErrorMessage ?? 'Upload error',
            onRetryFromHere: () => ctrl.retryFailedPart(failedPart),
            onSkipAndContinue: () => ctrl.skipFailedPartAndContinue(failedPart),
          ),
        );
      }
    });

    return Scaffold(
      appBar: AppBar(title: const Text('YouTube & AI Publish')),
      body: st.items.isEmpty
          ? const EmptyState(
              icon: Icons.video_call_outlined,
              title: 'No Clips in Queue',
              message:
                  'Export Shorts clips first, then generate AI SEO titles and schedule them sequentially to YouTube Studio.',
            )
          : _buildContent(context, st, ctrl),
      bottomNavigationBar: st.items.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppTokens.spaceLg),
                child: PrimaryButton(
                  label: st.isUploading
                      ? 'Uploading Part ${st.activeUploadPartIndex ?? ''} (${(st.activeUploadProgress * 100).round()}%)...'
                      : 'Upload & Schedule Selected One-by-One',
                  icon: Icons.rocket_launch_rounded,
                  isLoading: st.isUploading,
                  onPressed:
                      st.isUploading ? null : () => ctrl.startUploadQueue(),
                ),
              ),
            ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    YouTubePublishState st,
    YouTubePublishController ctrl,
  ) {
    final cs = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(AppTokens.spaceMd),
      children: [
        if (st.statusBanner != null) ...[
          InfoBanner(message: st.statusBanner!, type: InfoBannerType.info),
          const SizedBox(height: AppTokens.spaceSm),
        ],
        if (st.lastErrorMessage != null) ...[
          InfoBanner(message: st.lastErrorMessage!, type: InfoBannerType.error),
          const SizedBox(height: AppTokens.spaceSm),
        ],
        YouTubeSetupCard(
          channelInfo: st.channelInfo,
          initialClientId: st.clientId,
          initialGeminiKey: st.geminiApiKey,
          isConnecting: st.isConnecting,
          onSaveKeys: (cid, gkey) async {
            await ctrl.saveCredentials(clientId: cid, geminiApiKey: gkey);
            if (context.mounted) {
              AppMessenger.showSuccess(context, 'Credentials saved cleanly.');
            }
          },
          onConnect: (cid) => ctrl.connectChannel(cid),
          onDisconnect: ctrl.disconnectChannel,
        ),
        const SizedBox(height: AppTokens.spaceMd),
        YouTubeScheduleCard(
          cadence: st.cadence,
          isGeneratingAi: st.isGeneratingAi,
          onCadenceChanged: ctrl.updateCadence,
          onGenerateAi: ctrl.generateAllAiMetadata,
          onApplySchedule: ctrl.recalculateSchedule,
        ),
        const SizedBox(height: AppTokens.spaceMd),
        if (st.isUploading) ...[
          LinearProgressIndicator(
            value: st.activeUploadProgress.clamp(0.0, 1.0),
          ),
          const SizedBox(height: AppTokens.spaceSm),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Publish Queue (${st.items.length} clips • ${st.publishedCount} scheduled)',
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            TextButton(
              onPressed: ctrl.selectPendingOnly,
              child: Text(
                'Select Remaining',
                style: TextStyle(color: cs.primary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ...st.items.map(
          (item) => YouTubeQueueItemCard(
            item: item,
            onToggle: (sel) => ctrl.toggleSelection(item.partIndex, sel),
            onEdit: () => _openEditDialog(context, item, ctrl),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  void _openEditDialog(
    BuildContext context,
    YouTubePublishItem item,
    YouTubePublishController ctrl,
  ) {
    showDialog<void>(
      context: context,
      builder: (_) => YouTubeEditItemDialog(
        item: item,
        onSave: ({
          required title,
          required description,
          required tags,
          required categoryId,
          publishAtUtc,
        }) {
          ctrl.updateItemMetadata(
            partIndex: item.partIndex,
            title: title,
            description: description,
            tags: tags,
            categoryId: categoryId,
            publishAtUtc: publishAtUtc,
          );
        },
      ),
    );
  }
}
