import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';

/// Multi-key Gemini pool panel allowing users to add multiple API keys, view
/// live expiry/quota status per key, remove keys, or reset blocked key states.
class YouTubeMultiKeySection extends StatelessWidget {
  final TextEditingController keyInputCtrl;
  final List<String> keys;
  final Map<String, GeminiKeyState> keyStates;
  final VoidCallback onAddKeysFromInput;
  final ValueChanged<String> onRemoveKey;
  final VoidCallback onResetKeyStates;

  const YouTubeMultiKeySection({
    super.key,
    required this.keyInputCtrl,
    required this.keys,
    required this.keyStates,
    required this.onAddKeysFromInput,
    required this.onRemoveKey,
    required this.onResetKeyStates,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final blockedCount =
        keys.where((k) => keyStates[k]?.isBlocked == true).length;
    final allBlocked = keys.isNotEmpty && blockedCount == keys.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: keyInputCtrl,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Add Gemini API Key(s)',
                  hintText: 'Paste 1 key or multiple (comma / new line)',
                  helperText:
                      'Auto-switches if a key expires or hits quota; falls back to Offline SEO if all fail.',
                  helperMaxLines: 2,
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: FilledButton.tonalIcon(
                onPressed: onAddKeysFromInput,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add'),
              ),
            ),
          ],
        ),
        if (keys.isNotEmpty) ...[
          const SizedBox(height: 8),
          ...keys.asMap().entries.map(
                (entry) => _buildKeyTile(
                  context,
                  index: entry.key,
                  rawKey: entry.value,
                  keyState: keyStates[entry.value],
                  cs: cs,
                ),
              ),
        ],
        if (allBlocked) ...[
          const SizedBox(height: 6),
          Text(
            'All Gemini keys expired/exhausted — Offline SEO fallback active until reset.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        if (blockedCount > 0) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: onResetKeyStates,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text('Reset Key Status ($blockedCount)'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildKeyTile(
    BuildContext context, {
    required int index,
    required String rawKey,
    required GeminiKeyState? keyState,
    required ColorScheme cs,
  }) {
    final status = keyState?.status ?? GeminiKeyStatus.active;
    final statusColor = switch (status) {
      GeminiKeyStatus.active => Colors.green,
      GeminiKeyStatus.exhausted => Colors.orange,
      GeminiKeyStatus.expired => cs.error,
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surface.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: status == GeminiKeyStatus.active
              ? cs.outlineVariant.withValues(alpha: 0.5)
              : statusColor.withValues(alpha: 0.65),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Key ${index + 1} • ${GeminiKeyPoolHelper.maskKey(rawKey)}',
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              status.label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: statusColor,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Remove key',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 16),
            onPressed: () => onRemoveKey(rawKey),
          ),
        ],
      ),
    );
  }
}
