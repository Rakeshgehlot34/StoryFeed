import 'package:flutter/material.dart';

import '../../../../app/theme/app_tokens.dart';
import '../../domain/models/youtube_publish_models.dart';
import '../../domain/youtube_metadata_normalizer.dart';

/// Expandable YouTube Studio default compliance, category, language, license,
/// recording date, and subscriber-notification settings applied across queued parts.
class YouTubeStudioOptionsPanel extends StatelessWidget {
  final ScheduleCadenceConfig cadence;
  final ValueChanged<ScheduleCadenceConfig> onCadenceChanged;

  const YouTubeStudioOptionsPanel({
    super.key,
    required this.cadence,
    required this.onCadenceChanged,
  });

  Future<void> _pickRecordingDate(BuildContext context) async {
    final now = DateTime.now();
    final initial = DateTime.tryParse(cadence.recordingDate) ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2005),
      lastDate: DateTime(now.year + 2),
    );
    if (picked == null) return;
    final iso =
        '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    onCadenceChanged(cadence.copyWith(recordingDate: iso));
  }

  @override
  Widget build(BuildContext context) {
    final c = cadence;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: AppTokens.spaceXs),
      title: Text(
        'YouTube Studio Options (Category, AI, License)',
        style: Theme.of(context).textTheme.titleSmall,
      ),
      children: [
        LayoutBuilder(
          builder: (ctx, constraints) {
            final compact = constraints.maxWidth < 330;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildCategoryDropdown(c),
                const SizedBox(height: AppTokens.spaceSm),
                _buildLanguagesFields(c, compact),
                const SizedBox(height: AppTokens.spaceSm),
                _buildLicenseDropdown(c),
                const SizedBox(height: AppTokens.spaceSm),
                _buildRecordingDateRow(ctx, c),
                ..._buildComplianceSwitches(c),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildCategoryDropdown(ScheduleCadenceConfig c) {
    final safeCat =
        YouTubeMetadataNormalizer.categories.containsKey(c.defaultCategoryId)
            ? c.defaultCategoryId
            : '24';
    return DropdownButtonFormField<String>(
      initialValue: safeCat,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Default Category',
        isDense: true,
      ),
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
        if (v != null) onCadenceChanged(c.copyWith(defaultCategoryId: v));
      },
    );
  }

  Widget _buildLanguagesFields(ScheduleCadenceConfig c, bool compact) {
    final titleLang = _buildLangDropdown(
      'Title/Desc Lang',
      c.language,
      (v) => onCadenceChanged(c.copyWith(language: v)),
    );
    final audioLang = _buildLangDropdown(
      'Audio Language',
      c.defaultAudioLanguage,
      (v) => onCadenceChanged(c.copyWith(defaultAudioLanguage: v)),
    );
    if (compact) {
      return Column(
        children: [
          titleLang,
          const SizedBox(height: AppTokens.spaceSm),
          audioLang,
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: titleLang),
        const SizedBox(width: AppTokens.spaceSm),
        Expanded(child: audioLang),
      ],
    );
  }

  Widget _buildLicenseDropdown(ScheduleCadenceConfig c) {
    return DropdownButtonFormField<YouTubeLicenseType>(
      initialValue: c.licenseType,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'License', isDense: true),
      items: YouTubeLicenseType.values
          .map(
            (l) => DropdownMenuItem(
              value: l,
              child: Text(l.label, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: (v) {
        if (v != null) onCadenceChanged(c.copyWith(licenseType: v));
      },
    );
  }

  Widget _buildRecordingDateRow(
    BuildContext context,
    ScheduleCadenceConfig c,
  ) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppTokens.spaceSm,
      runSpacing: AppTokens.spaceXs,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Recording Date (Optional)',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            Text(
              c.recordingDate.isEmpty ? 'Not set' : c.recordingDate,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (c.recordingDate.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.clear, size: 18),
                tooltip: 'Clear recording date',
                onPressed: () =>
                    onCadenceChanged(c.copyWith(recordingDate: '')),
              ),
            OutlinedButton.icon(
              icon: const Icon(Icons.calendar_today_outlined, size: 16),
              label: const Text('Pick Date'),
              onPressed: () => _pickRecordingDate(context),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildComplianceSwitches(ScheduleCadenceConfig c) {
    return [
      _compactSwitch(
        'Made for Kids (COPPA)',
        c.madeForKids,
        (v) => onCadenceChanged(c.copyWith(madeForKids: v)),
      ),
      _compactSwitch(
        'Altered / Synthetic Content (AI Disclosure)',
        c.containsSyntheticMedia,
        (v) => onCadenceChanged(c.copyWith(containsSyntheticMedia: v)),
      ),
      _compactSwitch(
        'Paid Promotion / Sponsorship',
        c.hasPaidPromotion,
        (v) => onCadenceChanged(c.copyWith(hasPaidPromotion: v)),
      ),
      _compactSwitch(
        'Allow Video Embedding',
        c.embeddable,
        (v) => onCadenceChanged(c.copyWith(embeddable: v)),
      ),
      _compactSwitch(
        'Show Public Likes & Stats',
        c.publicStatsViewable,
        (v) => onCadenceChanged(c.copyWith(publicStatsViewable: v)),
      ),
      _compactSwitch(
        'Notify Subscribers on Publish',
        c.notifySubscribers,
        (v) => onCadenceChanged(c.copyWith(notifySubscribers: v)),
      ),
    ];
  }

  Widget _buildLangDropdown(
    String label,
    String currentVal,
    ValueChanged<String> onChanged,
  ) {
    final resolved = YouTubeMetadataNormalizer.languages.containsKey(currentVal)
        ? currentVal
        : 'en';
    return DropdownButtonFormField<String>(
      initialValue: resolved,
      isExpanded: true,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: YouTubeMetadataNormalizer.languages.entries
          .map(
            (e) => DropdownMenuItem(
              value: e.key,
              child: Text(e.value, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }

  Widget _compactSwitch(
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(label),
      value: value,
      onChanged: onChanged,
    );
  }
}
