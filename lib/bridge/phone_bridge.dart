import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../lcu/lcu_connection.dart';
import '../relay/relay_client.dart';
import 'auto_actions.dart';
import 'champ_select_view.dart';
import 'lcu_commands.dart';
import 'pairing_store.dart';

/// Connects the paired phone to the League Client. All traffic goes through
/// the internet relay ([RelayClient]); the relay only routes, the pairing
/// token is issued and checked here.
///
/// To the phone: {"type":"state",...} on every change, {"type":"result","id","ok","error"?,"data"?}.
/// From the phone: {"type":"cmd","id","action",...}.
class PhoneBridge extends ChangeNotifier {
  static const pairingLifetime = Duration(minutes: 2); // same as the relay's code lifetime

  final LcuConnection lcu;
  final PairingStore store;
  final RelayClient relay;

  PhoneBridge({required this.lcu, required this.store, required this.relay});

  bool _phoneConnected = false; // paired phone is online and its token checked
  bool get phoneConnected => _phoneConnected;

  /// Pairing dialog open: the relay code (relay.pairCode) may be redeemed.
  bool pairing = false;
  DateTime? pairingExpires;
  Timer? _pairingTimer;

  /// Auto accept / pre-hover / pre-ban, switched from the phone.
  late final automation = AutoActions(lcu);

  void start() {
    lcu.addListener(_pushState);
    lcu.addListener(automation.check);
    lcu.addListener(_checkMatchFound);
    relay.onPushResult = _onPushResult;
    relay.onPairRequest = (device) async {
      if (!pairing) return null; // only while the pairing dialog is open
      return (await _completePairing(device)).token;
    };
    relay.onPhoneHello = (token) => store.device != null && token == store.device!.token;
    relay.onPhoneAccepted = () {
      _phoneConnected = true;
      _lastSentState = null; // full state first
      lcu.addLog('Phone connected (${store.device?.name})');
      notifyListeners();
      _pushState();
    };
    relay.onFromPhone = (msg) {
      if (_phoneConnected && msg['type'] == 'cmd') _handleCommand(msg);
    };
    relay.onPhoneGone = () {
      if (!_phoneConnected) return;
      _phoneConnected = false;
      lcu.addLog('Phone disconnected');
      notifyListeners();
    };
    relay.addListener(notifyListeners); // relay status + code changes show in the UI
    relay.start();
  }

  // ---------- pairing ----------

  void startPairing() {
    pairing = true;
    pairingExpires = DateTime.now().add(pairingLifetime);
    _pairingTimer?.cancel();
    _pairingTimer = Timer(pairingLifetime, stopPairing);
    relay.requestPairCode();
    notifyListeners();
  }

  void stopPairing() {
    _pairingTimer?.cancel();
    pairing = false;
    pairingExpires = null;
    relay.cancelPairCode();
    notifyListeners();
  }

  /// New phone: new token, the previous phone is unpaired.
  Future<PairedDevice> _completePairing(String deviceName) async {
    final name = deviceName.trim().isEmpty ? 'Phone' : deviceName.trim();
    final device = await store.pair(name);
    stopPairing();
    _disconnectPhone();
    lcu.addLog('Paired with ${device.name}');
    return device;
  }

  void _disconnectPhone() {
    if (_phoneConnected) relay.kickPhone();
    _phoneConnected = false;
  }

  Future<void> unpair() async {
    await store.unpair();
    _phoneConnected = false;
    relay.kickPhone(); // also if the phone is offline right now: nothing to keep
    lcu.addLog('Phone unpaired');
    notifyListeners();
  }

  // ---------- push ----------

  bool _matchNotified = false; // one notification per ready check

  /// Ready check appeared: notify the phone (also when the web app is closed).
  void _checkMatchFound() {
    final ready = lcu.resources[LcuConnection.readyCheckUri] as Map?;
    if (ready?['state'] != 'InProgress') {
      _matchNotified = false;
      return;
    }
    final sub = store.device?.push;
    if (_matchNotified || sub == null) return;
    _matchNotified = true;
    relay.sendPush(
      sub,
      title: 'Match found!',
      body: automation.autoAccept ? 'Auto accepted. Champ select starts soon.' : 'Tap to open lolremote and accept.',
      tag: 'readyCheck', // replaces the notification of an earlier ready check
    );
  }

  void _onPushResult(String? endpoint, String result) {
    if (result == 'ok') return;
    lcu.addLog('Notification: $result'); // never the endpoint, it's the phone's address
    // Expired or uninstalled: forget it, the phone can subscribe again.
    if (result == 'gone' && endpoint != null && endpoint == store.device?.push?['endpoint']) {
      store.setPush(null).then((_) => _pushState());
    }
  }

  /// {"action":"pushSubscribe","subscription":{endpoint,keys}} / {"action":"pushUnsubscribe"}
  Future<bool> _setPush(Map<String, dynamic> msg) async {
    Map<String, dynamic>? sub;
    if (msg['action'] == 'pushSubscribe') {
      final s = msg['subscription'];
      // Rough check only, the relay checks the push service. Kept small: it's stored in pairing.json.
      if (s is! Map<String, dynamic> || s['endpoint'] is! String || s['keys'] is! Map || jsonEncode(s).length > 2000) {
        return false;
      }
      sub = {'endpoint': s['endpoint'], 'keys': s['keys']};
    }
    await store.setPush(sub);
    lcu.addLog(sub == null ? 'Notifications off' : 'Notifications on');
    return true;
  }

  // ---------- state ----------

  // LcuConnection also notifies for log lines; only send when the state actually changed.
  void _pushState() {
    if (!_phoneConnected) return;
    final state = _buildState();
    final json = jsonEncode(state);
    if (json == _lastSentState) return;
    _lastSentState = json;
    relay.sendToPhone(state);
  }

  String? _lastSentState;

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
      'automation': automation.toJson(),
      'pushEndpoint': store.device?.push?['endpoint'], // phone compares it with its own subscription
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
              'chatReady': lcu.chatReady,
              'chat': buildChatView(lcu.chatMessages, cs, lcu.chatMe),
            },
    };
  }

  // ---------- commands ----------

  late final _lcuCommands = LcuCommands(lcu);

  /// Runs a phone command and sends the result back.
  Future<void> _handleCommand(Map<String, dynamic> msg) async {
    final id = msg['id'];
    final action = msg['action'] as String? ?? '';
    void reply(bool ok, {String? error, Object? data}) =>
        relay.sendToPhone({'type': 'result', 'id': id, 'ok': ok, 'error': ?error, 'data': ?data});

    // Command + args go into the champ select recording (minus type/id).
    final args = Map.of(msg)
      ..remove('type')
      ..remove('id')
      ..remove('text') // chat messages never go into recordings
      ..remove('subscription'); // nor push addresses
    if (action == 'pushSubscribe' || action == 'pushUnsubscribe') {
      final ok = await _setPush(msg);
      reply(ok, error: ok ? null : 'Invalid subscription');
      _pushState();
      return;
    }
    if (action == 'setAutomation') {
      // Connector setting, works without the League Client too.
      automation.update(msg);
      reply(true);
      _pushState(); // phone sees the new settings
      return;
    }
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

  // Set in dispose(); relay callbacks may still fire afterwards.
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    lcu.removeListener(_pushState);
    lcu.removeListener(automation.check);
    lcu.removeListener(_checkMatchFound);
    relay.removeListener(notifyListeners);
    _pairingTimer?.cancel();
    super.dispose();
  }
}
