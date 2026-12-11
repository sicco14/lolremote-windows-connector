import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/bridge/champ_select_view.dart';

/// Synthetic session shaped like the LCU's /lol-champ-select/v1/session.
Map<String, dynamic> session() => {
      'localPlayerCellId': 1,
      'chatDetails': {'multiUserChatPassword': 'secret-jwt'},
      'timer': {'phase': 'BAN_PICK', 'adjustedTimeLeftInPhase': 30000, 'totalTimeInPhase': 30000, 'isInfinite': false},
      'bans': {'numBans': 10, 'myTeamBans': [], 'theirTeamBans': [55]},
      'actions': [
        [
          {'id': 1, 'actorCellId': 0, 'type': 'ban', 'championId': 103, 'completed': true, 'isInProgress': false, 'isAllyAction': true},
          {'id': 2, 'actorCellId': 5, 'type': 'ban', 'championId': 55, 'completed': true, 'isInProgress': false, 'isAllyAction': false},
        ],
        [
          {'id': 3, 'actorCellId': 1, 'type': 'pick', 'championId': 80, 'completed': false, 'isInProgress': true, 'isAllyAction': true},
          {'id': 4, 'actorCellId': 2, 'type': 'pick', 'championId': 0, 'completed': false, 'isInProgress': false, 'isAllyAction': true},
        ],
      ],
      'myTeam': [
        {'cellId': 0, 'championId': 0, 'championPickIntent': 0, 'assignedPosition': 'top', 'spell1Id': 4, 'spell2Id': 12, 'gameName': '', 'nameVisibilityType': 'HIDDEN', 'puuid': 'x'},
        {'cellId': 1, 'championId': 80, 'championPickIntent': 80, 'assignedPosition': 'jungle', 'spell1Id': 4, 'spell2Id': 11, 'gameName': 'sicco', 'tagLine': '1337', 'nameVisibilityType': 'VISIBLE', 'puuid': 'y'},
      ],
      'theirTeam': [
        {'cellId': 5, 'championId': 0, 'assignedPosition': '', 'spell1Id': 0, 'spell2Id': 0, 'gameName': '', 'nameVisibilityType': 'HIDDEN'},
      ],
      'pickOrderSwaps': [
        {'id': 7, 'cellId': 0, 'state': 'AVAILABLE'},
      ],
      'positionSwaps': [],
      'trades': [],
    };

void main() {
  test('builds compact view', () {
    final v = buildChampSelectView(session(), ageMs: 1000);
    expect(v['phase'], 'BAN_PICK');
    expect(v['timeLeftMs'], 29000);
    expect(v['myBans'], [103]);
    expect(v['theirBans'], [55]);
    expect(v['myAction'], {'id': 3, 'type': 'pick', 'championId': 80});

    final me = (v['myTeam'] as List)[1] as Map;
    expect(me['isMe'], isTrue);
    expect(me['name'], 'sicco#1337');
    expect(me['acting'], 'pick');
    expect(((v['myTeam'] as List)[0] as Map)['name'], isNull); // hidden player
    expect(v['pickOrderSwaps'], [
      {'id': 7, 'cellId': 0, 'state': 'AVAILABLE'},
    ]);
  });

  test('never leaks secrets', () {
    final text = buildChampSelectView(session()).toString();
    expect(text, isNot(contains('secret-jwt')));
    expect(text, isNot(contains('puuid')));
  });

  // Real ranked sessions flag the simultaneous bans as in progress already during PLANNING.
  test('no action and nobody acting during planning', () {
    final s = session()..['timer'] = {'phase': 'PLANNING', 'adjustedTimeLeftInPhase': 10000, 'totalTimeInPhase': 10000};
    final v = buildChampSelectView(s);
    expect(v['myAction'], isNull);
    expect((v['myTeam'] as List).every((p) => (p as Map)['acting'] == null), isTrue);
  });

  test('time left never negative', () {
    expect(buildChampSelectView(session(), ageMs: 99999)['timeLeftMs'], 0);
  });
}
