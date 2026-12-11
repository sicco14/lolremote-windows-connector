import 'dart:async';

import 'package:flutter/material.dart';

import '../bridge/bridge_server.dart';

/// Shows the 6-digit code to type into the phone app.
/// Closes itself once the phone paired or the code expired.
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
    final code = widget.bridge.pairingCode ?? '------';
    final left = widget.bridge.pairingExpires?.difference(DateTime.now()) ?? Duration.zero;
    final secs = left.inSeconds.clamp(0, 999);
    return AlertDialog(
      title: const Text('Pair phone'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Open lolremote on your phone (same Wi-Fi) and enter this code:'),
          const SizedBox(height: 16),
          // "123 456" grouping is easier to read
          SelectableText(
            '${code.substring(0, 3)} ${code.substring(3)}',
            style: theme.textTheme.displaySmall?.copyWith(
              letterSpacing: 4,
              fontWeight: FontWeight.bold,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 8),
          Text('Expires in ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}',
              style: theme.textTheme.bodySmall),
          const SizedBox(height: 16),
          // Fallback if the phone doesn't find the PC automatically
          Text(
            'PC not found? Enter manually:\n'
            '${_addresses.isEmpty ? '…' : _addresses.join(', ')}  ·  port ${BridgeServer.wsPort}',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: _close, child: const Text('Cancel')),
      ],
    );
  }
}
