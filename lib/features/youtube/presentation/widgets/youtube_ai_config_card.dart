import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';

/// Card for configuring a standalone AI metadata provider/account
/// (different Gemini account, OpenAI, Groq, OpenRouter, Ollama, or Offline).
class YouTubeAiConfigCard extends StatefulWidget {
  final YouTubeAiSettings initialSettings;
  final bool isTestingAi;
  final ({bool ok, String message})? aiTestResult;
  final ValueChanged<YouTubeAiSettings> onSaveAi;
  final ValueChanged<YouTubeAiSettings> onTestAi;

  const YouTubeAiConfigCard({
    super.key,
    required this.initialSettings,
    required this.isTestingAi,
    required this.aiTestResult,
    required this.onSaveAi,
    required this.onTestAi,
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

  @override
  void initState() {
    super.initState();
    final s = widget.initialSettings;
    _provider = s.provider;
    _accountCtrl = TextEditingController(text: s.accountLabel);
    _apiKeyCtrl = TextEditingController(text: s.apiKey);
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
        oldS.accountLabel != newS.accountLabel) {
      _provider = newS.provider;
      if (_accountCtrl.text.isEmpty && newS.accountLabel.isNotEmpty) {
        _accountCtrl.text = newS.accountLabel;
      }
      if (_apiKeyCtrl.text.isEmpty && newS.apiKey.isNotEmpty) {
        _apiKeyCtrl.text = newS.apiKey;
      }
      if (_modelCtrl.text.isEmpty) {
        _modelCtrl.text = newS.effectiveModel;
      }
      if (_baseUrlCtrl.text.isEmpty) {
        _baseUrlCtrl.text = newS.effectiveBaseUrl;
      }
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

  YouTubeAiSettings _currentDraft() => YouTubeAiSettings(
        provider: _provider,
        apiKey: _apiKeyCtrl.text.trim(),
        baseUrl: _baseUrlCtrl.text.trim(),
        model: _modelCtrl.text.trim(),
        accountLabel: _accountCtrl.text.trim(),
      );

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
            _buildHeader(theme, cs),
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
              items: YouTubeAiProvider.values
                  .map(
                    (p) => DropdownMenuItem(
                      value: p,
                      child: Text(p.label, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(),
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
            _buildActions(),
            if (widget.aiTestResult != null)
              _buildTestStatus(context, widget.aiTestResult!),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildCredentialFields() {
    return [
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

  Widget _buildHeader(ThemeData theme, ColorScheme cs) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.smart_toy_outlined, color: cs.tertiary, size: 20),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'AI Metadata Engine',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        Chip(
          visualDensity: VisualDensity.compact,
          label: Text(
            _provider.shortLabel,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }

  Widget _buildActions() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          icon: const Icon(Icons.save_outlined, size: 16),
          label: const Text('Save AI'),
          onPressed: () => widget.onSaveAi(_currentDraft()),
        ),
        FilledButton.tonalIcon(
          icon: widget.isTestingAi
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.bolt_rounded, size: 16),
          label: Text(widget.isTestingAi ? 'Testing...' : 'Test AI'),
          onPressed: widget.isTestingAi
              ? null
              : () => widget.onTestAi(_currentDraft()),
        ),
      ],
    );
  }

  Widget _buildTestStatus(
    BuildContext context,
    ({bool ok, String message}) res,
  ) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        '${res.ok ? '✓' : '✕'} ${res.message}',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: res.ok ? Colors.green : cs.error,
        ),
      ),
    );
  }
}

