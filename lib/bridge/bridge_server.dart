import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../lcu/lcu_connection.dart';
import '../relay/relay_client.dart';
import 'champ_select_view.dart';
import 'lcu_commands.dart';
import 'pairing_store.dart';

/// Connects the paired phone to the League Client, two ways:
/// - LAN (Android app on the same Wi-Fi), described below;
/// - internet relay via [RelayClient] (web app, mobile data). Same state and
///   commands, wrapped by the relay; the token check stays here.
///
/// LAN:
/// - UDP discovery: phone broadcasts "lolremote-discover" to [discoveryPort],
///   we answer with name/id/port.
/// - WebSocket on `ws://PC-IP:47123/ws`. First message must be
///   {"type":"pair","code","device"} or {"type":"hello","token"}.
///   After that we push {"type":"state",...} on every change and accept
///   {"type":"cmd","id","action",...} -> {"type":"result","id","ok","error"?}.
class BridgeServer extends ChangeNotifier {
  static const wsPort = 47123;
  static const discoveryPort = 47124;
  static const protocolVersion = 1;
  static const _discoverMessage = 'lolremote-discover';
  static const _authTimeout = Duration(seconds: 10); // unauthenticated sockets get dropped
  static const pairingCodeLifetime = Duration(minutes: 2);
  static const maxPairAttempts = 5; // wrong codes before the current code is cancelled

  final LcuConnection lcu;
  final PairingStore store;
  final RelayClient? relay; // null in tests without relay

  /// Ports are overridable so tests don't clash with a running connector.
  final int port;
  final int udpPort;

  BridgeServer({
    required this.lcu,
    required this.store,
    this.relay,
    this.port = wsPort,
    this.udpPort = discoveryPort,
  });

  HttpServer? _http;
  RawDatagramSocket? _udp;
  WebSocket? _phone; // the authenticated phone on the LAN
  bool _relayPhone = false; // the paired phone is connected through the relay
  String? startError; // e.g. port already in use

  /// Active pairing code (shown in the connector), null when not pairing.
  String? pairingCode;
  DateTime? pairingExpires;
  Timer? _pairingTimer;
  int _failedPairAttempts = 0;

  bool get phoneConnected => _phone != null || _relayPhone;

  /// How the phone is connected, for the UI.
  String? get phoneVia => _phone != null ? 'Wi-Fi' : (_relayPhone ? 'internet' : null);
  String get pcName => Platform.localHostname;

  Future<void> start() async {
    lcu.addListener(_pushState); // before the LAN ports: the relay works without them
    _startRelay();
    try {
      _http = await HttpServer.bind(InternetAddress.anyIPv4, port);
      _http!.listen(_onHttpRequest);
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      _udp!.listen(_onUdp);
    } catch (e) {
      startError = 'Could not open port $port/$udpPort: $e';
      lcu.addLog(startError!);
      notifyListeners();
      return;
    }
    lcu.addLog('Bridge listening on port $port');
  }

  // ---------- relay ----------

  /// Hooks the relay up; runs even if the LAN ports failed (the relay needs none).
  void _startRelay() {
    final r = relay;
    if (r == null) return;
    r.onPairRequest = (device) async {
      if (pairingCode == null) return null; // only while the pairing dialog is open
      final paired = await _completePairing(device);
      return paired.token;
    };
    r.onPhoneHello = (token) => store.device != null && token == store.device!.token;
    r.onPhoneAccepted = () {
      _relayPhone = true;
      _lastSentRelayState = null; // full state first
      lcu.addLog('Phone connected via internet (${store.device?.name})');
      notifyListeners();
      _pushState();
    };
    r.onFromPhone = (msg) {
      if (_relayPhone && msg['type'] == 'cmd') _handleCommand(r.sendToPhone, msg);
    };
    r.onPhoneGone = () {
      if (!_relayPhone) return;
      _relayPhone = false;
      lcu.addLog('Phone disconnected (internet)');
      notifyListeners();
    };
    r.addListener(notifyListeners); // relay status + code changes show in the UI
    r.start();
  }

  // ---------- discovery ----------

  void _onUdp(RawSocketEvent ev) {
    if (ev != RawSocketEvent.read) return;
    final dg = _udp?.receive();
    if (dg == null || utf8.decode(dg.data, allowMalformed: true) != _discoverMessage) return;
    final reply = jsonEncode({
      'service': 'lolremote',
      'version': protocolVersion,
      'id': store.connectorId,
      'name': pcName,
      'port': port,
    });
    _udp?.send(utf8.encode(reply), dg.address, dg.port);
  }

  // ---------- pairing ----------

  void startPairing() {
    pairingCode = (Random.secure().nextInt(9000) + 1000).toString(); // 4 digits, no leading zero
    pairingExpires = DateTime.now().add(pairingCodeLifetime);
    _failedPairAttempts = 0;
    _pairingTimer?.cancel();
    _pairingTimer = Timer(pairingCodeLifetime, stopPairing);
    relay?.requestPairCode(); // 6-digit code for the web app
    notifyListeners();
  }

  void stopPairing() {
    _pairingTimer?.cancel();
    pairingCode = null;
    pairingExpires = null;
    relay?.cancelPairCode();
    notifyListeners();
  }

  /// New phone (LAN or relay): new token, and whatever was connected before is unpaired.
  Future<PairedDevice> _completePairing(String deviceName) async {
    final name = deviceName.trim().isEmpty ? 'Phone' : deviceName.trim();
    final device = await store.pair(name);
    stopPairing();
    _disconnectPhones();
    lcu.addLog('Paired with ${device.name}');
    return device;
  }

  void _disconnectPhones() {
    _phone?.close(4001, 'unpaired');
    _phone = null;
    if (_relayPhone) relay?.kickPhone();
    _relayPhone = false;
  }

  Future<void> unpair() async {
    await store.unpair();
    _disconnectPhones();
    relay?.kickPhone(); // also if the phone is offline right now: nothing to keep
    lcu.addLog('Phone unpaired');
    notifyListeners();
  }

  /// Local IPv4 addresses, for manual entry on the phone.
  Future<List<String>> localAddresses() async {
    final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return [
      for (final i in ifaces)
        for (final a in i.addresses)
          if (!a.isLoopback && !a.isLinkLocal) a.address,
    ];
  }

  // ---------- websocket ----------

  Future<void> _onHttpRequest(HttpRequest req) async {
    if (req.uri.path != '/ws' || !WebSocketTransformer.isUpgradeRequest(req)) {
      req.response
        ..statusCode = HttpStatus.notFound
        ..close();
      return;
    }
    final ws = await WebSocketTransformer.upgrade(req);
    final authTimer = Timer(_authTimeout, () => ws.close(4000, 'auth timeout'));
    var authed = false;

    ws.listen(
      (raw) async {
        final Map<String, dynamic> msg;
        try {
          msg = jsonDecode(raw as String) as Map<String, dynamic>;
        } catch (_) {
          return;
        }
        if (!authed) {
          authed = await _authenticate(ws, msg);
          if (authed) {
            authTimer.cancel();
            _setPhone(ws);
          } else {
            await ws.close(4003, 'unauthorized');
          }
          return;
        }
        if (msg['type'] == 'cmd') _handleCommand((m) => ws.add(jsonEncode(m)), msg);
      },
      onDone: () {
        authTimer.cancel();
        if (identical(_phone, ws)) {
          _phone = null;
          lcu.addLog('Phone disconnected');
          notifyListeners();
        }
      },
      cancelOnError: true,
    );
  }

  Future<bool> _authenticate(WebSocket ws, Map<String, dynamic> msg) async {
    switch (msg['type']) {
      case 'pair':
        final code = msg['code']?.toString();
        final valid = pairingCode != null &&
            code == pairingCode &&
            DateTime.now().isBefore(pairingExpires!);
        if (!valid) {
          // Only 10,000 codes: kill the code after a few misses so it can't be brute-forced.
          if (pairingCode != null && ++_failedPairAttempts >= maxPairAttempts) {
            lcu.addLog('Too many wrong pairing codes, code cancelled');
            stopPairing();
          }
          ws.add(jsonEncode({'type': 'error', 'message': 'Invalid or expired pairing code'}));
          return false;
        }
        final device = await _completePairing(msg['device']?.toString() ?? 'Phone');
        ws.add(jsonEncode({
          'type': 'paired',
          'token': device.token,
          'id': store.connectorId,
          'name': pcName,
        }));
        return true;
      case 'hello':
        final token = store.device?.token;
        if (token == null || msg['token'] != token) {
          ws.add(jsonEncode({'type': 'error', 'message': 'Not paired with this PC'}));
          return false;
        }
        ws.add(jsonEncode({'type': 'welcome', 'id': store.connectorId, 'name': pcName}));
        return true;
      default:
        return false;
    }
  }

  // New phone connection replaces an old one (e.g. after a Wi-Fi reconnect).
  void _setPhone(WebSocket ws) {
    final old = _phone;
    _phone = ws;
    if (old != null) old.close(4002, 'replaced');
    _lastSentState = null; // new socket always gets the full state first
    lcu.addLog('Phone connected (${store.device?.name})');
    notifyListeners();
    _pushState();
  }

  // LcuConnection also notifies for log lines; only send when the state actually changed.
  void _pushState() {
    final ws = _phone;
    if (ws == null && !_relayPhone) return;
    final state = _buildState();
    final json = jsonEncode(state);
    if (ws != null && json != _lastSentState) {
      _lastSentState = json;
      ws.add(json);
    }
    if (_relayPhone && json != _lastSentRelayState) {
      _lastSentRelayState = json;
      relay?.sendToPhone(state);
    }
  }

  String? _lastSentState;
  String? _lastSentRelayState;

  /// Everything the phone needs, stripped of secrets (chat JWTs etc.).
  Map<String, dynamic> _buildState() {
    final r = lcu.resources;
    final s = lcu.summoner;
    final lobby = r[LcuConnection.lobbyUri] as Map?;
    final search = r[LcuConnection.searchUri] as Map?;
    final ready = r[LcuConnection.readyCheckUri] as Map?;
    final cs = r[LcuConnection.champSelectUri] as Map?;
    return {
      'type': 'state',
      'clientConnected': lcu.status == LcuStatus.connected,
      'phase': lcu.gameflowPhase,
      'summoner': s == null
          ? null
          : {
              'riotId': s.riotId,
              'level': s.level,
              'region': s.region,
              'rank': s.soloRank,
              'profileIconId': s.profileIconId,
            },
      'lobby': lobby == null
          ? null
          : {
              'queueId': lobby['gameConfig']?['queueId'],
              'canStart': lobby['canStartActivity'],
              'isLeader': lobby['localMember']?['isLeader'],
              'members': (lobby['members'] as List?)?.length ?? 1,
            },
      'search': search == null
          ? null
          : {
              'state': search['searchState'],
              'timeInQueue': search['timeInQueue'],
              'estimatedQueueTime': search['estimatedQueueTime'],
            },
      'readyCheck': ready == null
          ? null
          : {
              'state': ready['state'],
              'playerResponse': ready['playerResponse'],
              'timer': ready['timer'],
            },
      'champSelect': cs == null
          ? null
          : {
              ...buildChampSelectView(
                cs,
                ageMs: DateTime.now().difference(lcu.receivedAt[LcuConnection.champSelectUri] ?? DateTime.now()).inMilliseconds,
              ),
              'pickable': lcu.pickableIds ?? const [],
              // The client returned a 1-entry bannable list in ranked; an empty list makes
              // the phone offer every champion (the client still rejects invalid bans).
              'bannable': (lcu.bannableIds?.length ?? 0) >= 10 ? lcu.bannableIds : const [],
              'favorites': lcu.favorites,
              'runes': buildRunesView(
                r[LcuConnection.runePagesUri] as List?,
                r[LcuConnection.currentRunePageUri] as Map?,
              ),
            },
    };
  }

  // ---------- commands ----------

  late final _lcuCommands = LcuCommands(lcu);

  /// Runs a phone command; [send] delivers the result over the link it came from.
  Future<void> _handleCommand(void Function(Map<String, dynamic>) send, Map<String, dynamic> msg) async {
    final id = msg['id'];
    final action = msg['action'] as String? ?? '';
    void reply(bool ok, {String? error, Object? data}) =>
        send({'type': 'result', 'id': id, 'ok': ok, 'error': ?error, 'data': ?data});

    // Command + args go into the champ select recording (minus type/id).
    final args = Map.of(msg)..remove('type')..remove('id');
    try {
      final data = await _lcuCommands.run(action, msg);
      lcu.addLog('Phone: $action');
      lcu.recorder.note('command', {'args': args, 'ok': true});
      reply(true, data: action == 'recommendedRunes' ? data : null); // other results aren't needed
    } catch (e) {
      lcu.addLog('Phone: $action failed: $e');
      lcu.recorder.note('command', {'args': args, 'ok': false, 'error': e.toString()});
      reply(false, error: _friendlyError(e));
    }
  }

  // LCU errors are JSON with a "message"; pass that on, otherwise the raw text.
  String _friendlyError(Object e) {
    final text = e.toString();
    final match = RegExp(r'"message"\s*:\s*"([^"]+)"').firstMatch(text);
    return match?.group(1) ?? text;
  }

  // Set in dispose(); socket callbacks may still fire afterwards.
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    lcu.removeListener(_pushState);
    relay?.removeListener(notifyListeners);
    _pairingTimer?.cancel();
    _phone?.close();
    _http?.close(force: true);
    _udp?.close();
    super.dispose();
  }
}
