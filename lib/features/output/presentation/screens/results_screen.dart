import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../../../app/constants.dart';
import '../../../../app/constants/app_strings.dart';
import '../../../../app/theme/app_tokens.dart';
import '../../../../shared/services/app_messenger.dart';
import '../../../../shared/widgets/clip_tile.dart';
import '../../../../shared/widgets/confirm_dialog.dart';
import '../../../../shared/widgets/empty_state.dart';
import '../../../../shared/widgets/error_state.dart';
import '../../../../shared/widgets/loading_skeleton.dart';
import '../../../../shared/widgets/secondary_button.dart';
import '../../../plan_review/domain/models/clip_processing_state.dart';
import '../../../plan_review/presentation/controllers/part_items_controller.dart';
import '../../../plan_review/presentation/controllers/plan_controller.dart';
import '../../../split_config/presentation/controllers/split_config_controller.dart';
import '../../../video_picker/presentation/controllers/video_picker_controller.dart';
import '../../domain/folder_layout_resolver.dart';
import '../../domain/models/exported_clip.dart';
import '../controllers/output_controller.dart';

/// Screen presenting exported clips with sharing, full preview, storage actions,
/// and selective indicators for unprocessed clips in the plan.
class ResultsScreen extends ConsumerWidget {
  const ResultsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clipsAsync = ref.watch(exportedClipsProvider);
    final outputDirAsync = ref.watch(outputDirectoryProvider);
    final plan = ref.watch(planReviewControllerProvider);
    final partItems = ref.watch(partItemsControllerProvider);
    final notifier = ref.read(exportedClipsProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Exported Clips'),
        actions: [
          IconButton(
            icon: const Icon(Icons.rocket_launch_outlined),
            tooltip: 'AI Metadata & Schedule to YouTube',
            onPressed: () {
              final currentClips = _resolveEffectiveClips(
                clipsAsync.valueOrNull ?? const [],
                partItems,
                plan?.totalParts ??
                    (partItems.isNotEmpty ? partItems.length : 0),
              );
              if (currentClips.isEmpty) return;
              context.push(
                AppRoutes.youtubePublish,
                extra: <String, Object?>{
                  'clips': currentClips,
                  'baseName': plan?.baseName,
                },
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.share_outlined),
            tooltip: 'Share all clips',
            onPressed: () => _shareAll(
              _resolveEffectiveClips(
                clipsAsync.valueOrNull ?? const [],
                partItems,
                plan?.totalParts ??
                    (partItems.isNotEmpty ? partItems.length : 0),
              ),
            ),
          ),
        ],
      ),
      body: clipsAsync.when(
        loading: () => _buildLoading(),
        error: (err, _) => ErrorState(
          message: err.toString(),
          onRetry: () => ref.invalidate(exportedClipsProvider),
        ),
        data: (clips) {
          final totalPartsCount = plan?.totalParts ??
              (partItems.isNotEmpty ? partItems.length : clips.length);

          // Resolve effective clips cleanly across direct, SAF, or part-item states.
          final effectiveClips = _resolveEffectiveClips(
            clips,
            partItems,
            totalPartsCount,
          );

          if (effectiveClips.isEmpty && partItems.isEmpty) {
            return EmptyState(
              icon: Icons.video_library_outlined,
              title: 'No Exported Clips',
              message:
                  'Exported shorts will appear here once processing completes.',
              actionLabel: AppStrings.createShorts,
              onAction: () => _createAnother(context, ref),
            );
          }
          final rootDir = outputDirAsync.valueOrNull ?? '';
          final projectDir = ref.watch(projectOutputDirectoryProvider);
          final dirPath = _resolveEffectiveDirPath(
            projectDir: projectDir,
            rootDir: rootDir,
            clips: effectiveClips,
            planBaseName: plan?.baseName,
          );
          return _buildContent(
            context,
            ref,
            effectiveClips,
            dirPath,
            notifier,
            planParts: partItems,
            totalPlanParts: totalPartsCount,
          );
        },
      ),
    );
  }

  Widget _buildLoading() {
    return ListView(
      padding: const EdgeInsets.all(AppTokens.spaceLg),
      children: [
        LoadingSkeleton.card(height: 80),
        const SizedBox(height: AppTokens.spaceMd),
        LoadingSkeleton.tile(),
        const SizedBox(height: AppTokens.spaceSm),
        LoadingSkeleton.tile(),
        const SizedBox(height: AppTokens.spaceSm),
        LoadingSkeleton.tile(),
      ],
    );
  }

  Widget _buildContent(
    BuildContext context,
    WidgetRef ref,
    List<ExportedClip> clips,
    String dirPath,
    ExportedClipsNotifier notifier, {
    required List<PartItem> planParts,
    required int totalPlanParts,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isPartial = totalPlanParts > clips.length && clips.isNotEmpty;
    final remainingCount = totalPlanParts - clips.length;

    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceLg,
            vertical: AppTokens.spaceMd,
          ),
          color: isPartial
              ? colorScheme.secondaryContainer.withValues(alpha: 0.35)
              : colorScheme.primaryContainer.withValues(alpha: 0.35),
          child: Row(
            children: [
              Icon(
                isPartial
                    ? Icons.pie_chart_outline_rounded
                    : Icons.check_circle_rounded,
                color: isPartial ? colorScheme.secondary : colorScheme.primary,
                size: 28,
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isPartial
                          ? 'Created ${clips.length} of $totalPlanParts shorts ($remainingCount remaining)'
                          : 'Successfully created ${clips.length} ${clips.length == 1 ? 'clip' : 'clips'}!',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: isPartial
                            ? colorScheme.onSecondaryContainer
                            : colorScheme.onPrimaryContainer,
                      ),
                    ),
                    if (dirPath.isNotEmpty)
                      Text(
                        'Saved to: ${_formatDisplayDirectory(dirPath)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceLg,
            vertical: AppTokens.spaceSm,
          ),
          child: Row(
            children: [
              Expanded(
                child: SecondaryButton(
                  icon: Icons.folder_open_outlined,
                  label: 'Open Folder',
                  onPressed: dirPath.isNotEmpty
                      ? () => _openFolder(context, dirPath)
                      : null,
                ),
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: SecondaryButton(
                  icon: Icons.share_outlined,
                  label: 'Share All',
                  onPressed: () => _shareAll(clips),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _buildClipsList(
            context,
            ref,
            clips,
            planParts,
            totalPlanParts,
            notifier,
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.spaceLg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isPartial) ...[
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.playlist_play_rounded),
                      label: Text('Process Remaining ($remainingCount clips)'),
                      onPressed: () => context.push(AppRoutes.planReview),
                    ),
                  ),
                  const SizedBox(height: AppTokens.spaceSm),
                ],
                Row(
                  children: [
                    if (clips.isNotEmpty) ...[
                      Expanded(
                        child: SizedBox(
                          height: 48,
                          child: OutlinedButton.icon(
                            icon: const Icon(
                              Icons.rocket_launch_rounded,
                              size: 18,
                            ),
                            label: const FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text('YouTube & AI'),
                            ),
                            onPressed: () {
                              final plan =
                                  ref.read(planReviewControllerProvider);
                              context.push(
                                AppRoutes.youtubePublish,
                                extra: <String, Object?>{
                                  'clips': clips,
                                  'baseName': plan?.baseName,
                                },
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: AppTokens.spaceSm),
                    ],
                    Expanded(
                      child: SizedBox(
                        height: 48,
                        child: OutlinedButton.icon(
                          label: const FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('Done • Create Another'),
                          ),
                          icon: const Icon(
                            Icons.add_circle_outline_rounded,
                            size: 18,
                          ),
                          onPressed: () => _createAnother(context, ref),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildClipsList(
    BuildContext context,
    WidgetRef ref,
    List<ExportedClip> clips,
    List<PartItem> planParts,
    int totalPlanParts,
    ExportedClipsNotifier notifier,
  ) {
    // If no plan is cached, show exported clips directly
    if (planParts.isEmpty || totalPlanParts <= clips.length) {
      return ListView.separated(
        padding: const EdgeInsets.all(AppTokens.spaceLg),
        itemCount: clips.length,
        separatorBuilder: (_, __) => const SizedBox(height: AppTokens.spaceSm),
        itemBuilder: (context, index) {
          final clip = clips[index];
          return ClipTile(
            clip: clip,
            onPreview: () => context.push(
              AppRoutes.player,
              extra: {'clips': clips, 'initialIndex': index},
            ),
            onDelete: () => _confirmDelete(context, clip, notifier),
          );
        },
      );
    }

    // Map existing clips by partIndex
    final clipMap = {for (final c in clips) c.partIndex: c};

    return ListView.separated(
      padding: const EdgeInsets.all(AppTokens.spaceLg),
      itemCount: planParts.length,
      separatorBuilder: (_, __) => const SizedBox(height: AppTokens.spaceSm),
      itemBuilder: (context, index) {
        final partItem = planParts[index];
        final exportedClip = clipMap[partItem.index];

        if (exportedClip != null) {
          final clipIndex = clips.indexOf(exportedClip);
          return ClipTile(
            clip: exportedClip,
            onPreview: () => context.push(
              AppRoutes.player,
              extra: {
                'clips': clips,
                'initialIndex': clipIndex >= 0 ? clipIndex : 0,
              },
            ),
            onDelete: () => _confirmDelete(context, exportedClip, notifier),
          );
        }

        // Render dimmed unprocessed clip row with quick Process button
        return _buildUnprocessedPartCard(context, ref, partItem);
      },
    );
  }

  Widget _buildUnprocessedPartCard(
    BuildContext context,
    WidgetRef ref,
    PartItem part,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.3),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            CircleAvatar(
              radius: 14,
              backgroundColor: colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.6,
              ),
              child: Text(
                '${part.index}',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    part.formattedName,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    '${part.formattedTimeRange} • Not processed',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.outline,
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 16),
              label: const Text('Process'),
              onPressed: () {
                // Select only this part in controller and navigate to plan review
                ref
                    .read(partItemsControllerProvider.notifier)
                    .selectRange(part.index, part.index);
                context.push(AppRoutes.planReview);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openFolder(BuildContext context, String dirPath) async {
    if (dirPath.isEmpty) return;
    if (dirPath.startsWith('content://')) {
      final result = await OpenFilex.open(dirPath);
      if (result.type != ResultType.done && context.mounted) {
        AppMessenger.showInfo(
          context,
          'Saved to: ${_formatDisplayDirectory(dirPath)}',
        );
      }
      return;
    }

    var path = dirPath;
    if (path.startsWith('Movies/')) {
      path = '/storage/emulated/0/$path';
    }
    final dir = Directory(path);
    if (!await dir.exists()) {
      try {
        await dir.create(recursive: true);
      } catch (_) {}
    }
    final result = await OpenFilex.open(path);
    if (result.type != ResultType.done && context.mounted) {
      AppMessenger.showInfo(context, 'Folder: $path');
    }
  }

  String _resolveEffectiveDirPath({
    required String? projectDir,
    required String rootDir,
    required List<ExportedClip> clips,
    required String? planBaseName,
  }) {
    if (projectDir != null && projectDir.isNotEmpty) {
      return projectDir;
    }
    if (clips.isNotEmpty && !clips.first.path.startsWith('content://')) {
      return p.dirname(clips.first.path);
    }
    if (rootDir.isNotEmpty &&
        !rootDir.startsWith('content://') &&
        planBaseName != null &&
        planBaseName.trim().isNotEmpty) {
      return p.join(
        rootDir,
        FolderLayoutResolver.sanitizeFolderName(planBaseName),
      );
    }
    return rootDir;
  }

  String _formatDisplayDirectory(String rawDir) {
    if (!rawDir.startsWith('content://')) return rawDir;
    final parsed = Uri.tryParse(rawDir);
    if (parsed == null || parsed.pathSegments.isEmpty) return rawDir;
    final decodedLast = Uri.decodeComponent(parsed.pathSegments.last);
    return decodedLast.isNotEmpty ? decodedLast : rawDir;
  }

  void _shareAll(List<ExportedClip> clips) {
    if (clips.isEmpty) return;
    final files = clips.map((c) => XFile(c.path)).toList();
    Share.shareXFiles(
      files,
      text: 'YouTube Shorts clips generated with ShortsSplitter',
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    ExportedClip clip,
    ExportedClipsNotifier notifier,
  ) async {
    final confirmed = await ConfirmDialog.show(
      context: context,
      title: 'Delete Clip?',
      message:
          'Are you sure you want to delete "${clip.fileName}" from storage?',
      confirmLabel: 'Delete',
      isDestructive: true,
    );

    if (confirmed == true) {
      await notifier.deleteClip(clip);
    }
  }

  void _createAnother(BuildContext context, WidgetRef ref) {
    ref.read(projectOutputDirectoryProvider.notifier).setDirectory(null);
    ref.read(videoPickerControllerProvider.notifier).clear();
    ref.read(splitConfigControllerProvider.notifier).resetForNewVideo();
    context.go(AppRoutes.create);
  }

  List<ExportedClip> _resolveEffectiveClips(
    List<ExportedClip> clips,
    List<PartItem> partItems,
    int totalPartsCount,
  ) {
    if (clips.isNotEmpty) return clips;
    return [
      for (final p in partItems)
        if (p.isProcessed && p.outputPath != null)
          ExportedClip(
            path: p.outputPath ?? '',
            fileName: p.formattedName,
            partIndex: p.index,
            totalParts:
                totalPartsCount > 0 ? totalPartsCount : partItems.length,
            duration:
                Duration(milliseconds: (p.durationSeconds * 1000).round()),
            sizeInBytes: 0,
            createdAt: DateTime.now(),
          ),
    ];
  }
}
