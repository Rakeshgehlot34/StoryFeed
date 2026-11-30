import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_metadata_normalizer.dart';

/// Core SEO inputs (title, description, live tag budget counter, category, format).
class YouTubeEditBasicSection extends StatelessWidget {
  final TextEditingController titleCtrl;
  final TextEditingController descCtrl;
  final TextEditingController tagsCtrl;
  final String categoryId;
  final YouTubeVideoFormat? formatOverride;
  final int tagsCharBudget;
  final VoidCallback onFieldsChanged;
  final ValueChanged<String> onCategoryChanged;
  final ValueChanged<YouTubeVideoFormat?> onFormatChanged;

  const YouTubeEditBasicSection({
    super.key,
    required this.titleCtrl,
    required this.descCtrl,
    required this.tagsCtrl,
    required this.categoryId,
    required this.formatOverride,
    required this.tagsCharBudget,
    required this.onFieldsChanged,
    required this.onCategoryChanged,
    required this.onFormatChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: titleCtrl,
          maxLength: YouTubeMetadataNormalizer.maxTitleChars,
          onChanged: (_) => onFieldsChanged(),
          decoration: const InputDecoration(labelText: 'Title', isDense: true),
        ),
        const SizedBox(height: AppTokens.spaceXs),
        TextField(
          controller: descCtrl,
          maxLines: 4,
          maxLength: YouTubeMetadataNormalizer.maxDescriptionChars,
          decoration: const InputDecoration(
            labelText: 'Description',
            isDense: true,
          ),
        ),
        const SizedBox(height: AppTokens.spaceXs),
        TextField(
          controller: tagsCtrl,
          onChanged: (_) => onFieldsChanged(),
          decoration: InputDecoration(
            labelText: 'Tags ($tagsCharBudget/500 chars)',
            isDense: true,
          ),
        ),
        const SizedBox(height: AppTokens.spaceSm),
        LayoutBuilder(
          builder: (_, constraints) {
            final narrow = constraints.maxWidth < 300;
            final catField = _buildCategoryDropdown();
            final fmtField = _buildFormatDropdown();
            if (narrow) {
              return Column(
                children: [
                  catField,
                  const SizedBox(height: AppTokens.spaceSm),
                  fmtField,
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: catField),
                const SizedBox(width: AppTokens.spaceSm),
                Expanded(child: fmtField),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildCategoryDropdown() {
    final safeCat = YouTubeMetadataNormalizer.categories.containsKey(categoryId)
        ? categoryId
        : '24';
    return DropdownButtonFormField<String>(
      initialValue: safeCat,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Category', isDense: true),
      items: YouTubeMetadataNormalizer.categories.entries
          .map(
            (e) => DropdownMenuItem(
              value: e.key,
              child: Text(
                '${e.key} - ${e.value}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
          .toList(),
      onChanged: (v) {
        if (v != null) onCategoryChanged(v);
      },
    );
  }

  Widget _buildFormatDropdown() {
    return DropdownButtonFormField<YouTubeVideoFormat?>(
      initialValue: formatOverride,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Format', isDense: true),
      items: [
        const DropdownMenuItem<YouTubeVideoFormat?>(
          value: null,
          child: Text('Use Queue Default', overflow: TextOverflow.ellipsis),
        ),
        ...YouTubeVideoFormat.values.map(
          (f) => DropdownMenuItem<YouTubeVideoFormat?>(
            value: f,
            child: Text(f.label, overflow: TextOverflow.ellipsis),
          ),
        ),
      ],
      onChanged: onFormatChanged,
    );
  }
}
