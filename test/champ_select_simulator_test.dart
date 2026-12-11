import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/bridge/champ_select_view.dart';
import 'package:lolremote_connector/sim/champ_select_simulator.dart';

/// Drives the simulator with a fake clock instead of real time.
class SimHarness {
  DateTime now = DateTime(2026);
  late final sim = ChampSelectSimulator(now: () => now, random: Random(1));

  Map<String, dynamic> get view => buildChampSelectView(sim.session);

  /// Advances the clock in 250 ms steps, ticking like the real timer.
  void advance(Duration d) {
    final end = now.add(d);
    while (now.isBefore(end) && sim.running) {
      now = now.add(const Duration(milliseconds: 250));
      sim.tick();
    }
  }

  /// Advances until [cond] is true (max [limit]).
  void advanceUntil(bool Function() cond, {Duration limit = const Duration(minutes: 5)}) {
    final end = now.add(limit);
    while (!cond() && now.isBefore(end) && sim.running) {
      now = now.add(const Duration(milliseconds: 250));
      sim.tick();
    }
    expect(cond(), isTrue, reason: 'condition not reached');
  }

  Map get me => (view['myTeam'] as List).cast<Map>().firstWhere((p) => p['isMe'] == true);
}

void main() {
  test('full draft runs to the end when the player does nothing', () {
    final h = SimHarness();
    h.sim.start(myName: 'Tester#EUW');
    expect(h.view['phase'], 'PLANNING');

    h.advanceUntil(() => h.view['phase'] == 'BAN_PICK');
    h.advanceUntil(() => h.view['phase'] == 'FINALIZATION');

    // Every player has a unique champion.
    final champs = [
      for (final p in [...h.view['myTeam'] as List, ...h.view['theirTeam'] as List]) (p as Map)['championId'],
    ];
    expect(champs.every((c) => c > 0), isTrue);
    expect(champs.toSet(), hasLength(10));

    h.advanceUntil(() => !h.sim.running);
    expect(h.sim.gameflowPhase, 'None');
  });

  test('player bans, hovers and locks', () {
    final h = SimHarness();
    h.sim.start();
    h.advanceUntil(() => h.view['myAction']?['type'] == 'ban');
    expect(h.sim.handle('lock', {}), 'Choose a champion first');
    expect(h.sim.handle('hover', {'championId': 103}), isNull);
    expect(h.sim.handle('lock', {}), isNull);

    // Our ban shows up after the reveal.
    h.advanceUntil(() => (h.view['myBans'] as List).contains(103));

    h.advanceUntil(() => h.view['myAction']?['type'] == 'pick');
    expect(h.sim.handle('hover', {'championId': 103}), 'Champion not available'); // banned
    final free = ChampSelectSimulator.championPool.firstWhere((c) => h.sim.handle('hover', {'championId': c}) == null);
    expect(h.me['pickIntent'], free);
    expect(h.sim.handle('lock', {}), isNull);
    expect(h.me['championId'], free);
    expect(h.sim.handle('lock', {}), 'Not your turn');
  });

  test('incoming position swap request can be accepted', () {
    final h = SimHarness();
    h.sim.start();
    h.advanceUntil(() => (h.view['positionSwaps'] as List).any((o) => o['state'] == 'RECEIVED'));
    final offer = (h.view['positionSwaps'] as List).cast<Map>().firstWhere((o) => o['state'] == 'RECEIVED');
    expect(h.me['position'], 'middle');
    expect(h.sim.handle('swapAccept', {'kind': 'positionSwaps', 'offerId': offer['id']}), isNull);
    expect(h.me['position'], 'utility'); // swapped with the support bot
  });

  test('pick order swap request gets an answer', () {
    final h = SimHarness();
    h.sim.start();
    h.advanceUntil(() => (h.view['pickOrderSwaps'] as List).isNotEmpty);
    final offer = (h.view['pickOrderSwaps'] as List).cast<Map>().firstWhere((o) => o['state'] == 'AVAILABLE');
    expect(h.sim.handle('swapRequest', {'kind': 'pickOrderSwaps', 'offerId': offer['id']}), isNull);
    Map current() => (h.view['pickOrderSwaps'] as List).cast<Map>().firstWhere((o) => o['id'] == offer['id']);
    expect(current()['state'], 'SENT');
    h.advanceUntil(() => current()['state'] != 'SENT');
    expect(['AVAILABLE', 'DECLINED', 'INVALID'], contains(current()['state']));
  });

  test('rune pages: select and apply recommended', () {
    final h = SimHarness();
    h.sim.start();
    expect(h.sim.currentRunePage?['id'], 1);
    expect(h.sim.handle('selectRunePage', {'pageId': 2}), isNull);
    expect(h.sim.currentRunePage?['id'], 2);

    final rec = h.sim.recommendedRunes(80).first;
    expect(h.sim.handle('applyRunes', {...rec, 'name': 'Pantheon'}), isNull);
    expect(h.sim.currentRunePage?['name'], 'lolremote: Pantheon');
    // Applying again replaces our page instead of adding another.
    h.sim.handle('applyRunes', {...rec, 'name': 'Pantheon'});
    expect(h.sim.runePages.where((p) => (p['name'] as String).startsWith('lolremote')), hasLength(1));
  });

  test('spells can be changed, same spell twice is rejected', () {
    final h = SimHarness();
    h.sim.start();
    expect(h.sim.handle('setSpells', {'spell1': 4, 'spell2': 4}), 'Invalid spells');
    expect(h.sim.handle('setSpells', {'spell1': 6, 'spell2': 4}), isNull);
    expect(h.me['spell1'], 6);
  });
}
