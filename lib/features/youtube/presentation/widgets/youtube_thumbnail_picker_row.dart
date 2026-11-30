import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';

/// Compact thumbnail preview and Auto Frame / Pick Image row inside item editor.
class YouTubeThumbnailPickerRow extends StatelessWidget {
  final String thumbPath;
  final bool isExtracting;
  final VoidCallback? onExtractAutoThumb;
  final VoidCallback onPickImage;
  final VoidCallback onClear;

  const YouTubeThumbnailPickerRow({
    super.key,
    required this.thumbPath,
    required this.isExtracting,
    required this.onExtractAutoThumb,
    required this.onPickImage,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final file = File(thumbPath);
    final hasFile = thumbPath.isNotEmpty && file.existsSync();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Custom Thumbnail',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        const SizedBox(height: AppTokens.spaceXs),
        Wrap(
          spacing: AppTokens.spaceXs,
          runSpacing: AppTokens.spaceXs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (hasFile)
              ClipRRect(
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                child: Image.file(
                  file,
                  width: 64,
                  height: 36,
                  fit: BoxFit.cover,
                ),
              ),
            if (onExtractAutoThumb != null)
              OutlinedButton.icon(
                onPressed: isExtracting ? null : onExtractAutoThumb,
                icon: const Icon(Icons.movie_filter_outlined, size: 16),
                label: Text(isExtracting ? 'Wait...' : 'Auto Frame'),
              ),
            OutlinedButton.icon(
              onPressed: onPickImage,
              icon: const Icon(Icons.image_outlined, size: 16),
              label: const Text('Pick Image'),
            ),
            if (thumbPath.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close, size: 18),
                tooltip: 'Clear thumbnail',
                onPressed: onClear,
              ),
          ],
        ),
      ],
    );
  }
}
