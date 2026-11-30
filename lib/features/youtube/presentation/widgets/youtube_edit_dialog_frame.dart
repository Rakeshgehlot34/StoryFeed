import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';

/// Responsive modal shell keeping header and Save/Cancel actions visible
/// across compact portrait phones, keyboards, and wide tablets.
class YouTubeEditDialogFrame extends StatelessWidget {
  final int partIndex;
  final bool canRegenerateAi;
  final bool isRegenerating;
  final VoidCallback? onRegenerateAi;
  final VoidCallback onCancel;
  final VoidCallback onSave;
  final Widget child;

  const YouTubeEditDialogFrame({
    super.key,
    required this.partIndex,
    required this.canRegenerateAi,
    required this.isRegenerating,
    required this.onRegenerateAi,
    required this.onCancel,
    required this.onSave,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.sizeOf(context);
    final maxH = (mq.height - MediaQuery.viewInsetsOf(context).bottom) * 0.85;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 480, maxHeight: maxH),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.spaceMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppTokens.spaceXs,
                children: [
                  Text(
                    'Part $partIndex Metadata',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (canRegenerateAi)
                    TextButton.icon(
                      onPressed: isRegenerating ? null : onRegenerateAi,
                      icon: const Icon(Icons.auto_awesome, size: 16),
                      label: Text(isRegenerating ? 'Wait...' : 'Regen AI'),
                    ),
                ],
              ),
              const SizedBox(height: AppTokens.spaceSm),
              Flexible(child: SingleChildScrollView(child: child)),
              const SizedBox(height: AppTokens.spaceSm),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: AppTokens.spaceSm,
                runSpacing: AppTokens.spaceXs,
                children: [
                  TextButton(onPressed: onCancel, child: const Text('Cancel')),
                  FilledButton(onPressed: onSave, child: const Text('Save')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

