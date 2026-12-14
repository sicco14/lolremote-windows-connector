import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/bridge/champ_select_view.dart';

void main() {
  final session = {
    'myTeam': [
      {'cellId': 0, 'summonerId': 11},
      {'cellId': 1, 'summonerId': 0, 'obfuscatedSummonerId': 77}, // ranked: hidden ids
      {'cellId': 2, 'summonerId': 33},
    ],
  };

  test('chat messages: sender matched to a teammate cell, mine flagged, ids dropped', () {
    final view = buildChatView(
      [
        {'id': 'a', 'body': 'hi', 'type': 'groupchat', 'fromSummonerId': 11},
        {'id': 'b', 'body': 'gl', 'type': 'groupchat', 'fromSummonerId': 0, 'fromObfuscatedSummonerId': 77},
        {'id': 'c', 'body': 'me', 'type': 'groupchat', 'fromSummonerId': 33},
        {'id': 'd', 'body': 'X joined the lobby', 'type': 'system'},
      ],
      session,
      {'summonerId': 33},
    );
    expect(view.map((m) => m['cellId']), [0, 1, 2, null]);
    expect(view.map((m) => m['me']), [false, false, true, false]);
    expect(view.last['system'], isTrue);
    expect(view.first.keys, unorderedEquals(['id', 'body', 'system', 'me', 'cellId']));
  });

  test('system codes like joined_room are dropped', () {
    final view = buildChatView(
      [
        {'id': 'a', 'body': 'joined_room', 'type': 'system'},
        {'id': 'b', 'body': 'left_room', 'type': 'system'},
        {'id': 'c', 'body': 'joined_room', 'type': 'groupchat', 'fromSummonerId': 11}, // a player typing it stays
      ],
      session,
      null,
    );
    expect(view.map((m) => m['id']), ['c']);
  });

  test('pick order swaps only while neither player is locked in', () {
    Map<String, dynamic> view({required bool meLocked, required bool otherLocked}) => buildChampSelectView({
          'localPlayerCellId': 0,
          'actions': [
            [
              {'id': 1, 'actorCellId': 0, 'type': 'pick', 'completed': meLocked, 'isInProgress': false, 'championId': 10},
              {'id': 2, 'actorCellId': 1, 'type': 'pick', 'completed': otherLocked, 'isInProgress': false, 'championId': 20},
            ],
          ],
          'pickOrderSwaps': [{'id': 5, 'cellId': 1, 'state': 'AVAILABLE'}],
          'positionSwaps': [{'id': 6, 'cellId': 1, 'state': 'AVAILABLE'}],
          'trades': [{'id': 7, 'cellId': 1, 'state': 'AVAILABLE'}],
        });
    String state(Map v, String kind) => ((v[kind] as List).single as Map)['state'] as String;

    final open = view(meLocked: false, otherLocked: false);
    expect(state(open, 'pickOrderSwaps'), 'AVAILABLE');
    expect(state(open, 'positionSwaps'), 'AVAILABLE');

    for (final v in [view(meLocked: true, otherLocked: false), view(meLocked: false, otherLocked: true)]) {
      expect(state(v, 'pickOrderSwaps'), 'INVALID');
      expect(state(v, 'positionSwaps'), 'AVAILABLE'); // left to the client
    }
    expect(state(view(meLocked: true, otherLocked: true), 'trades'), 'AVAILABLE'); // the client decides trades
  });
}
