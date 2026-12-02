import 'package:flutter/material.dart';

import '../../domain/models/overlay_spec.dart';

/// Sub-panel allowing users to toggle and customize section messages
/// for Parts 1..second-last ("To Be Continued...") and Final Part ("The End").
class SectionMessagesPanel extends StatelessWidget {
  final OverlaySpec overlaySpec;
  final ValueChanged<OverlaySpec> onOverlayChanged;

  const SectionMessagesPanel({
    super.key,
    required this.overlaySpec,
    required this.onOverlayChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final showCombine = overlaySpec.partLabelMode != PartLabelMode.never &&
        (overlaySpec.firstPartMessageEnabled ||
            overlaySpec.midPartsMessageEnabled ||
            overlaySpec.lastPartMessageEnabled);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionToggleBlock(
          title: 'Start / First Part Message (Part 1)',
          subtitle:
              'Turn ON to set a custom message for Part 1; turn OFF to use middle/auto label.',
          enabled: overlaySpec.firstPartMessageEnabled,
          value: overlaySpec.firstPartMessage,
          hintText: 'e.g. Watch Till The End!',
          quickPresets: const [
            'Watch Till The End!',
            'Part 1 \u2022 Story Begins',
            'Episode {n}/{total} \u2022 Must Watch',
          ],
          onToggle: (val) => onOverlayChanged(
            overlaySpec.copyWith(firstPartMessageEnabled: val),
          ),
          onTextChanged: (txt) => onOverlayChanged(
            overlaySpec.copyWith(firstPartMessage: txt),
          ),
        ),
        const SizedBox(height: 10),
        _SectionToggleBlock(
          title: overlaySpec.firstPartMessageEnabled
              ? 'Middle Parts (2 \u279C Second-Last) Message'
              : 'Parts 1 \u279C Second-Last Message',
          subtitle:
              'Turn ON to add e.g. "To Be Continued..."; turn OFF to skip.',
          enabled: overlaySpec.midPartsMessageEnabled,
          value: overlaySpec.midPartsMessage,
          hintText: 'e.g. To Be Continued...',
          quickPresets: const [
            'To Be Continued...',
            'Part {n}/{total} \u2022 To Be Continued...',
            'Wait for Next Part!',
          ],
          onToggle: (val) => onOverlayChanged(
            overlaySpec.copyWith(midPartsMessageEnabled: val),
          ),
          onTextChanged: (txt) => onOverlayChanged(
            overlaySpec.copyWith(midPartsMessage: txt),
          ),
        ),
        const SizedBox(height: 10),
        _SectionToggleBlock(
          title: 'Final / Last Part Message',
          subtitle:
              'Turn ON to add "The End" on final split; turn OFF to skip.',
          enabled: overlaySpec.lastPartMessageEnabled,
          value: overlaySpec.lastPartMessage,
          hintText: 'e.g. The End (shown on final clip)',
          quickPresets: const [
            'The End',
            'Part {n}/{total} \u2022 The End',
            'Thanks for Watching!',
          ],
          onToggle: (val) => onOverlayChanged(
            overlaySpec.copyWith(lastPartMessageEnabled: val),
          ),
          onTextChanged: (txt) => onOverlayChanged(
            overlaySpec.copyWith(lastPartMessage: txt),
          ),
        ),
        if (showCombine) ...[
          const SizedBox(height: 12),
          Text(
            'Custom Message Style',
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<OverlayCombineMode>(
              segments: const [
                ButtonSegment<OverlayCombineMode>(
                  value: OverlayCombineMode.together,
                  label: Text(
                    'Show Both (Top + Bottom)',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment<OverlayCombineMode>(
                  value: OverlayCombineMode.replace,
                  label: Text(
                    'Replace Part Label',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              selected: {overlaySpec.combineMode},
              onSelectionChanged: (sel) {
                if (sel.isNotEmpty) {
                  onOverlayChanged(
                    overlaySpec.copyWith(combineMode: sel.first),
                  );
                }
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _SectionToggleBlock extends StatefulWidget {
  final String title;
  final String subtitle;
  final bool enabled;
  final String value;
  final String hintText;
  final List<String> quickPresets;
  final ValueChanged<bool> onToggle;
  final ValueChanged<String> onTextChanged;

  const _SectionToggleBlock({
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.value,
    required this.hintText,
    required this.quickPresets,
    required this.onToggle,
    required this.onTextChanged,
  });

  @override
  State<_SectionToggleBlock> createState() => _SectionToggleBlockState();
}

class _SectionToggleBlockState extends State<_SectionToggleBlock> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
  }

  @override
  void didUpdateWidget(covariant _SectionToggleBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: colorScheme.surface.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                widget.title,
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                widget.subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
              value: widget.enabled,
              onChanged: widget.onToggle,
            ),
            if (widget.enabled) ...[
              const SizedBox(height: 6),
              TextField(
                controller: _controller,
                decoration: InputDecoration(
                  hintText: widget.hintText,
                  isDense: true,
                  border: const OutlineInputBorder(),
                  suffixIcon: widget.value.isNotEmpty
                      ? IconButton(
                          tooltip: 'Clear message',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _controller.clear();
                            widget.onTextChanged('');
                          },
                        )
                      : null,
                ),
                onChanged: widget.onTextChanged,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: widget.quickPresets.map((preset) {
                  return ChoiceChip(
                    label: Text(preset, style: const TextStyle(fontSize: 11)),
                    selected: widget.value.trim() == preset,
                    onSelected: (_) {
                      _controller.value = TextEditingValue(
                        text: preset,
                        selection:
                            TextSelection.collapsed(offset: preset.length),
                      );
                      widget.onTextChanged(preset);
                    },
                  );
                }).toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
