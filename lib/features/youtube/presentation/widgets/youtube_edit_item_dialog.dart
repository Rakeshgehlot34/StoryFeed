import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';
import 'youtube_edit_basic_section.dart';
import 'youtube_edit_studio_section.dart';
import 'youtube_thumbnail_picker_row.dart';

/// Complete YouTube Studio per-clip editor supporting live byte/char counters,
/// custom thumbnail picker + FFmpeg auto-frame extraction, and per-clip AI regen.
class YouTubeEditItemDialog extends StatefulWidget {
  final YouTubePublishItem item;
  final ScheduleCadenceConfig cadence;
  final Future<YouTubeMetadataResult?> Function(YouTubeVideoFormat? fmt)?
      onRegenerateAi;
  final Future<String?> Function()? onExtractAutoThumb;
  final ValueChanged<YouTubeItemPatch> onSave;

  const YouTubeEditItemDialog({
    super.key,
    required this.item,
    required this.cadence,
    required this.onSave,
    this.onRegenerateAi,
    this.onExtractAutoThumb,
  });

  @override
  State<YouTubeEditItemDialog> createState() => _YouTubeEditItemDialogState();
}

class _YouTubeEditItemDialogState extends State<YouTubeEditItemDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _tagsCtrl;
  late final TextEditingController _publishCtrl;
  late final TextEditingController _pinnedCtrl;
  late String _categoryId;
  YouTubeVideoFormat? _formatOverride;
  late String _defaultLanguage;
  late String _audioLanguage;
  YouTubePublishMode? _publishModeOverride;
  YouTubeLicenseType? _licenseOverride;
  late String _recordingDate;
  late bool _madeForKids;
  late bool _syntheticMedia;
  late bool _paidPromo;
  late bool _embeddable;
  late bool _publicStats;
  late bool _notifySubs;
  late String _thumbPath;
  bool _isRegenerating = false;
  bool _isExtractingThumb = false;

  @override
  void initState() {
    super.initState();
    final it = widget.item;
    final c = widget.cadence;
    _titleCtrl = TextEditingController(text: it.title);
    _descCtrl = TextEditingController(text: it.description);
    _tagsCtrl = TextEditingController(text: it.tags.join(', '));
    _publishCtrl = TextEditingController(text: it.publishAtUtc);
    _pinnedCtrl = TextEditingController(text: it.pinnedComment);
    _categoryId = it.categoryId;
    _formatOverride = it.videoFormatOverride;
    _defaultLanguage = it.defaultLanguage;
    _audioLanguage = it.defaultAudioLanguage;
    _publishModeOverride = it.publishModeOverride;
    _licenseOverride = it.licenseOverride;
    _recordingDate = it.recordingDate;
    _madeForKids = it.effectiveMadeForKids(c);
    _syntheticMedia = it.effectiveSyntheticMedia(c);
    _paidPromo = it.effectivePaidPromotion(c);
    _embeddable = it.effectiveEmbeddable(c);
    _publicStats = it.effectivePublicStats(c);
    _notifySubs = it.effectiveNotifySubs(c);
    _thumbPath = it.customThumbnailPath;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _tagsCtrl.dispose();
    _publishCtrl.dispose();
    _pinnedCtrl.dispose();
    super.dispose();
  }

  int _tagsCharBudget() {
    final parsed = _tagsCtrl.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parsed.isEmpty) return 0;
    return parsed.fold<int>(0, (sum, t) => sum + t.length + 1) - 1;
  }

  Future<void> _handleRegenerateAi() async {
    final regen = widget.onRegenerateAi;
    if (regen == null || _isRegenerating) return;
    setState(() => _isRegenerating = true);
    try {
      final res = await regen(_formatOverride);
      if (res != null && mounted) {
        setState(() {
          _titleCtrl.text = res.title;
          _descCtrl.text = res.description;
          _tagsCtrl.text = res.tags.join(', ');
          _categoryId = res.categoryId;
          if (res.defaultLanguage.isNotEmpty) {
            _defaultLanguage = res.defaultLanguage;
          }
          if (res.defaultAudioLanguage.isNotEmpty) {
            _audioLanguage = res.defaultAudioLanguage;
          }
          if (res.pinnedComment.isNotEmpty) {
            _pinnedCtrl.text = res.pinnedComment;
          }
          if (res.containsSyntheticMedia) _syntheticMedia = true;
        });
      }
    } finally {
      if (mounted) setState(() => _isRegenerating = false);
    }
  }

  Future<void> _handleExtractThumb() async {
    final fn = widget.onExtractAutoThumb;
    if (fn == null || _isExtractingThumb) return;
    setState(() => _isExtractingThumb = true);
    try {
      final path = await fn();
      if (path != null && path.isNotEmpty && mounted) {
        setState(() => _thumbPath = path);
      }
    } finally {
      if (mounted) setState(() => _isExtractingThumb = false);
    }
  }

  Future<void> _handlePickThumbImage() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = res?.files.single.path;
    if (path != null && path.isNotEmpty && mounted) {
      setState(() => _thumbPath = path);
    }
  }

  void _handleSave() {
    final tags = _tagsCtrl.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    widget.onSave(
      YouTubeItemPatch(
        title: _titleCtrl.text,
        description: _descCtrl.text,
        tags: tags,
        categoryId: _categoryId,
        publishAtUtc: _publishCtrl.text,
        videoFormatOverride: _formatOverride,
        defaultLanguage: _defaultLanguage,
        defaultAudioLanguage: _audioLanguage,
        publishModeOverride: _publishModeOverride,
        licenseOverride: _licenseOverride,
        recordingDate: _recordingDate,
        madeForKids: _madeForKids,
        containsSyntheticMedia: _syntheticMedia,
        hasPaidPromotion: _paidPromo,
        embeddable: _embeddable,
        publicStatsViewable: _publicStats,
        notifySubscribers: _notifySubs,
        customThumbnailPath: _thumbPath,
        pinnedComment: _pinnedCtrl.text.trim(),
      ),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Expanded(child: Text('Part ${widget.item.partIndex} Metadata')),
          if (widget.onRegenerateAi != null)
            TextButton.icon(
              onPressed: _isRegenerating ? null : _handleRegenerateAi,
              icon: const Icon(Icons.auto_awesome, size: 16),
              label: Text(_isRegenerating ? 'Wait...' : 'Regen AI'),
            ),
        ],
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              YouTubeEditBasicSection(
                titleCtrl: _titleCtrl,
                descCtrl: _descCtrl,
                tagsCtrl: _tagsCtrl,
                categoryId: _categoryId,
                formatOverride: _formatOverride,
                tagsCharBudget: _tagsCharBudget(),
                onFieldsChanged: () => setState(() {}),
                onCategoryChanged: (v) => setState(() => _categoryId = v),
                onFormatChanged: (v) => setState(() => _formatOverride = v),
              ),
              const SizedBox(height: AppTokens.spaceSm),
              YouTubeThumbnailPickerRow(
                thumbPath: _thumbPath,
                isExtracting: _isExtractingThumb,
                onExtractAutoThumb: widget.onExtractAutoThumb != null
                    ? _handleExtractThumb
                    : null,
                onPickImage: _handlePickThumbImage,
                onClear: () => setState(() => _thumbPath = ''),
              ),
              const SizedBox(height: AppTokens.spaceSm),
              TextField(
                controller: _pinnedCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'First / Pinned Comment Hook',
                  isDense: true,
                ),
              ),
              _buildAdvancedSection(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _handleSave, child: const Text('Save')),
      ],
    );
  }

  Widget _buildAdvancedSection() {
    return YouTubeEditStudioSection(
      defaultLanguage: _defaultLanguage,
      defaultAudioLanguage: _audioLanguage,
      publishModeOverride: _publishModeOverride,
      licenseOverride: _licenseOverride,
      recordingDate: _recordingDate,
      madeForKids: _madeForKids,
      containsSyntheticMedia: _syntheticMedia,
      hasPaidPromotion: _paidPromo,
      embeddable: _embeddable,
      publicStatsViewable: _publicStats,
      notifySubscribers: _notifySubs,
      publishAtController: _publishCtrl,
      onDefaultLanguageChanged: (v) => setState(() => _defaultLanguage = v),
      onAudioLanguageChanged: (v) => setState(() => _audioLanguage = v),
      onPublishModeChanged: (v) => setState(() => _publishModeOverride = v),
      onLicenseChanged: (v) => setState(() => _licenseOverride = v),
      onRecordingDateChanged: (v) => setState(() => _recordingDate = v),
      onMadeForKidsChanged: (v) => setState(() => _madeForKids = v),
      onSyntheticMediaChanged: (v) => setState(() => _syntheticMedia = v),
      onPaidPromotionChanged: (v) => setState(() => _paidPromo = v),
      onEmbeddableChanged: (v) => setState(() => _embeddable = v),
      onPublicStatsChanged: (v) => setState(() => _publicStats = v),
      onNotifySubsChanged: (v) => setState(() => _notifySubs = v),
    );
  }
}
