import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_metadata_normalizer.dart';

/// Expandable Studio overrides section inside [YouTubeEditItemDialog] covering
/// languages, visibility override, license, recording date, and compliance flags.
class YouTubeEditStudioSection extends StatelessWidget {
  final String defaultLanguage;
  final String defaultAudioLanguage;
  final YouTubePublishMode? publishModeOverride;
  final YouTubeLicenseType? licenseOverride;
  final String recordingDate;
  final bool madeForKids;
  final bool containsSyntheticMedia;
  final bool hasPaidPromotion;
  final bool embeddable;
  final bool publicStatsViewable;
  final bool notifySubscribers;
  final TextEditingController publishAtController;
  final ValueChanged<String> onDefaultLanguageChanged;
  final ValueChanged<String> onAudioLanguageChanged;
  final ValueChanged<YouTubePublishMode?> onPublishModeChanged;
  final ValueChanged<YouTubeLicenseType?> onLicenseChanged;
  final ValueChanged<String> onRecordingDateChanged;
  final ValueChanged<bool> onMadeForKidsChanged;
  final ValueChanged<bool> onSyntheticMediaChanged;
  final ValueChanged<bool> onPaidPromotionChanged;
  final ValueChanged<bool> onEmbeddableChanged;
  final ValueChanged<bool> onPublicStatsChanged;
  final ValueChanged<bool> onNotifySubsChanged;

  const YouTubeEditStudioSection({
    super.key,
    required this.defaultLanguage,
    required this.defaultAudioLanguage,
    required this.publishModeOverride,
    required this.licenseOverride,
    required this.recordingDate,
    required this.madeForKids,
    required this.containsSyntheticMedia,
    required this.hasPaidPromotion,
    required this.embeddable,
    required this.publicStatsViewable,
    required this.notifySubscribers,
    required this.publishAtController,
    required this.onDefaultLanguageChanged,
    required this.onAudioLanguageChanged,
    required this.onPublishModeChanged,
    required this.onLicenseChanged,
    required this.onRecordingDateChanged,
    required this.onMadeForKidsChanged,
    required this.onSyntheticMediaChanged,
    required this.onPaidPromotionChanged,
    required this.onEmbeddableChanged,
    required this.onPublicStatsChanged,
    required this.onNotifySubsChanged,
  });

  Future<void> _pickRecDate(BuildContext context) async {
    final now = DateTime.now();
    final init = DateTime.tryParse(recordingDate) ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: init,
      firstDate: DateTime(2005),
      lastDate: DateTime(now.year + 2),
    );
    if (picked == null) return;
    onRecordingDateChanged(
      '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}',
    );
  }

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(
        'Advanced Studio Options & Disclosures',
        style: Theme.of(context).textTheme.labelLarge,
      ),
      children: [
        _buildLangRow(),
        const SizedBox(height: AppTokens.spaceSm),
        _buildVisibilityAndPublishRow(),
        const SizedBox(height: AppTokens.spaceSm),
        _buildLicenseAndDateRow(context),
        _checkTile('Made for Kids (COPPA)', madeForKids, onMadeForKidsChanged),
        _checkTile(
          'Altered / Synthetic Content (AI)',
          containsSyntheticMedia,
          onSyntheticMediaChanged,
        ),
        _checkTile(
          'Paid Promotion / Sponsorship',
          hasPaidPromotion,
          onPaidPromotionChanged,
        ),
        _checkTile('Allow Embedding', embeddable, onEmbeddableChanged),
        _checkTile(
          'Show Public Stats / Likes',
          publicStatsViewable,
          onPublicStatsChanged,
        ),
        _checkTile(
          'Notify Subscribers',
          notifySubscribers,
          onNotifySubsChanged,
        ),
      ],
    );
  }

  Widget _buildLangRow() {
    return Row(
      children: [
        Expanded(
          child: _langDropdown(
            'Title Lang',
            defaultLanguage,
            onDefaultLanguageChanged,
          ),
        ),
        const SizedBox(width: AppTokens.spaceSm),
        Expanded(
          child: _langDropdown(
            'Audio Lang',
            defaultAudioLanguage,
            onAudioLanguageChanged,
          ),
        ),
      ],
    );
  }

  Widget _langDropdown(
    String label,
    String val,
    ValueChanged<String> onChanged,
  ) {
    final safeVal =
        YouTubeMetadataNormalizer.languages.containsKey(val) ? val : '';
    return DropdownButtonFormField<String>(
      initialValue: safeVal,
      isExpanded: true,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: YouTubeMetadataNormalizer.languages.entries
          .map(
            (e) => DropdownMenuItem(
              value: e.key,
              child: Text(
                e.key.isEmpty ? 'Use Default' : e.value,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
          .toList(),
      onChanged: (v) => onChanged(v ?? ''),
    );
  }

  Widget _buildVisibilityAndPublishRow() {
    return Row(
      children: [
        Expanded(
          child: DropdownButtonFormField<YouTubePublishMode?>(
            initialValue: publishModeOverride,
            isExpanded: true,
            decoration:
                const InputDecoration(labelText: 'Visibility', isDense: true),
            items: [
              const DropdownMenuItem<YouTubePublishMode?>(
                value: null,
                child: Text('Use Queue Default'),
              ),
              ...YouTubePublishMode.values.map(
                (m) => DropdownMenuItem<YouTubePublishMode?>(
                  value: m,
                  child: Text(m.label, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            onChanged: onPublishModeChanged,
          ),
        ),
        const SizedBox(width: AppTokens.spaceSm),
        Expanded(
          child: TextField(
            controller: publishAtController,
            decoration: const InputDecoration(
              labelText: 'Publish UTC ISO',
              hintText: '2026-12-01T14:00:00Z',
              isDense: true,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLicenseAndDateRow(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: DropdownButtonFormField<YouTubeLicenseType?>(
            initialValue: licenseOverride,
            isExpanded: true,
            decoration:
                const InputDecoration(labelText: 'License', isDense: true),
            items: [
              const DropdownMenuItem<YouTubeLicenseType?>(
                value: null,
                child: Text('Use Default'),
              ),
              ...YouTubeLicenseType.values.map(
                (l) => DropdownMenuItem<YouTubeLicenseType?>(
                  value: l,
                  child: Text(l.label, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            onChanged: onLicenseChanged,
          ),
        ),
        const SizedBox(width: AppTokens.spaceSm),
        OutlinedButton.icon(
          icon: const Icon(Icons.event_outlined, size: 16),
          label: Text(recordingDate.isEmpty ? 'Rec Date' : recordingDate),
          onPressed: () => _pickRecDate(context),
        ),
      ],
    );
  }

  Widget _checkTile(String title, bool value, ValueChanged<bool> onChanged) {
    return CheckboxListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: const TextStyle(fontSize: 13)),
      value: value,
      onChanged: (v) => onChanged(v ?? false),
    );
  }
}
