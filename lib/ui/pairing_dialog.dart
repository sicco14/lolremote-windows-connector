import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../bridge/phone_bridge.dart';
import '../relay/relay_client.dart';

/// Shows the 6-digit pairing code for the web app.
/// Closes itself once a phone paired or the code expired.
class PairingDialog extends StatefulWidget {
  final PhoneBridge bridge;

  const PairingDialog({super.key, required this.bridge});

  @override
  State<PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends State<PairingDialog> {
  late final Timer _ticker; // refreshes the countdown

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    widget.bridge.addListener(_onBridgeChanged);
  }

  @override
  void dispose() {
    _ticker.cancel();
    widget.bridge.removeListener(_onBridgeChanged);
    super.dispose();
  }

  // Pairing over = paired or expired: close (once; we may still get notified during the exit animation).
  void _onBridgeChanged() {
    if (!widget.bridge.pairing && mounted) _close();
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
    final left = widget.bridge.pairingExpires?.difference(DateTime.now()) ?? Duration.zero;
    final secs = left.inSeconds.clamp(0, 999);

    return AlertDialog(
      title: const Text('Pair phone'),
      // Scrolls if the window is still too small (e.g. maximized window un-maximized meanwhile).
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ..._code(theme, widget.bridge.relay),
          const SizedBox(height: 8),
          Text(
            'Expires in ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
      actions: [TextButton(onPressed: _close, child: const Text('Cancel'))],
    );
  }

  // QR code (opens the web app with the code) + the code to type in.
  List<Widget> _code(ThemeData theme, RelayClient relay) {
    final code = relay.pairCode;
    if (code == null) {
      final waiting = relay.status != RelayStatus.offline;
      return [
        Text(
          waiting ? 'Getting code …' : 'No connection to lolremote.com. Check your internet connection.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(color: waiting ? null : theme.colorScheme.error),
        ),
      ];
    }
    final appUrl = RelayClient.appUrl;
    return [
      const Text('Scan with your phone camera:', textAlign: TextAlign.center),
      const SizedBox(height: 12),
      // White quiet zone around the code, scanners need the contrast.
      Container(
        color: Colors.white,
        padding: const EdgeInsets.all(10),
        // Plain painter with a fixed size: QrImageView uses a LayoutBuilder, which breaks
        // inside AlertDialog (it measures its content's intrinsic size).
        child: CustomPaint(
          size: const Size.square(180),
          painter: QrPainter(data: '$appUrl/?pair=$code', version: QrVersions.auto),
        ),
      ),
      const SizedBox(height: 16),
      Text('or open ${Uri.parse(appUrl).host} and enter', textAlign: TextAlign.center),
      const SizedBox(height: 4),
      SelectableText(
        // "123 456" is easier to read off the screen
        '${code.substring(0, 3)} ${code.substring(3)}',
        style: theme.textTheme.displaySmall?.copyWith(
          letterSpacing: 6,
          fontWeight: FontWeight.bold,
          color: theme.colorScheme.primary,
        ),
      ),
    ];
  }
}
