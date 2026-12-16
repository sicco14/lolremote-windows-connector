/// Turns the raw LCU champ select session into the compact view the phone renders.
/// Drops secrets (chat JWTs, puuids) and precomputes "who is acting", bans and my action.
///
/// [ageMs] = how long ago the session was received; used to send an up-to-date
/// remaining time, so the phone can anchor its countdown on arrival.
Map<String, dynamic> buildChampSelectView(Map session, {int ageMs = 0}) {
  final localCell = session['localPlayerCellId'] as int? ?? -1;
  final actions = [
    for (final turn in (session['actions'] as List? ?? const []))
      for (final a in (turn as List)) a as Map,
  ];

  // The real client already flags the simultaneous bans as in progress during PLANNING,
  // but nobody can act on them before BAN_PICK.
  final planning = (session['timer'] as Map?)?['phase'] == 'PLANNING';

  // Cells with an action running right now (simultaneous bans/picks can have several).
  final acting = <int, String>{
    if (!planning)
      for (final a in actions)
        if (a['isInProgress'] == true && a['completed'] != true) a['actorCellId'] as int: a['type'] as String,
  };

  final myAction = planning
      ? null
      : actions.cast<Map?>().firstWhere(
          (a) => a!['actorCellId'] == localCell && a['isInProgress'] == true && a['completed'] != true,
          orElse: () => null,
        );

  // Cells whose pick is locked in.
  final locked = {
    for (final a in actions)
      if (a['type'] == 'pick' && a['completed'] == true) a['actorCellId'] as int,
  };

  // My pick is still to come but it's not my turn: I may hover ahead (shows teammates my
  // intent, like the client). During PLANNING hovering is always possible.
  final canHover = !planning &&
      myAction == null &&
      actions.any((a) => a['actorCellId'] == localCell && a['type'] == 'pick' && a['completed'] != true);

  final pickOrder = _pickOrder(session['actions'] as List? ?? const []);

  // Bans: completed ban actions, plus the revealed lists (enemy bans can be hidden until reveal).
  final bans = session['bans'] as Map? ?? const {};
  Set<int> banIds(bool ally, String revealedKey) => {
        for (final a in actions)
          if (a['type'] == 'ban' && a['completed'] == true && a['isAllyAction'] == ally && (a['championId'] as int? ?? 0) > 0)
            a['championId'] as int,
        for (final id in (bans[revealedKey] as List? ?? const []))
          if ((id as int) > 0) id,
      };

  Map<String, dynamic> player(Map p, {required bool ally}) {
    final cell = p['cellId'] as int;
    final hidden = p['nameVisibilityType'] == 'HIDDEN' || (p['gameName'] as String? ?? '').isEmpty;
    return {
      'cellId': cell,
      'championId': p['championId'] ?? 0, // locked or currently hovered by the server
      'pickIntent': p['championPickIntent'] ?? 0, // ally hover/declared intent
      'position': p['assignedPosition'] ?? '',
      'spell1': p['spell1Id'] ?? 0,
      'spell2': p['spell2Id'] ?? 0,
      'name': hidden ? null : '${p['gameName']}${(p['tagLine'] as String? ?? '').isEmpty ? '' : '#${p['tagLine']}'}',
      'isMe': ally && cell == localCell,
      'acting': acting[cell], // "ban" | "pick" | null
      'pickOrder': pickOrder[cell]?.$1, // 1 = first pick of the match (draft only)
      'lastPick': pickOrder[cell]?.$2 ?? false, // last pick of the match
    };
  }

  final timer = session['timer'] as Map? ?? const {};
  final left = (timer['adjustedTimeLeftInPhase'] as num? ?? 0).toInt() - ageMs;

  return {
    'localCellId': localCell,
    'phase': timer['phase'] ?? '', // PLANNING | BAN_PICK | FINALIZATION | GAME_STARTING
    'timeLeftMs': left < 0 ? 0 : left,
    'totalTimeMs': (timer['totalTimeInPhase'] as num? ?? 0).toInt(),
    'isInfinite': timer['isInfinite'] == true,
    'isCustomGame': session['isCustomGame'] == true,
    'numBans': bans['numBans'] ?? 0,
    'myBans': banIds(true, 'myTeamBans').toList(),
    'theirBans': banIds(false, 'theirTeamBans').toList(),
    'myTeam': [for (final p in (session['myTeam'] as List? ?? const [])) player(p as Map, ally: true)],
    'theirTeam': [for (final p in (session['theirTeam'] as List? ?? const [])) player(p as Map, ally: false)],
    'myAction': myAction == null
        ? null
        : {
            'id': myAction['id'],
            'type': myAction['type'],
            'championId': myAction['championId'] ?? 0,
          },
    'canHover': canHover,
    // Swap/trade offers: {id, cellId, state}. The client keeps pick order swaps AVAILABLE
    // after picks are locked, but swapping turns only works while neither player has locked in.
    'pickOrderSwaps': _offers(session['pickOrderSwaps'], (cell) => !locked.contains(localCell) && !locked.contains(cell)),
    'positionSwaps': _offers(session['positionSwaps'], (_) => true), // as the client says
    'trades': _offers(session['trades'], (_) => true), // the client only offers trades between locked champions
  };
}

/// Pick order of the whole match: cellId -> (position among all picks, is the last pick).
/// The session's action groups are the turns in order (draft: 1-2-2-2-2-1, alternating
/// teams), so the first and the last pick are in different teams, and pick order swaps move
/// the marks along. Empty when everybody picks at once (blind pick, ARAM): no order there.
Map<int, (int, bool)> _pickOrder(List turns) {
  final cells = <int>[];
  final groups = <int>{};
  for (var g = 0; g < turns.length; g++) {
    for (final a in (turns[g] as List).cast<Map>()) {
      final cell = a['actorCellId'] as int? ?? -1;
      if (a['type'] == 'pick' && cell >= 0 && !cells.contains(cell)) {
        cells.add(cell);
        groups.add(g);
      }
    }
  }
  if (groups.length < 2) return const {};
  return {for (var i = 0; i < cells.length; i++) cells[i]: (i + 1, i == cells.length - 1)};
}

/// Rune pages as the phone needs them (LCU pages carry long tooltips etc. we drop).
Map<String, dynamic> buildRunesView(List? pages, Map? current) => {
      'currentId': current?['id'],
      'pages': [
        for (final p in (pages ?? const []).cast<Map>())
          if (p['isValid'] != false)
            {
              'id': p['id'],
              'name': p['name'],
              'primaryStyleId': p['primaryStyleId'],
              'subStyleId': p['subStyleId'],
              'perks': p['selectedPerkIds'] ?? const [],
              'isEditable': p['isEditable'] == true,
            },
      ],
    };

/// Champ select chat for the phone: body + who wrote it. The sender is matched to a
/// teammate's cell (the phone shows name, champion or role); ids are dropped.
List<Map<String, dynamic>> buildChatView(List<Map> messages, Map session, Map? me) {
  final team = (session['myTeam'] as List? ?? const []).cast<Map>();
  bool same(Object? a, Object? b) => a != null && a != 0 && a != '' && a == b;
  return [
    for (final m in messages)
      // System messages arrive as codes ("joined_room", "left_room"): nothing to show.
      if (!(m['type'] == 'system' && RegExp(r'^[a-z_]+$').hasMatch('${m['body']}')))
      {
        'id': m['id'],
        'body': m['body'] ?? '',
        'system': m['type'] == 'system', // "X joined the lobby" etc.
        'me': me != null && (same(m['fromSummonerId'], me['summonerId']) || same(m['fromPid'], me['pid']) || same(m['fromId'], me['id'])),
        'cellId': team
            .where((p) =>
                same(p['summonerId'], m['fromSummonerId']) ||
                same(p['obfuscatedSummonerId'], m['fromObfuscatedSummonerId']) ||
                same(p['puuid'], m['fromPuuid']))
            .firstOrNull?['cellId'],
      },
  ];
}

/// [possible]: false turns an AVAILABLE offer into INVALID (no button on the phone).
List<Map<String, dynamic>> _offers(Object? list, bool Function(Object? cellId) possible) => [
      for (final o in (list as List? ?? const []).cast<Map>())
        {
          'id': o['id'],
          'cellId': o['cellId'],
          'state': o['state'] == 'AVAILABLE' && !possible(o['cellId']) ? 'INVALID' : o['state'],
        },
    ];
