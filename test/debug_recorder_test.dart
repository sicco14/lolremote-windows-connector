import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/lcu/debug_recorder.dart';

void main() {
  test('sanitize strips names, ids and chat secrets at any depth', () {
    final out = DebugRecorder.sanitize({
      'chatDetails': {'jwt': 'x'},
      'myTeam': [
        {'cellId': 1, 'gameName': 'sicco', 'tagLine': '1337', 'puuid': 'p', 'summonerId': 5, 'championId': 80},
      ],
      'pickOrderSwaps': [
        {'id': 5, 'cellId': 3, 'state': 'AVAILABLE'},
      ],
    });
    final text = jsonEncode(out);
    for (final secret in ['sicco', '1337', '"p"', 'jwt', 'summonerId', 'chatDetails']) {
      expect(text, isNot(contains(secret)));
    }
    expect(text, contains('"championId":80'));
    expect(text, contains('"pickOrderSwaps"'));
  });

  test('writes one recording per champ select', () async {
    final tmp = await Directory.systemTemp.createTemp('lolremote_rec');
    final r = DebugRecorder(dir: tmp.path)..start();
    r.champSelectEvent('Create', {'gameName': 'secret', 'timer': {'phase': 'PLANNING'}});
    r.note('command', {'args': {'action': 'lock'}, 'ok': true});
    r.champSelectEvent('Delete', null);
    await r.close();

    final files = Directory('${tmp.path}\\recordings').listSync().whereType<File>().toList();
    expect(files, hasLength(1));
    final lines = files.single.readAsLinesSync();
    expect(lines, hasLength(3));
    expect(lines.join(), isNot(contains('secret')));
    await tmp.delete(recursive: true);
  });
}
