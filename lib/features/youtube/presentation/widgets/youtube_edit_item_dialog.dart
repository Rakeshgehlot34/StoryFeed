import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_metadata_normalizer.dart';

/// Modal dialog allowing creators to review and fine-tune title, description, tags,
/// category, and UTC `publishAt` time for an individual clip before upload.
class YouTubeEditItemDialog extends StatefulWidget {
  final YouTubePublishItem item;
  final void Function({
    required String title,
    required String description,
    required List<String> tags,
    required String categoryId,
    String? publishAtUtc,
  }) onSave;

  const YouTubeEditItemDialog({
    super.key,
    required this.item,
    required this.onSave,
  });

  @override
  State<YouTubeEditItemDialog> createState() => _YouTubeEditItemDialogState();
}

class _YouTubeEditItemDialogState extends State<YouTubeEditItemDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _tagsCtrl;
  late final TextEditingController _publishAtCtrl;
  late String _categoryId;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.item.title);
    _descCtrl = TextEditingController(text: widget.item.description);
    _tagsCtrl = TextEditingController(text: widget.item.tags.join(', '));
    _publishAtCtrl =
        TextEditingController(text: widget.item.publishAtUtc ?? '');
    _categoryId = widget.item.categoryId;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _tagsCtrl.dispose();
    _publishAtCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Part ${widget.item.partIndex} Metadata'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _titleCtrl,
              maxLength: YouTubeMetadataNormalizer.maxTitleChars,
              decoration: const InputDecoration(
                labelText: 'Title (includes #Shorts)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _descCtrl,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Description',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _tagsCtrl,
              decoration: const InputDecoration(
                labelText: 'Tags (comma-separated, max 500 chars)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue:
                  YouTubeMetadataNormalizer.categories.containsKey(_categoryId)
                      ? _categoryId
                      : '24',
              decoration: const InputDecoration(
                labelText: 'Category',
                border: OutlineInputBorder(),
              ),
              items: YouTubeMetadataNormalizer.categories.entries
                  .map(
                    (e) => DropdownMenuItem(
                      value: e.key,
                      child: Text('${e.key} - ${e.value}'),
                    ),
                  )
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _categoryId = v);
              },
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _publishAtCtrl,
              decoration: const InputDecoration(
                labelText: 'PublishAt (UTC ISO-8601, blank = Draft)',
                hintText: '2026-12-01T14:00:00Z',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final parsedTags = _tagsCtrl.text
                .split(',')
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList();
            final pub = _publishAtCtrl.text.trim();
            widget.onSave(
              title: _titleCtrl.text.trim(),
              description: _descCtrl.text.trim(),
              tags: parsedTags,
              categoryId: _categoryId,
              publishAtUtc: pub.isEmpty ? null : pub,
            );
            Navigator.of(context).pop();
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
