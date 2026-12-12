import 'dart:async';

import 'package:flutter/material.dart';

import '../bridge/bridge_server.dart';
import '../relay/relay_client.dart';

/// Shows the pairing codes: 6 digits for the web app (internet relay) and
/// 4 digits for the Android app on the same Wi-Fi.
/// Closes itself once a phone paired or the codes expired.
class PairingDialog extends StatefulWidget {
  final BridgeServer bridge;

  const PairingDialog({super.key, required this.bridge});

  @override
  State<PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends State<PairingDialog> {
  late final Timer _ticker; // refreshes the countdown
  List<String> _addresses = [];

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    widget.bridge.addListener(_onBridgeChanged);
    widget.bridge.localAddresses().then((a) => mounted ? setState(() => _addresses = a) : null);
  }

  @override
  void dispose() {
    _ticker.cancel();
    widget.bridge.removeListener(_onBridgeChanged);
    super.dispose();
  }

  // Code gone = paired or expired: close (once; we may still get notified during the exit animation).
  void _onBridgeChanged() {
    if (widget.bridge.pairingCode == null && mounted) _close();
  }

  bool _closed = false;

  void _close() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final relay = widget.bridge.relay;
    final left = widget.bridge.pairingExpires?.difference(DateTime.now()) ?? Duration.zero;
    final secs = left.inSeconds.clamp(0, 999);
    final small = theme.textTheme.bodySmall;

    return AlertDialog(
      title: const Text('Pair phone'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Web app through the relay: works on any network.
          const Text('Open app.lolremote.com on your phone and enter:', textAlign: TextAlign.center),
          const SizedBox(height: 12),
          _relayCode(theme, relay),
          const SizedBox(height: 8),
          Text('Expires in ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}', style: small),
          const Divider(height: 32),
          // Android app on the same Wi-Fi (LAN).
          Text('Android app on the same Wi-Fi:', style: small),
          const SizedBox(height: 4),
          SelectableText(
            widget.bridge.pairingCode ?? '----',
            style: theme.textTheme.titleLarge?.copyWith(letterSpacing: 6, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          // Fallback if the phone doesn't find the PC automatically
          Text(
            'PC not found? Enter manually: '
            '${_addresses.isEmpty ? '…' : _addresses.join(', ')} · port ${BridgeServer.wsPort}',
            textAlign: TextAlign.center,
            style: small,
          ),
        ],
      ),
      actions: [TextButton(onPressed: _close, child: const Text('Cancel'))],
    );
  }

  Widget _relayCode(ThemeData theme, RelayClient? relay) {
    final code = relay?.pairCode;
    if (code != null) {
      return SelectableText(
        // "123 456" is easier to read off the screen
        '${code.substring(0, 3)} ${code.substring(3)}',
        style: theme.textTheme.displayMedium?.copyWith(
          letterSpacing: 6,
          fontWeight: FontWeight.bold,
          color: theme.colorScheme.primary,
        ),
      );
    }
    final waiting = relay != null && relay.status != RelayStatus.offline;
    return Text(
      waiting ? 'Getting code …' : 'Internet relay offline. Use the Wi-Fi code below.',
      textAlign: TextAlign.center,
      style: theme.textTheme.bodyMedium?.copyWith(color: waiting ? null : theme.colorScheme.error),
    );
  }
}
