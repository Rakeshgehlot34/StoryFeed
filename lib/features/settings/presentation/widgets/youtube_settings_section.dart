import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../app/constants.dart';
import '../../../../shared/widgets/settings_tile.dart';
import '../../../youtube/domain/models/youtube_publish_models.dart';
import '../../../youtube/presentation/controllers/youtube_publish_controller.dart';

/// Prominent YouTube OAuth & Multi-Key Gemini AI settings summary section
/// surfaced directly in Settings (not hidden inside About).
class YouTubeSettingsSection extends ConsumerWidget {
  const YouTubeSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ytState = ref.watch(youtubePublishControllerProvider);
    final channel = ytState.channelInfo;
    final ai = ytState.aiSettings;
    final cs = Theme.of(context).colorScheme;

    final ytSubtitle = channel != null
        ? 'Connected: ${channel.channelTitle}'
        : (ytState.clientId.isNotEmpty
            ? 'Client ID saved • Tap Connect YouTube to sign in'
            : 'Not connected • Tap to set Google OAuth Client ID');

    final aiSubtitle = _buildAiSubtitle(ai);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(
            'YOUTUBE STUDIO & GEMINI AI',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.8,
              color: cs.primary,
            ),
          ),
        ),
        SettingsTile(
          icon: Icons.ondemand_video_rounded,
          title: 'YouTube Channel OAuth Account',
          subtitle: ytSubtitle,
          trailing: Icon(
            channel != null ? Icons.check_circle_rounded : Icons.tune_rounded,
            color: channel != null ? Colors.green : cs.primary,
          ),
          onTap: () => context.push(AppRoutes.youtubePublish),
        ),
        SettingsTile(
          icon: Icons.auto_awesome_outlined,
          title: 'Gemini API Keys & AI Engine',
          subtitle: aiSubtitle,
          trailing:
              Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
          onTap: () => context.push(AppRoutes.youtubePublish),
        ),
      ],
    );
  }

  String _buildAiSubtitle(YouTubeAiSettings ai) {
    if (ai.provider == YouTubeAiProvider.gemini) {
      final total = ai.configuredKeys.length;
      if (total == 0) {
        return 'Gemini AI • No key added (Offline SEO fallback active)';
      }
      final ready = ai.availableKeys.length;
      return 'Gemini • $ready/$total key(s) ready (auto-failover enabled)';
    }
    if (ai.provider == YouTubeAiProvider.offline) {
      return 'Offline Smart SEO • No API key needed';
    }
    return '${ai.provider.shortLabel} • ${ai.effectiveModel}';
  }
}
