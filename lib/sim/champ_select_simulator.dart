import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// Fake ranked-style champ select for testing the phone app without the League Client.
///
/// Produces a session in the same raw shape as the LCU's /lol-champ-select/v1/session,
/// so the normal view builder + phone UI are exercised. Bots hover/lock/ban on timers,
/// offer swaps and send swap requests; the phone's commands are handled like the client would.
class ChampSelectSimulator extends ChangeNotifier {
  // Shorter than real (30s) so a full draft takes ~3 minutes.
  static const planningTime = Duration(seconds: 12);
  static const banTime = Duration(seconds: 20);
  static const pickTurnTime = Duration(seconds: 20);
  static const finalizationTime = Duration(seconds: 25);
  static const gameStartingTime = Duration(seconds: 4);
  static const _tickInterval = Duration(milliseconds: 250);
  static const _swapAnswerDelay = Duration(seconds: 2);
  static const _swapAcceptChance = 0.7; // bots accept most swap requests
  static const _incomingRequestTimeout = Duration(seconds: 10);
  static const localCell = 2; // you are mid

  // Draft pick order: ally 0 | enemy 5,6 | ally 1,2 | enemy 7,8 | ally 3,4 | enemy 9
  static const _pickGroups = [
    [0], [5, 6], [1, 2], [7, 8], [3, 4], [9], //
  ];
  static const _positions = ['top', 'jungle', 'middle', 'bottom', 'utility'];
  static const _spellsByPosition = {
    'top': (4, 12), // Flash, Teleport
    'jungle': (4, 11), // Flash, Smite
    'middle': (4, 14), // Flash, Ignite
    'bottom': (4, 7), // Flash, Heal
    'utility': (4, 3), // Flash, Exhaust
  };
  static const _botNames = ['Baron Bob', 'Krug Life', 'Raptor Rita', 'Scuttle King'];

  /// Champions bots pick from (well-known ids).
  /// Used when the real client isn't running (its own favorites win otherwise).
  static const favorites = {
    'middle': [103, 61, 134, 4], // Ahri, Orianna, Syndra, Twisted Fate
  };

  static const championPool = [
    1, 2, 3, 4, 5, 7, 8, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, //
    31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 48, 50, 51, 53, 54, 55, 56, 57, 58, 59,
    61, 62, 63, 64, 67, 69, 75, 76, 80, 81, 84, 86, 89, 92, 99, 103, 104, 105, 111, 117, 119, 122, 157,
    222, 236, 238, 266, 412, 950,
  ];

  final DateTime Function() _now; // injectable for tests
  final Random _rng;

  ChampSelectSimulator({DateTime Function()? now, Random? random})
      : _now = now ?? DateTime.now,
        _rng = random ?? Random();

  Timer? _ticker;
  bool _running = false;
  bool get running => _running;

  late Map<String, dynamic> _s; // raw session (without timer, computed on read)
  String _stage = ''; // PLANNING | BAN | PICK | FINALIZATION | GAME_STARTING
  late DateTime _stageEnds;
  late Duration _stageTotal;
  int _pickGroup = 0;
  final Map<int, int> _hiddenEnemyBans = {}; // action id -> champ, revealed after the ban phase
  final List<(DateTime, void Function())> _scheduled = [];
  void Function(String line)? onLog; // -> connector debug log

  /// Phase as /lol-gameflow/v1/gameflow-phase would report it.
  String get gameflowPhase => _running ? 'ChampSelect' : 'None';

  /// Current session in LCU shape, with an up-to-date timer.
  Map<String, dynamic> get session {
    final left = _stageEnds.difference(_now()).inMilliseconds;
    return {
      ..._s,
      'timer': {
        'phase': switch (_stage) {
          'PLANNING' => 'PLANNING',
          'BAN' || 'PICK' => 'BAN_PICK',
          'FINALIZATION' => 'FINALIZATION',
          _ => 'GAME_STARTING',
        },
        'adjustedTimeLeftInPhase': left < 0 ? 0 : left,
        'totalTimeInPhase': _stageTotal.inMilliseconds,
        'isInfinite': false,
      },
    };
  }

  // ---------------- lifecycle ----------------

  void start({String? myName}) {
    stop();
    _s = _initialSession(myName ?? 'You#SIM');
    _hiddenEnemyBans.clear();
    _resetRunePages();
    _running = true;
    _log('Simulation started');
    _enterPlanning();
    _ticker = Timer.periodic(_tickInterval, (_) => tick());
  }

  void stop() {
    _ticker?.cancel();
    _ticker = null;
    _scheduled.clear();
    if (_running) {
      _running = false;
      _log('Simulation stopped');
      notifyListeners();
    }
  }

  /// Advances scheduled bot actions and stage timeouts. Called by the ticker (or tests).
  void tick() {
    if (!_running) return;
    final now = _now();
    final due = _scheduled.where((e) => !e.$1.isAfter(now)).toList();
    _scheduled.removeWhere(due.contains);
    for (final e in due) {
      e.$2();
    }
    if (_running && !now.isBefore(_stageEnds)) _onStageTimeout();
    if (_running && _stage == 'PICK' && _groupDone()) _nextPickGroup();
    notifyListeners();
  }

  void _after(Duration d, void Function() f) => _scheduled.add((_now().add(d), f));

  Duration _randomDelay(int minS, int maxS) => Duration(milliseconds: (minS + _rng.nextDouble() * (maxS - minS)) * 1000 ~/ 1);

  void _setStage(String stage, Duration length) {
    _stage = stage;
    _stageTotal = length;
    _stageEnds = _now().add(length);
  }

  // ---------------- stages ----------------

  void _enterPlanning() {
    _setStage('PLANNING', planningTime);
    // Allies declare what they want to play.
    for (final p in _myTeam) {
      final cell = p['cellId'] as int;
      if (cell == localCell) continue;
      _after(_randomDelay(1, 8), () => p['championPickIntent'] = _randomFreeChampion());
    }
    _s['positionSwaps'] = _offersFor(_allyBotCells, startId: 100);
    // Support asks you to swap positions.
    _after(const Duration(seconds: 4), () => _incomingRequest('positionSwaps', 4));
  }

  void _enterBan() {
    _setStage('BAN', banTime);
    _s['positionSwaps'] = <Map<String, dynamic>>[]; // positions are fixed after planning
    for (final a in _actionsOfType('ban')) {
      a['isInProgress'] = true;
      final cell = a['actorCellId'] as int;
      if (cell == localCell) continue;
      _after(_randomDelay(2, 14), () {
        final champ = _randomFreeChampion();
        if (a['isAllyAction'] == true) {
          a['championId'] = champ;
        } else {
          _hiddenEnemyBans[a['id'] as int] = champ; // enemy bans stay hidden until reveal
        }
        a['completed'] = true;
        a['isInProgress'] = false;
      });
    }
  }

  void _endBan() {
    for (final a in _actionsOfType('ban')) {
      final hidden = _hiddenEnemyBans[a['id']];
      if (hidden != null) a['championId'] = hidden;
      a['completed'] = true; // missed ban = no ban (championId 0)
      a['isInProgress'] = false;
    }
    final bans = _s['bans'] as Map;
    bans['myTeamBans'] = [for (final a in _actionsOfType('ban')) if (a['isAllyAction'] == true && a['championId'] != 0) a['championId']];
    bans['theirTeamBans'] = [for (final a in _actionsOfType('ban')) if (a['isAllyAction'] != true && a['championId'] != 0) a['championId']];
    _pickGroup = 0;
    _s['pickOrderSwaps'] = _offersFor(_allyBotCells, startId: 200);
    // Bot support (picks late) asks to swap pick order with you a bit into the pick phase.
    _after(const Duration(seconds: 3), () => _incomingRequest('pickOrderSwaps', 4));
    _startPickGroup();
  }

  void _startPickGroup() {
    _setStage('PICK', pickTurnTime);
    for (final a in _currentGroupActions()) {
      a['isInProgress'] = true;
      final cell = a['actorCellId'] as int;
      if (cell != localCell) _scheduleBotPick(cell);
    }
  }

  // Bots look up their action when the timer fires: pick order swaps may have moved it.
  void _scheduleBotPick(int cell) {
    final hoverAt = _randomDelay(1, 4);
    _after(hoverAt, () {
      final a = _inProgressActionOf(cell);
      if (a == null) return;
      final player = _player(cell);
      final intent = player?['championPickIntent'] as int? ?? 0;
      final champ = intent > 0 && _isFree(intent) ? intent : _randomFreeChampion();
      a['championId'] = champ;
      if (a['isAllyAction'] == true) player?['championPickIntent'] = champ;
    });
    _after(hoverAt + _randomDelay(2, 5), () {
      final a = _inProgressActionOf(cell);
      if (a != null) _completePick(a);
    });
  }

  void _completePick(Map<String, dynamic> a) {
    var champ = a['championId'] as int? ?? 0;
    if (champ == 0 || !_isFree(champ, ignoreAction: a)) champ = _randomFreeChampion();
    a['championId'] = champ;
    a['completed'] = true;
    a['isInProgress'] = false;
    final p = _player(a['actorCellId'] as int);
    p?['championId'] = champ;
    p?['championPickIntent'] = 0;
    _refreshPickOrderSwaps();
  }

  bool _groupDone() => _currentGroupActions().every((a) => a['completed'] == true);

  void _nextPickGroup() {
    _pickGroup++;
    if (_pickGroup >= _pickGroups.length) {
      _enterFinalization();
    } else {
      _startPickGroup();
    }
  }

  void _enterFinalization() {
    _setStage('FINALIZATION', finalizationTime);
    _s['pickOrderSwaps'] = <Map<String, dynamic>>[];
    _s['trades'] = _offersFor(_allyBotCells, startId: 300);
    // Jungler wants your champion.
    _after(const Duration(seconds: 5), () => _incomingRequest('trades', 1));
  }

  void _onStageTimeout() {
    switch (_stage) {
      case 'PLANNING':
        _enterBan();
      case 'BAN':
        _endBan();
      case 'PICK':
        // Real client would dodge an AFK player; the sim just auto-locks.
        for (final a in _currentGroupActions()) {
          if (a['completed'] != true) _completePick(a);
        }
        _nextPickGroup();
      case 'FINALIZATION':
        _s['trades'] = <Map<String, dynamic>>[];
        _setStage('GAME_STARTING', gameStartingTime);
      case 'GAME_STARTING':
        stop();
    }
  }

  // ---------------- phone commands ----------------

  /// Handles a phone command. Returns an error message, or null on success.
  String? handle(String action, Map<String, dynamic> msg) {
    if (!_running) return 'Simulation not running';
    final result = switch (action) {
      'hover' => _hover(msg['championId'] as int? ?? 0),
      'lock' => _lock(),
      'setSpells' => _setSpells(msg['spell1'] as int?, msg['spell2'] as int?),
      'swapRequest' => _swapRequest(msg['kind'] as String?, msg['offerId']),
      'swapAccept' => _swapAnswer(msg['kind'] as String?, msg['offerId'], accept: true),
      'swapDecline' => _swapAnswer(msg['kind'] as String?, msg['offerId'], accept: false),
      'swapCancel' => _swapCancel(msg['kind'] as String?, msg['offerId']),
      'selectRunePage' => _selectRunePage(msg['pageId']),
      'applyRunes' => _applyRunes(msg),
      _ => 'Not available in simulation: $action',
    };
    _log('Phone: $action${result == null ? '' : ' failed: $result'}');
    notifyListeners();
    return result;
  }

  String? _hover(int champ) {
    if (champ <= 0) return 'No champion';
    final me = _player(localCell)!;
    if (_stage == 'PLANNING') {
      // Declaring intent during planning.
      if (!_isFree(champ)) return 'Champion not available';
      me['championPickIntent'] = champ;
      return null;
    }
    final a = _inProgressActionOf(localCell);
    if (a == null) return 'Not your turn';
    if (!_isFree(champ, ignoreAction: a)) return 'Champion not available';
    a['championId'] = champ;
    if (a['type'] == 'pick') me['championPickIntent'] = champ;
    return null;
  }

  String? _lock() {
    final a = _inProgressActionOf(localCell);
    if (a == null) return 'Not your turn';
    if ((a['championId'] as int? ?? 0) == 0) return 'Choose a champion first';
    if (a['type'] == 'ban') {
      a['completed'] = true;
      a['isInProgress'] = false;
    } else {
      _completePick(a);
    }
    return null;
  }

  String? _setSpells(int? s1, int? s2) {
    if (s1 == null || s2 == null || s1 == s2) return 'Invalid spells';
    final me = _player(localCell)!;
    me['spell1Id'] = s1;
    me['spell2Id'] = s2;
    return null;
  }

  String? _swapRequest(String? kind, Object? id) {
    final offer = _offer(kind, id);
    if (offer == null) return 'Swap not found';
    if (offer['state'] != 'AVAILABLE') return 'Swap not available';
    offer['state'] = 'SENT';
    _after(_swapAnswerDelay, () {
      if (offer['state'] != 'SENT') return; // cancelled meanwhile
      if (_rng.nextDouble() < _swapAcceptChance) {
        _performSwap(kind!, offer['cellId'] as int);
        offer['state'] = 'AVAILABLE';
        _log('Bot accepted $kind swap');
      } else {
        offer['state'] = 'DECLINED';
        _log('Bot declined $kind swap');
        _after(const Duration(seconds: 2), () => offer['state'] = 'AVAILABLE');
      }
    });
    return null;
  }

  String? _swapAnswer(String? kind, Object? id, {required bool accept}) {
    final offer = _offer(kind, id);
    if (offer == null || offer['state'] != 'RECEIVED') return 'No pending request';
    if (accept) _performSwap(kind!, offer['cellId'] as int);
    offer['state'] = 'AVAILABLE';
    return null;
  }

  String? _swapCancel(String? kind, Object? id) {
    final offer = _offer(kind, id);
    if (offer == null || offer['state'] != 'SENT') return 'No request to cancel';
    offer['state'] = 'AVAILABLE';
    return null;
  }

  void _performSwap(String kind, int otherCell) {
    final me = _player(localCell)!;
    final other = _player(otherCell)!;
    switch (kind) {
      case 'positionSwaps':
        final pos = me['assignedPosition'];
        me['assignedPosition'] = other['assignedPosition'];
        other['assignedPosition'] = pos;
      case 'pickOrderSwaps':
        // Swap who owns the remaining pick actions.
        for (final a in _actionsOfType('pick')) {
          if (a['completed'] == true) continue;
          if (a['actorCellId'] == localCell) {
            a['actorCellId'] = otherCell;
          } else if (a['actorCellId'] == otherCell) {
            a['actorCellId'] = localCell;
          }
        }
        // The bot may now be on an in-progress action that was mine.
        if (_inProgressActionOf(otherCell) != null) _scheduleBotPick(otherCell);
      case 'trades':
        final champ = me['championId'];
        me['championId'] = other['championId'];
        other['championId'] = champ;
    }
  }

  // A bot asks you to swap; it expires if you don't answer.
  void _incomingRequest(String kind, int fromCell) {
    final offer = (_s[kind] as List).cast<Map<String, dynamic>>().where((o) => o['cellId'] == fromCell).firstOrNull;
    if (offer == null || offer['state'] != 'AVAILABLE') return;
    offer['state'] = 'RECEIVED';
    _log('Bot (cell $fromCell) sent a $kind request');
    _after(_incomingRequestTimeout, () {
      if (offer['state'] == 'RECEIVED') offer['state'] = 'AVAILABLE';
    });
  }

  // Pick order swaps only make sense while both players still have to pick.
  void _refreshPickOrderSwaps() {
    final offers = (_s['pickOrderSwaps'] as List).cast<Map<String, dynamic>>();
    final iPicked = _hasPicked(localCell);
    for (final o in offers) {
      if (iPicked || _hasPicked(o['cellId'] as int)) o['state'] = 'INVALID';
    }
  }

  // ---------------- runes ----------------

  /// Fake rune pages in LCU shape (real perk ids, so icons resolve on the phone).
  final List<Map<String, dynamic>> runePages = [];
  int? _currentRunePageId;

  Map<String, dynamic>? get currentRunePage => runePages.where((p) => p['id'] == _currentRunePageId).firstOrNull;

  void _resetRunePages() {
    Map<String, dynamic> page(int id, String name, int primary, int sub, List<int> perks) => {
          'id': id,
          'name': name,
          'primaryStyleId': primary,
          'subStyleId': sub,
          'selectedPerkIds': perks,
          'isEditable': true,
          'isValid': true,
        };
    runePages
      ..clear()
      ..addAll([
        page(1, 'Conqueror Bruiser', 8000, 8400, [8010, 9111, 9104, 8299, 8446, 8473, 5005, 5008, 5001]),
        page(2, 'Electrocute Burst', 8100, 8300, [8112, 8143, 8137, 8135, 8345, 8347, 5008, 5008, 5011]),
        page(3, 'Aery Support', 8200, 8300, [8214, 8226, 8210, 8237, 8345, 8347, 5008, 5008, 5001]),
      ]);
    _currentRunePageId = 1;
  }

  /// Two fixed "recommendations" (shape of LcuCommands' recommendedRunes result).
  List<Map<String, dynamic>> recommendedRunes(int championId) => championId <= 0
      ? const []
      : const [
          {'primaryStyleId': 8000, 'subStyleId': 8100, 'perks': [8010, 9111, 9105, 8014, 8126, 8105, 5008, 5008, 5001], 'position': 'MIDDLE'},
          {'primaryStyleId': 8000, 'subStyleId': 8100, 'perks': [8005, 9111, 9105, 8014, 8126, 8105, 5008, 5008, 5001], 'position': 'MIDDLE'},
        ];

  String? _selectRunePage(Object? id) {
    if (runePages.every((p) => p['id'] != id)) return 'Rune page not found';
    _currentRunePageId = id as int;
    return null;
  }

  String? _applyRunes(Map<String, dynamic> msg) {
    runePages.removeWhere((p) => (p['name'] as String).startsWith('lolremote'));
    final id = 100 + _rng.nextInt(1000);
    runePages.add({
      'id': id,
      'name': 'lolremote: ${msg['name'] ?? 'Runes'}',
      'primaryStyleId': msg['primaryStyleId'],
      'subStyleId': msg['subStyleId'],
      'selectedPerkIds': msg['perks'],
      'isEditable': true,
      'isValid': true,
    });
    _currentRunePageId = id;
    return null;
  }

  // ---------------- helpers ----------------

  List<Map<String, dynamic>> get _myTeam => (_s['myTeam'] as List).cast<Map<String, dynamic>>();
  List<Map<String, dynamic>> get _theirTeam => (_s['theirTeam'] as List).cast<Map<String, dynamic>>();
  List<int> get _allyBotCells => [for (final p in _myTeam) if (p['cellId'] != localCell) p['cellId'] as int];

  Iterable<Map<String, dynamic>> get _allActions =>
      (_s['actions'] as List).expand((g) => (g as List).cast<Map<String, dynamic>>());

  Iterable<Map<String, dynamic>> _actionsOfType(String type) => _allActions.where((a) => a['type'] == type);

  // actions[0] = bans, actions[1..] = pick groups
  List<Map<String, dynamic>> _currentGroupActions() =>
      ((_s['actions'] as List)[1 + _pickGroup] as List).cast<Map<String, dynamic>>();

  Map<String, dynamic>? _inProgressActionOf(int cell) => _allActions
      .where((a) => a['actorCellId'] == cell && a['isInProgress'] == true && a['completed'] != true)
      .firstOrNull;

  Map<String, dynamic>? _player(int cell) =>
      [..._myTeam, ..._theirTeam].where((p) => p['cellId'] == cell).firstOrNull;

  bool _hasPicked(int cell) => (_player(cell)?['championId'] as int? ?? 0) > 0;

  Map<String, dynamic>? _offer(String? kind, Object? id) {
    if (kind == null || _s[kind] is! List) return null;
    return (_s[kind] as List).cast<Map<String, dynamic>>().where((o) => o['id'] == id).firstOrNull;
  }

  List<Map<String, dynamic>> _offersFor(List<int> cells, {required int startId}) => [
        for (var i = 0; i < cells.length; i++) {'id': startId + i, 'cellId': cells[i], 'state': 'AVAILABLE'},
      ];

  /// Not banned, not locked/hovered in another pick action.
  bool _isFree(int champ, {Map<String, dynamic>? ignoreAction}) {
    for (final a in _allActions) {
      if (identical(a, ignoreAction)) continue;
      if (a['championId'] == champ) return false;
    }
    return !_hiddenEnemyBans.containsValue(champ);
  }

  int _randomFreeChampion() {
    final free = championPool.where((c) => _isFree(c)).toList();
    return free[_rng.nextInt(free.length)];
  }

  Map<String, dynamic> _initialSession(String myName) {
    var actionId = 1;
    Map<String, dynamic> action(int cell, String type) => {
          'id': actionId++,
          'actorCellId': cell,
          'championId': 0,
          'completed': false,
          'isAllyAction': cell < 5,
          'isInProgress': false,
          'type': type,
        };
    Map<String, dynamic> player(int cell) {
      final ally = cell < 5;
      final pos = ally ? _positions[cell] : '';
      final spells = _spellsByPosition[_positions[cell % 5]]!;
      final isMe = cell == localCell;
      final botName = cell < localCell ? _botNames[cell] : (cell < 5 ? _botNames[cell - 1] : '');
      return {
        'cellId': cell,
        'championId': 0,
        'championPickIntent': 0,
        'assignedPosition': pos,
        'spell1Id': spells.$1,
        'spell2Id': spells.$2,
        'gameName': ally ? (isMe ? myName.split('#').first : botName) : '',
        'tagLine': ally ? (isMe && myName.contains('#') ? myName.split('#').last : 'BOT') : '',
        'nameVisibilityType': ally ? 'VISIBLE' : 'HIDDEN',
        'team': ally ? 1 : 2,
      };
    }

    return {
      'localPlayerCellId': localCell,
      'isCustomGame': false,
      'hasSimultaneousBans': true,
      'bans': {'numBans': 10, 'myTeamBans': [], 'theirTeamBans': []},
      'actions': [
        [for (var c = 0; c < 10; c++) action(c, 'ban')],
        for (final g in _pickGroups) [for (final c in g) action(c, 'pick')],
      ],
      'myTeam': [for (var c = 0; c < 5; c++) player(c)],
      'theirTeam': [for (var c = 5; c < 10; c++) player(c)],
      'pickOrderSwaps': <Map<String, dynamic>>[],
      'positionSwaps': <Map<String, dynamic>>[],
      'trades': <Map<String, dynamic>>[],
    };
  }

  void _log(String line) => onLog?.call('[SIM] $line');

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
