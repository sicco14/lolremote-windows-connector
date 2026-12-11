import 'dart:async';

import 'package:flutter/foundation.dart';

import 'lcu_client.dart';
import 'lcu_credentials.dart';

enum LcuStatus { searching, connected }

/// Keeps a connection to the League Client alive: polls until the client
/// is running, connects, and starts searching again when it closes.
class LcuConnection extends ChangeNotifier {
  static const _retryInterval = Duration(seconds: 3); // how often we look for the client
  static const _maxLogLines = 200; // keep the UI log bounded

  LcuStatus status = LcuStatus.searching;
  String gameflowPhase = '-';
  LcuClient? client;
  final List<String> log = [];

  Timer? _retryTimer;
  bool _connecting = false;

  void start() {
    _tryConnect();
    _retryTimer = Timer.periodic(_retryInterval, (_) => _tryConnect());
  }

  Future<void> _tryConnect() async {
    if (status == LcuStatus.connected || _connecting) return;
    _connecting = true;
    try {
      final creds = await LcuCredentials.find();
      if (creds == null) return;
      final c = LcuClient(creds);
      try {
        await c.connect(onDone: _onDisconnected);
      } catch (_) {
        await c.close();
        rethrow;
      }
      client = c;
      c.events.listen(_onEvent);
      status = LcuStatus.connected;
      _addLog('Connected to League Client (port ${creds.port})');
      notifyListeners();
      // Initial phase, since events only fire on changes.
      gameflowPhase = (await c.request('GET', '/lol-gameflow/v1/gameflow-phase')).toString();
      notifyListeners();
    } catch (_) {
      // Client still starting up or not running: try again next tick.
    } finally {
      _connecting = false;
    }
  }

  void _onDisconnected() {
    if (status != LcuStatus.connected) return;
    status = LcuStatus.searching;
    gameflowPhase = '-';
    client = null;
    _addLog('League Client disconnected');
    notifyListeners();
  }

  void _onEvent(LcuEvent e) {
    if (e.uri == '/lol-gameflow/v1/gameflow-phase') {
      gameflowPhase = e.data?.toString() ?? '-';
    }
    _addLog('${e.eventType} ${e.uri}${_summary(e)}');
    notifyListeners();
  }

  // Short human-readable hint per event, so the log stays readable.
  String _summary(LcuEvent e) {
    final d = e.data;
    if (d is String) return ' -> $d';
    if (e.uri == '/lol-champ-select/v1/session' && d is Map) {
      final timer = d['timer'] as Map?;
      return ' -> phase=${timer?['phase']} cell=${d['localPlayerCellId']}';
    }
    if (e.uri == '/lol-matchmaking/v1/ready-check' && d is Map) {
      return ' -> state=${d['state']} response=${d['playerResponse']}';
    }
    return '';
  }

  void _addLog(String line) {
    final t = DateTime.now().toIso8601String().substring(11, 19); // HH:mm:ss
    log.insert(0, '[$t] $line');
    if (log.length > _maxLogLines) log.removeLast();
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    client?.close();
    super.dispose();
  }
}
