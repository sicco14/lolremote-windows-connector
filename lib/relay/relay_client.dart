import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../bridge/pairing_store.dart';

enum RelayStatus { offline, connecting, online }

/// Keeps the connector connected to the internet relay (relay.lolremote.com),
/// so the paired phone can reach this PC over mobile data / from the web app.
///
/// The relay only routes: it asks us to issue pairing tokens and to check them,
/// tokens stay in [PairingStore]. Protocol: see lolremote_api/README.md.
class RelayClient extends ChangeNotifier {
  /// Override with LOLREMOTE_RELAY_URL, e.g. ws://127.0.0.1:8080/connector for a local relay.
  static final defaultUrl = Platform.environment['LOLREMOTE_RELAY_URL'] ?? 'wss://relay.lolremote.com/connector';

  /// The web app (served by the relay), named in the pairing dialog.
  /// Override with LOLREMOTE_APP_URL, e.g. http://127.0.0.1:8080 for a local relay.
  static final appUrl = Platform.environment['LOLREMOTE_APP_URL'] ?? 'https://app.lolremote.com';

  final PairingStore store;
  final String url;
  final String pcName;
  final void Function(String line) log;

  RelayClient({required this.store, required this.pcName, required this.log, String? url})
    : url = url ?? defaultUrl;

  // Handlers, set by the bridge.
  /// A phone entered our relay code: return a new device token, or null to refuse.
  Future<String?> Function(String device)? onPairRequest;

  /// A phone connected through the relay: is its token ours?
  bool Function(String token)? onPhoneHello;
  void Function()? onPhoneAccepted;
  void Function(Map<String, dynamic> msg)? onFromPhone;
  void Function()? onPhoneGone;

  /// Answer to [sendPush]: ok, gone (subscription expired), failed, invalid, limited, disabled.
  void Function(String? endpoint, String result)? onPushResult;

  RelayStatus status = RelayStatus.offline;

  /// Active 6-digit relay pairing code, null when not pairing.
  String? pairCode;
  DateTime? pairCodeExpires;

  WebSocket? _ws;
  Timer? _retry;
  int _failures = 0; // for the reconnect backoff
  bool _stopped = false;
  bool _wantPairCode = false; // asked while offline: request once online

  bool get online => status == RelayStatus.online;

  void start() {
    _stopped = false;
    _connect();
  }

  Future<void> _connect() async {
    if (_stopped || status != RelayStatus.offline) return;
    _setStatus(RelayStatus.connecting);
    final WebSocket ws;
    try {
      ws = await WebSocket.connect(url).timeout(const Duration(seconds: 15));
    } catch (e) {
      _scheduleRetry('connect failed: $e');
      return;
    }
    if (_stopped) {
      await ws.close();
      return;
    }
    _ws = ws;
    ws.pingInterval = const Duration(seconds: 30); // keeps Cloudflare from closing idle sockets
    final id = store.relayId;
    final secret = store.relaySecret;
    _send(
      id != null && secret != null
          ? {'type': 'hello', 'connectorId': id, 'secret': secret, 'name': pcName}
          : {'type': 'register', 'name': pcName},
    );
    ws.listen(
      (raw) => _onMessage(raw),
      onDone: () => _onClosed(ws),
      cancelOnError: true,
    );
  }

  Future<void> _onMessage(Object? raw) async {
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    switch (msg['type']) {
      case 'registered': // first connect: keep our relay identity
        await store.setRelayCredentials(msg['connectorId'] as String?, msg['secret'] as String?);
      case 'welcome':
        _failures = 0;
        _setStatus(RelayStatus.online);
        log('Relay connected');
        if (_wantPairCode) requestPairCode();
      case 'pairCode':
        pairCode = msg['code'] as String?;
        final ms = msg['expiresInMs'] as int? ?? 120000;
        pairCodeExpires = DateTime.now().add(Duration(milliseconds: ms));
        notifyListeners();
      case 'pairRequest':
        final token = await onPairRequest?.call('${msg['device'] ?? 'Phone'}');
        _send({
          'type': 'pairResult',
          'requestId': msg['requestId'],
          'ok': token != null,
          'token': ?token,
          if (token == null) 'error': 'Pairing is not active on the PC',
        });
        if (token != null) _clearPairCode();
      case 'phoneHello':
        final token = msg['token'];
        final ok = token is String && (onPhoneHello?.call(token) ?? false);
        _send({'type': ok ? 'phoneAccepted' : 'phoneRejected', 'token': token});
        if (ok) onPhoneAccepted?.call();
      case 'fromPhone':
        final inner = msg['msg'];
        if (inner is Map<String, dynamic>) onFromPhone?.call(inner);
      case 'phoneGone':
        onPhoneGone?.call();
      case 'pushResult':
        onPushResult?.call(msg['endpoint'] as String?, '${msg['result']}');
    }
  }

  void _onClosed(WebSocket ws) {
    if (!identical(_ws, ws)) return;
    _ws = null;
    final wasOnline = online;
    if (pairCode != null) _wantPairCode = true; // the relay forgot it: get a new one once back
    _clearPairCode();
    onPhoneGone?.call();
    if (ws.closeCode == 4003) {
      // The relay doesn't know our identity anymore (e.g. new server secret): register again.
      // The paired phone then has to pair again, its cookie points at the old id.
      log('Relay refused our identity, registering again');
      store.setRelayCredentials(null, null);
    }
    _scheduleRetry(wasOnline ? 'Relay disconnected' : null);
  }

  // Backoff: 2 s, 4 s, 8 s ... capped at 60 s, with jitter so many PCs don't reconnect in lockstep.
  void _scheduleRetry(String? reason) {
    _setStatus(RelayStatus.offline);
    if (reason != null && _failures == 0) log(reason);
    if (_stopped) return;
    final base = min(60, 2 << min(_failures, 5));
    _failures++;
    _retry?.cancel();
    _retry = Timer(Duration(milliseconds: base * 1000 + Random().nextInt(1000)), _connect);
  }

  // ---------- commands for the bridge ----------

  /// Asks the relay for a pairing code (or as soon as we're online).
  /// Overridable in tests (as are the other commands below).
  void requestPairCode() {
    _wantPairCode = true;
    if (online) {
      _wantPairCode = false;
      _send({'type': 'pairCode'});
    }
  }

  void cancelPairCode() {
    _wantPairCode = false;
    if (pairCode != null) _send({'type': 'pairCancel'});
    _clearPairCode();
  }

  void sendToPhone(Map<String, dynamic> msg) => _send({'type': 'toPhone', 'msg': msg});

  /// Unpaired: the relay disconnects the phone (it then shows "not paired").
  void kickPhone() => _send({'type': 'kickPhone'});

  /// Web Push notification to the phone, also when the web app is closed.
  /// [tag]: a newer notification with the same tag replaces the older one.
  void sendPush(Map<String, dynamic> subscription, {required String title, required String body, required String tag}) =>
      _send({'type': 'push', 'subscription': subscription, 'title': title, 'body': body, 'tag': tag});

  void _clearPairCode() {
    if (pairCode == null && pairCodeExpires == null) return;
    pairCode = null;
    pairCodeExpires = null;
    notifyListeners();
  }

  void _send(Map<String, dynamic> msg) {
    final ws = _ws;
    if (ws == null || ws.closeCode != null) return;
    try {
      ws.add(jsonEncode(msg));
    } catch (_) {
      // closing
    }
  }

  void _setStatus(RelayStatus s) {
    if (status == s) return;
    status = s;
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopped = true;
    _retry?.cancel();
    _ws?.close();
    super.dispose();
  }
}
