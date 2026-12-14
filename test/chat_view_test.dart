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
}
