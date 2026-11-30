import 'package:flutter/material.dart';

import '../../domain/models/youtube_publish_models.dart';

/// Card dedicated strictly to YouTube Channel Google OAuth connection
/// (independent of which AI provider/account is configured in the AI card).
class YouTubeSetupCard extends StatefulWidget {
  final YouTubeChannelInfo? channelInfo;
  final String initialClientId;
  final bool isConnecting;
  final ValueChanged<String> onSaveClientId;
  final ValueChanged<String> onConnect;
  final VoidCallback onDisconnect;

  const YouTubeSetupCard({
    super.key,
    required this.channelInfo,
    required this.initialClientId,
    required this.isConnecting,
    required this.onSaveClientId,
    required this.onConnect,
    required this.onDisconnect,
  });

  @override
  State<YouTubeSetupCard> createState() => _YouTubeSetupCardState();
}

class _YouTubeSetupCardState extends State<YouTubeSetupCard> {
  late final TextEditingController _clientIdCtrl;

  @override
  void initState() {
    super.initState();
    _clientIdCtrl = TextEditingController(text: widget.initialClientId);
  }

  @override
  void didUpdateWidget(covariant YouTubeSetupCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialClientId != widget.initialClientId &&
        _clientIdCtrl.text.isEmpty) {
      _clientIdCtrl.text = widget.initialClientId;
    }
  }

  @override
  void dispose() {
    _clientIdCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final channel = widget.channelInfo;
    final connected = channel != null;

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
            _buildHeader(theme, cs, connected),
            const SizedBox(height: 6),
            Text(
              connected
                  ? 'Channel: ${channel.channelTitle} (AI engine uses separate credentials below)'
                  : 'Connect your YouTube channel via Google OAuth. Your AI provider/account below can be completely different.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _clientIdCtrl,
              decoration: const InputDecoration(
                labelText: 'Google OAuth Client ID',
                helperText: 'Installed/Desktop Loopback Client ID',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            _buildActions(connected),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(ThemeData theme, ColorScheme cs, bool connected) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.video_settings_rounded, color: cs.primary, size: 20),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'YouTube Channel Account',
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
            connected ? 'Connected' : 'Not Connected',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: connected ? Colors.green : cs.error,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActions(bool connected) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.icon(
          icon: widget.isConnecting
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.link_rounded, size: 16),
          label: Text(connected ? 'Reconnect' : 'Connect YouTube'),
          onPressed: widget.isConnecting
              ? null
              : () => widget.onConnect(_clientIdCtrl.text.trim()),
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.save_outlined, size: 16),
          label: const Text('Save Client ID'),
          onPressed: () => widget.onSaveClientId(_clientIdCtrl.text.trim()),
        ),
        if (connected)
          TextButton(
            onPressed: widget.onDisconnect,
            child: const Text('Disconnect'),
          ),
      ],
    );
  }
}
