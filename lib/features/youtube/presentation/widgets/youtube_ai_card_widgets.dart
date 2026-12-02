import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';

/// Header row for [YouTubeAiConfigCard].
class YouTubeAiCardHeader extends StatelessWidget {
  final YouTubeAiProvider provider;

  const YouTubeAiCardHeader({super.key, required this.provider});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.smart_toy_outlined, color: cs.tertiary, size: 20),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'AI Metadata Engine',
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        Chip(
          visualDensity: VisualDensity.compact,
          label: Text(
            provider.shortLabel,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

/// Save + Test AI action buttons for [YouTubeAiConfigCard].
class YouTubeAiCardActions extends StatelessWidget {
  final bool isTestingAi;
  final VoidCallback onSave;
  final VoidCallback onTest;

  const YouTubeAiCardActions({
    super.key,
    required this.isTestingAi,
    required this.onSave,
    required this.onTest,
  });

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.save_outlined, size: 16),
            label: const Text('Save AI'),
            onPressed: onSave,
          ),
          FilledButton.tonalIcon(
            icon: isTestingAi
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.bolt_rounded, size: 16),
            label: Text(isTestingAi ? 'Testing...' : 'Test AI'),
            onPressed: isTestingAi ? null : onTest,
          ),
        ],
      );
}

/// Inline test result banner for [YouTubeAiConfigCard].
class YouTubeAiTestStatusBanner extends StatelessWidget {
  final ({bool ok, String message}) result;

  const YouTubeAiTestStatusBanner({super.key, required this.result});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          '${result.ok ? '✓' : '✕'} ${result.message}',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color:
                result.ok ? Colors.green : Theme.of(context).colorScheme.error,
          ),
        ),
      );
}
