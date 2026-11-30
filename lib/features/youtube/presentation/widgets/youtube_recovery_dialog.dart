import 'package:flutter/material.dart';

/// Fail-safe dialog allowing recovery from an exact failed YouTube upload clip
/// without re-uploading earlier already-scheduled parts.
class YouTubeRecoveryDialog extends StatelessWidget {
  final int failedPartIndex;
  final int publishedCount;
  final String errorMessage;
  final VoidCallback onRetryFromHere;
  final VoidCallback onSkipAndContinue;

  const YouTubeRecoveryDialog({
    super.key,
    required this.failedPartIndex,
    required this.publishedCount,
    required this.errorMessage,
    required this.onRetryFromHere,
    required this.onSkipAndContinue,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      scrollable: true,
      icon: Icon(Icons.cloud_off_rounded, size: 38, color: cs.error),
      title: Text('Upload Issue at Part $failedPartIndex'),
      content: Text(
        '$errorMessage\n\n$publishedCount clip${publishedCount == 1 ? '' : 's'} already scheduled safely.',
      ),
      actions: [
        FilledButton.icon(
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text('Retry From Part $failedPartIndex'),
          onPressed: () {
            Navigator.of(context).pop();
            onRetryFromHere();
          },
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.skip_next_rounded, size: 18),
          label: Text('Skip Part $failedPartIndex & Continue'),
          onPressed: () {
            Navigator.of(context).pop();
            onSkipAndContinue();
          },
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Pause & Review'),
        ),
      ],
    );
  }
}
