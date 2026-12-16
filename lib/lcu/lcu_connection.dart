import 'dart:async';

import 'package:flutter/foundation.dart';

import 'debug_recorder.dart';
import 'lcu_client.dart';
import 'lcu_credentials.dart';
import 'summoner_info.dart';

enum LcuStatus { searching, connected }

/// Keeps a connection to the League Client alive: polls until the client
/// is running, connects, and starts searching again when it closes.
/// Also caches the latest value of every resource the phone needs.
class LcuConnection extends ChangeNotifier {
  static const _retryInterval = Duration(seconds: 3); // how often we look for the client
  static const _maxLogLines = 200; // keep the UI log bounded

  // LCU resources mirrored for the phone (exact URIs as they appear in events).
  static const phaseUri = '/lol-gameflow/v1/gameflow-phase';
  static const lobbyUri = '/lol-lobby/v2/lobby';
  static const searchUri = '/lol-matchmaking/v1/search';
  static const readyCheckUri = '/lol-matchmaking/v1/ready-check';
  static const champSelectUri = '/lol-champ-select/v1/session';
  static const runePagesUri = '/lol-perks/v1/pages';
  static const currentRunePageUri = '/lol-perks/v1/currentpage';
  static const _trackedUris = [
    phaseUri, lobbyUri, searchUri, readyCheckUri, champSelectUri, runePagesUri, currentRunePageUri, //
  ];

  /// Champions you may pick/ban in the current champ select (fetched when it starts).
  List<int>? pickableIds;
  List<int>? bannableIds;

  /// Favorite champions per role ("top", "jungle", ...), as starred in the client.
  Map<String, List<int>> favorites = const {};
  String? _lastTimerPhase; // refetch the lists when the champ select phase changes

  LcuStatus status = LcuStatus.searching;
  LcuClient? client;
  SummonerInfo? summoner;
  final List<String> log = [];

  /// Latest data per tracked URI; missing key = resource doesn't exist right now.
  final Map<String, dynamic> resources = {};

  /// When each resource last changed (for timers that count down between events).
  final Map<String, DateTime> receivedAt = {};

  String get gameflowPhase => resources[phaseUri] as String? ?? '-';

  // ---------- champ select chat ----------
  // Only the champ select conversation is kept; other chats (friends) are ignored and never logged.

  static const _chatBase = '/lol-chat/v1/conversations';
  static const _maxChatMessages = 50;

  /// Champ select chat, oldest first: raw LCU messages ({id, body, type, fromSummonerId, ...}).
  final List<Map> chatMessages = [];
  String? _chatId; // e.g. "1a2b…@champ-select.eu1.pvp.net"
  Map? chatMe; // /lol-chat/v1/me: tells which messages are mine
  DateTime? _lastChatLookup;

  bool get chatReady => _chatId != null;

  Timer? _retryTimer;
  bool _connecting = false;
  bool _loadingSummoner = false;

  /// Log file + champ select recordings for debugging.
  final recorder = DebugRecorder();

  void start() {
    recorder.start();
    _tryConnect();
    _retryTimer = Timer.periodic(_retryInterval, (_) => _tryConnect());
  }

  Future<void> _tryConnect() async {
    if (status == LcuStatus.connected) {
      if (summoner == null) _loadSummoner(); // client was still logging in last time
      return;
    }
    if (_connecting) return;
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
      _loadSummoner();
      await _loadResources(c);
      if (resources.containsKey(champSelectUri)) await _loadChampionLists(); // connected mid champ select
      notifyListeners();
    } catch (_) {
      // Client still starting up or not running: try again next tick.
    } finally {
      _connecting = false;
    }
  }

  // Initial values, since events only fire on changes. 404 = doesn't exist (e.g. no lobby).
  Future<void> _loadResources(LcuClient c) async {
    for (final uri in _trackedUris) {
      try {
        resources[uri] = await c.request('GET', uri);
        receivedAt[uri] = DateTime.now();
      } catch (_) {
        resources.remove(uri);
      }
    }
  }

  Future<void> _loadSummoner() async {
    final c = client;
    if (c == null || _loadingSummoner) return;
    _loadingSummoner = true;
    try {
      final first = summoner == null;
      summoner = await SummonerInfo.load(c);
      if (first) {
        // Logged in = the client is fully up: renew the event subscriptions (see resubscribe)
        // and reload what may have been missed meanwhile.
        c.resubscribe();
        await _loadResources(c);
      }
      notifyListeners();
    } catch (_) {
      // Not logged in yet; the retry timer tries again.
    } finally {
      _loadingSummoner = false;
    }
  }

  void _onDisconnected() {
    if (status != LcuStatus.connected) return;
    status = LcuStatus.searching;
    client = null;
    summoner = null;
    resources.clear();
    pickableIds = null;
    bannableIds = null;
    _resetChat();
    _addLog('League Client disconnected');
    notifyListeners();
  }

  void _onEvent(LcuEvent e) {
    if (e.uri.startsWith(_chatBase)) return _onChatEvent(e); // never logged: may be private chats
    if (_trackedUris.contains(e.uri)) {
      if (e.eventType == 'Delete') {
        resources.remove(e.uri);
      } else {
        resources[e.uri] = e.data;
        receivedAt[e.uri] = DateTime.now();
      }
    }
    if (e.uri == phaseUri) {
      // Back in lobby/home after a game: level and rank may have changed.
      if (gameflowPhase == 'Lobby' || gameflowPhase == 'None') _loadSummoner();
      // The client stopped sending ready check events (Dec 2026, even after resubscribing):
      // poll it instead, the phone's accept panel, auto accept and the push depend on it.
      if (gameflowPhase == 'ReadyCheck') {
        _ensureReadyCheck();
      } else {
        // Ready check over (declined, dodged, champ select). Its Delete event can be missing
        // too: a stale "InProgress, Accepted" would block auto accept and the push next time.
        resources.remove(readyCheckUri);
      }
    }
    if (e.uri == champSelectUri) _onChampSelectChanged(e);
    // Queue timer ticks every second; keep it out of the log.
    if (e.uri != searchUri) _addLog('${e.eventType} ${e.uri}${_summary(e)}');
    notifyListeners();
  }

  bool _pollingReadyCheck = false;

  /// Polls the ready check every second while the phase is ReadyCheck (about 10 s), so the
  /// accept panel, auto accept and the push never depend on its events alone (they can be
  /// missing, see LcuClient.resubscribe). Also replaces a stale one whose Delete was missed.
  Future<void> _ensureReadyCheck() async {
    if (_pollingReadyCheck) return;
    _pollingReadyCheck = true;
    try {
      while (gameflowPhase == 'ReadyCheck') {
        final c = client;
        if (c == null) return;
        try {
          final data = await c.request('GET', readyCheckUri);
          if (gameflowPhase != 'ReadyCheck') return;
          resources[readyCheckUri] = data;
          receivedAt[readyCheckUri] = DateTime.now();
          notifyListeners(); // PhoneBridge only sends when the state actually changed
        } catch (_) {
          // not there yet: try again
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    } finally {
      _pollingReadyCheck = false;
    }
  }

  // Pickable/bannable lists aren't pushed as events: fetch on each phase change, and keep
  // retrying while one is still empty (the client can return [] early in champ select).
  static const _listRetryInterval = Duration(seconds: 2);
  DateTime? _lastListFetch;

  void _onChampSelectChanged(LcuEvent e) {
    recorder.champSelectEvent(e.eventType, e.data);
    if (e.eventType == 'Delete') {
      pickableIds = null;
      bannableIds = null;
      _lastTimerPhase = null;
      _resetChat();
      return;
    }
    if (_chatId == null) _findChat(); // the chat can appear a bit after the session
    final phase = (e.data as Map?)?['timer']?['phase'] as String?;
    final listsMissing = (pickableIds?.isEmpty ?? true) || (bannableIds?.isEmpty ?? true);
    final retryDue = _lastListFetch == null || DateTime.now().difference(_lastListFetch!) > _listRetryInterval;
    if (phase != _lastTimerPhase || (listsMissing && retryDue)) {
      _lastTimerPhase = phase;
      _loadChampionLists();
    }
  }

  // The client keeps favorites in its account settings: {"favorites": {"top": [150, 54]}}.
  Future<Map<String, List<int>>?> _loadFavorites(LcuClient c) async {
    try {
      final res = await c.request('GET', '/lol-settings/v2/account/LCUPreferences/lol-champ-select') as Map?;
      final favs = (res?['data'] as Map?)?['favorites'] as Map? ?? const {};
      return {
        for (final e in favs.entries)
          if (e.value is List) e.key as String: (e.value as List).whereType<int>().toList(),
      };
    } catch (e) {
      _addLog('Favorites failed: $e');
      return null;
    }
  }

  Future<void> _loadChampionLists() async {
    final c = client;
    if (c == null) return;
    _lastListFetch = DateTime.now();
    // Fetched separately: one failing (e.g. bans not open yet) shouldn't drop the other.
    Future<List<int>?> fetch(String path) async {
      try {
        return ((await c.request('GET', path)) as List).cast<int>();
      } catch (e) {
        _addLog('$path failed: $e');
        return null;
      }
    }

    pickableIds = await fetch('/lol-champ-select/v1/pickable-champion-ids') ?? pickableIds;
    bannableIds = await fetch('/lol-champ-select/v1/bannable-champion-ids') ?? bannableIds;
    favorites = await _loadFavorites(c) ?? favorites;
    // Rune pages were loaded when we connected, often before login (no pages yet), and
    // events only report changes: reload them for every champ select.
    for (final uri in const [runePagesUri, currentRunePageUri]) {
      try {
        resources[uri] = await c.request('GET', uri);
        receivedAt[uri] = DateTime.now();
      } catch (e) {
        _addLog('$uri failed: $e');
      }
    }
    _addLog('Rune pages: ${(resources[runePagesUri] as List?)?.length ?? '-'}');
    _addLog('Champion lists: ${pickableIds?.length ?? '-'} pickable, ${bannableIds?.length ?? '-'} bannable');
    recorder.note('championLists', {
      'pickable': pickableIds?.length,
      'bannable': bannableIds?.length,
      // Short lists are suspicious (seen: 1 bannable in ranked); keep their content.
      if ((bannableIds?.length ?? 0) < 10) 'bannableIds': bannableIds,
    });
    notifyListeners();
  }

  // ---------- champ select chat ----------

  String get _chatPath => '$_chatBase/${Uri.encodeComponent(_chatId!)}';

  void _resetChat() {
    _chatId = null;
    chatMe = null;
    chatMessages.clear();
  }

  /// Looks up the champ select conversation and its messages (throttled: session events are frequent).
  Future<void> _findChat() async {
    final c = client;
    final now = DateTime.now();
    if (c == null || (_lastChatLookup != null && now.difference(_lastChatLookup!) < _listRetryInterval)) return;
    _lastChatLookup = now;
    try {
      final convs = (await c.request('GET', _chatBase) as List).cast<Map>();
      final conv = convs.where((m) => m['type'] == 'championSelect').firstOrNull;
      if (conv != null) await _openChat(c, conv['id'] as String);
    } catch (_) {
      // Chat service not ready yet: next session event tries again.
    }
  }

  Future<void> _openChat(LcuClient c, String id) async {
    if (_chatId == id) return;
    _chatId = id;
    chatMe = await c.request('GET', '/lol-chat/v1/me') as Map?;
    final history = (await c.request('GET', '$_chatPath/messages') as List).cast<Map>();
    if (_chatId != id) return; // champ select ended meanwhile
    chatMessages
      ..clear()
      ..addAll(history.length > _maxChatMessages ? history.sublist(history.length - _maxChatMessages) : history);
    _addLog('Champ select chat ready (${chatMessages.length} messages)'); // count only, never content
    notifyListeners();
  }

  void _onChatEvent(LcuEvent e) {
    final uri = Uri.decodeComponent(e.uri);
    final data = e.data;
    // New conversation: champ select chat started (other conversations are ignored).
    if (_chatId == null && e.eventType == 'Create' && data is Map && data['type'] == 'championSelect') {
      final c = client;
      if (c != null) unawaited(_openChat(c, data['id'] as String).catchError((_) {}));
      return;
    }
    final id = _chatId;
    if (id == null || !uri.startsWith('$_chatBase/$id/messages/') || e.eventType != 'Create' || data is! Map) return;
    if (chatMessages.any((m) => m['id'] == data['id'])) return;
    chatMessages.add(data);
    if (chatMessages.length > _maxChatMessages) chatMessages.removeAt(0);
    notifyListeners();
  }

  /// Sends a message to the champ select chat.
  Future<void> sendChat(String text) async {
    final c = client;
    if (c == null || _chatId == null) throw StateError('Chat not available');
    await c.request('POST', '$_chatPath/messages', {'body': text, 'type': 'groupchat'});
  }

  // Short human-readable hint per event, so the log stays readable.
  String _summary(LcuEvent e) {
    final d = e.data;
    if (d is String) return ' -> $d';
    if (e.uri == champSelectUri && d is Map) {
      final timer = d['timer'] as Map?;
      return ' -> phase=${timer?['phase']} cell=${d['localPlayerCellId']}';
    }
    if (e.uri == readyCheckUri && d is Map) {
      return ' -> state=${d['state']} response=${d['playerResponse']}';
    }
    return '';
  }

  void addLog(String line) {
    _addLog(line);
    notifyListeners();
  }

  void _addLog(String line) {
    final t = DateTime.now().toIso8601String().substring(11, 19); // HH:mm:ss
    log.insert(0, '[$t] $line');
    if (log.length > _maxLogLines) log.removeLast();
    recorder.logLine('[$t] $line');
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    client?.close();
    recorder.close();
    super.dispose();
  }
}
