import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';
import 'youtube_ai_card_widgets.dart';
import 'youtube_multi_key_section.dart';

/// Card for configuring a standalone AI metadata provider/account
/// (multiple Gemini keys with auto-failover, OpenAI, Groq, OpenRouter, Ollama, or Offline).
class YouTubeAiConfigCard extends StatefulWidget {
  final YouTubeAiSettings initialSettings;
  final bool isTestingAi;
  final ({bool ok, String message})? aiTestResult;
  final ValueChanged<YouTubeAiSettings> onSaveAi;
  final ValueChanged<YouTubeAiSettings> onTestAi;
  final VoidCallback? onResetKeyStates;

  const YouTubeAiConfigCard({
    super.key,
    required this.initialSettings,
    required this.isTestingAi,
    required this.aiTestResult,
    required this.onSaveAi,
    required this.onTestAi,
    this.onResetKeyStates,
  });

  @override
  State<YouTubeAiConfigCard> createState() => _YouTubeAiConfigCardState();
}

class _YouTubeAiConfigCardState extends State<YouTubeAiConfigCard> {
  late YouTubeAiProvider _provider;
  late final TextEditingController _accountCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _baseUrlCtrl;
  late List<String> _geminiKeys;

  @override
  void initState() {
    super.initState();
    final s = widget.initialSettings;
    _provider = s.provider;
    _geminiKeys = s.provider == YouTubeAiProvider.gemini
        ? s.configuredKeys
        : List<String>.from(s.apiKeys);
    _accountCtrl = TextEditingController(text: s.accountLabel);
    _apiKeyCtrl = TextEditingController(
      text: s.provider == YouTubeAiProvider.gemini ? '' : s.apiKey,
    );
    _modelCtrl = TextEditingController(text: s.effectiveModel);
    _baseUrlCtrl = TextEditingController(text: s.effectiveBaseUrl);
  }

  @override
  void didUpdateWidget(covariant YouTubeAiConfigCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldS = oldWidget.initialSettings;
    final newS = widget.initialSettings;
    if (oldS.provider != newS.provider ||
        oldS.apiKey != newS.apiKey ||
        oldS.apiKeys.length != newS.apiKeys.length ||
        oldS.accountLabel != newS.accountLabel) {
      _provider = newS.provider;
      if (newS.provider == YouTubeAiProvider.gemini) {
        _geminiKeys = newS.configuredKeys;
      }
      if (_accountCtrl.text.isEmpty && newS.accountLabel.isNotEmpty) {
        _accountCtrl.text = newS.accountLabel;
      }
      if (_provider != YouTubeAiProvider.gemini &&
          _apiKeyCtrl.text.isEmpty &&
          newS.apiKey.isNotEmpty) {
        _apiKeyCtrl.text = newS.apiKey;
      }
      if (_modelCtrl.text.isEmpty) _modelCtrl.text = newS.effectiveModel;
      if (_baseUrlCtrl.text.isEmpty) _baseUrlCtrl.text = newS.effectiveBaseUrl;
    }
  }

  @override
  void dispose() {
    _accountCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    _baseUrlCtrl.dispose();
    super.dispose();
  }

  void _addGeminiKeysFromInput() {
    final entered = GeminiKeyPoolHelper.parseKeys(_apiKeyCtrl.text);
    if (entered.isEmpty) return;
    setState(() {
      _geminiKeys =
          GeminiKeyPoolHelper.mergeKeys(_geminiKeys, _apiKeyCtrl.text);
      _apiKeyCtrl.clear();
    });
    widget.onSaveAi(_currentDraft());
  }

  void _removeGeminiKey(String rawKey) {
    setState(() {
      _geminiKeys = _geminiKeys.where((k) => k != rawKey).toList();
    });
    widget.onSaveAi(_currentDraft());
  }

  YouTubeAiSettings _currentDraft() {
    final isGemini = _provider == YouTubeAiProvider.gemini;
    final merged = isGemini
        ? GeminiKeyPoolHelper.mergeKeys(_geminiKeys, _apiKeyCtrl.text)
        : const <String>[];
    return YouTubeAiSettings(
      provider: _provider,
      apiKey: isGemini
          ? (merged.isNotEmpty ? merged.first : '')
          : _apiKeyCtrl.text.trim(),
      apiKeys: merged,
      geminiKeyStates: widget.initialSettings.geminiKeyStates,
      baseUrl: _baseUrlCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      accountLabel: _accountCtrl.text.trim(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isOffline = _provider == YouTubeAiProvider.offline;

    return Card(
      elevation: 0,
      color: cs.surfaceContainerHighest.withValues(alpha: 0.3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            YouTubeAiCardHeader(provider: _provider),
            const SizedBox(height: 6),
            Text(
              'Uses an independent AI key/account (separate from YouTube OAuth).',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<YouTubeAiProvider>(
              initialValue: _provider,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'AI Provider',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                for (final p in YouTubeAiProvider.values)
                  DropdownMenuItem(
                    value: p,
                    child: Text(p.label, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (next) {
                if (next == null) return;
                setState(() {
                  _provider = next;
                  _modelCtrl.text = next.defaultModel;
                  _baseUrlCtrl.text = next.defaultBaseUrl;
                });
              },
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _accountCtrl,
              decoration: const InputDecoration(
                labelText: 'AI Account Note (Optional)',
                hintText: 'e.g. work-ai@gmail.com',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            if (!isOffline) ..._buildCredentialFields(),
            const SizedBox(height: 10),
            YouTubeAiCardActions(
              isTestingAi: widget.isTestingAi,
              onSave: () => widget.onSaveAi(_currentDraft()),
              onTest: () => widget.onTestAi(_currentDraft()),
            ),
            if (widget.aiTestResult != null)
              YouTubeAiTestStatusBanner(result: widget.aiTestResult!),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildCredentialFields() {
    return [
      if (_provider == YouTubeAiProvider.gemini)
        YouTubeMultiKeySection(
          keyInputCtrl: _apiKeyCtrl,
          keys: _geminiKeys,
          keyStates: widget.initialSettings.geminiKeyStates,
          onAddKeysFromInput: _addGeminiKeysFromInput,
          onRemoveKey: _removeGeminiKey,
          onResetKeyStates: widget.onResetKeyStates ?? () {},
        )
      else ...[
        const SizedBox(height: 8),
        TextField(
          controller: _apiKeyCtrl,
          obscureText: true,
          decoration: InputDecoration(
            labelText: '${_provider.shortLabel} API Key',
            helperText: _provider.requiresKey
                ? 'Leave blank to use Offline SEO fallback'
                : 'Optional for local Ollama/custom endpoint',
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
      ],
      const SizedBox(height: 8),
      TextField(
        controller: _modelCtrl,
        decoration: const InputDecoration(
          labelText: 'AI Model',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      if (_provider.usesCustomEndpoint) ...[
        const SizedBox(height: 8),
        TextField(
          controller: _baseUrlCtrl,
          decoration: const InputDecoration(
            labelText: 'API Base URL',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
      ],
    ];
  }
}
