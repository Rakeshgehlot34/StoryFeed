import 'package:flutter/material.dart';

/// Material 3 recovery dialog displayed when a multi-part export stops on an error,
/// allowing the user to retry from the failed part, skip it, or return to Plan Review.
class ExportRecoveryDialog extends StatelessWidget {
  final int? failedPartIndex;
  final int savedCount;
  final String errorMessage;
  final Future<void> Function()? onRetryFromPart;
  final Future<void> Function()? onSkipAndContinue;
  final VoidCallback onBackToPlanReview;

  const ExportRecoveryDialog({
    super.key,
    required this.failedPartIndex,
    required this.savedCount,
    required this.errorMessage,
    required this.onRetryFromPart,
    required this.onSkipAndContinue,
    required this.onBackToPlanReview,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasPart = failedPartIndex != null && failedPartIndex! > 0;

    return AlertDialog(
      scrollable: true,
      icon: Icon(
        Icons.error_outline_rounded,
        size: 40,
        color: colorScheme.error,
      ),
      title: Text(
        hasPart ? 'Issue at Part $failedPartIndex' : 'Export Error',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectionArea(
            child: Text(errorMessage, style: const TextStyle(fontSize: 13.5)),
          ),
          if (hasPart && savedCount > 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '$savedCount clip${savedCount == 1 ? '' : 's'} already saved safely. You will not lose earlier progress.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ],
      ),
      actionsAlignment: MainAxisAlignment.end,
      actions: [
        if (hasPart && onRetryFromPart != null)
          FilledButton.icon(
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text('Retry From Part $failedPartIndex'),
            onPressed: () {
              Navigator.of(context).pop();
              onRetryFromPart!();
            },
          ),
        if (hasPart && onSkipAndContinue != null)
          OutlinedButton.icon(
            icon: const Icon(Icons.skip_next_rounded, size: 18),
            label: Text('Skip Part $failedPartIndex & Continue'),
            onPressed: () {
              Navigator.of(context).pop();
              onSkipAndContinue!();
            },
          ),
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
            onBackToPlanReview();
          },
          child: Text(hasPart ? 'Back to Plan Review' : 'OK'),
        ),
      ],
    );
  }
}
