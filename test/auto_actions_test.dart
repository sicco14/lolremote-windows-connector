import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/bridge/auto_actions.dart';
import 'package:lolremote_connector/lcu/lcu_client.dart';
import 'package:lolremote_connector/lcu/lcu_connection.dart';
import 'package:lolremote_connector/lcu/lcu_credentials.dart';

/// Records REST calls instead of talking to a League Client.
class FakeLcu extends LcuClient {
  FakeLcu() : super(const LcuCredentials(port: 1, password: 'x'));

  final calls = <String>[];

  @override
  Future<dynamic> request(String method, String path, [Object? body]) async {
    calls.add('$method $path ${body ?? ''}'.trim());
    return null;
  }
}

Map<String, dynamic> session({
  String phase = 'BAN_PICK',
  bool banInProgress = false,
  int myPickIntent = 0,
  int teammateIntent = 0,
}) =>
    {
      'localPlayerCellId': 0,
      'timer': {'phase': phase},
      'myTeam': [
        {'cellId': 0, 'championPickIntent': myPickIntent, 'championId': 0},
        {'cellId': 1, 'championPickIntent': teammateIntent, 'championId': 0},
      ],
      'bans': {'myTeamBans': [], 'theirTeamBans': []},
      'actions': [
        [
          {'id': 1, 'actorCellId': 0, 'type': 'ban', 'isInProgress': banInProgress, 'completed': false, 'championId': 0},
        ],
        [
          {'id': 2, 'actorCellId': 0, 'type': 'pick', 'isInProgress': false, 'completed': false, 'championId': 0},
        ],
      ],
    };

void main() {
  late LcuConnection lcu;
  late FakeLcu fake;
  late AutoActions auto;

  setUp(() {
    lcu = LcuConnection(); // not started
    fake = FakeLcu();
    lcu.client = fake;
    lcu.pickableIds = [10, 20, 30];
    lcu.bannableIds = [10, 20, 30];
    auto = AutoActions(lcu);
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('auto accept: accepts once per ready check, only when switched on', () async {
    lcu.resources[LcuConnection.phaseUri] = 'ReadyCheck';
    lcu.resources[LcuConnection.readyCheckUri] = {'state': 'InProgress', 'playerResponse': 'None'};
    auto.check();
    await settle();
    expect(fake.calls, isEmpty); // off

    auto.update({'autoAccept': true});
    await settle();
    auto.check();
    await settle();
    expect(fake.calls, ['POST /lol-matchmaking/v1/ready-check/accept']);
  });

  // Someone declined: back to the queue without any ready check event, then a new match.
  test('auto accept: accepts again after a declined match', () async {
    auto.update({'autoAccept': true});
    lcu.resources[LcuConnection.phaseUri] = 'ReadyCheck';
    lcu.resources[LcuConnection.readyCheckUri] = {'state': 'InProgress', 'playerResponse': 'None'};
    auto.check();
    await settle();
    // our accept went through; the stale entry stays (no Delete event)
    lcu.resources[LcuConnection.readyCheckUri] = {'state': 'InProgress', 'playerResponse': 'Accepted'};
    lcu.resources[LcuConnection.phaseUri] = 'Matchmaking';
    auto.check();
    await settle();

    lcu.resources[LcuConnection.phaseUri] = 'ReadyCheck'; // next match
    lcu.resources[LcuConnection.readyCheckUri] = {'state': 'InProgress', 'playerResponse': 'None'};
    auto.check();
    await settle();
    expect(fake.calls, [
      'POST /lol-matchmaking/v1/ready-check/accept',
      'POST /lol-matchmaking/v1/ready-check/accept',
    ]);
  });

  test('pre-hover in planning, never locks', () async {
    auto.update({'preHover': 20});
    lcu.resources[LcuConnection.champSelectUri] = session(phase: 'PLANNING');
    auto.check();
    await settle();
    auto.check();
    await settle();
    expect(fake.calls, ['PATCH /lol-champ-select/v1/session/actions/2 {championId: 20}']); // once, no completed
  });

  test('pre-hover skipped when I already chose or a teammate wants it', () async {
    auto.update({'preHover': 20});
    lcu.resources[LcuConnection.champSelectUri] = session(phase: 'PLANNING', myPickIntent: 30);
    auto.check();
    await settle();
    expect(fake.calls, isEmpty);

    final other = AutoActions(lcu)..update({'preHover': 20});
    lcu.resources[LcuConnection.champSelectUri] = session(phase: 'PLANNING', teammateIntent: 20);
    other.check();
    await settle();
    expect(fake.calls, isEmpty);
  });

  test('pre-ban hovers the ban on my turn, never confirms', () async {
    auto.update({'preBan': 10});
    lcu.resources[LcuConnection.champSelectUri] = session();
    auto.check();
    await settle();
    expect(fake.calls, isEmpty); // not my turn yet

    lcu.resources[LcuConnection.champSelectUri] = session(banInProgress: true);
    auto.check();
    await settle();
    expect(fake.calls, ['PATCH /lol-champ-select/v1/session/actions/1 {championId: 10}']);
  });

  test('pre-ban ignores the 1-entry bannable list ranked sends', () async {
    lcu.bannableIds = [99]; // as recorded in ranked
    auto.update({'preBan': 10});
    lcu.resources[LcuConnection.champSelectUri] = session(banInProgress: true);
    auto.check();
    await settle();
    expect(fake.calls, ['PATCH /lol-champ-select/v1/session/actions/1 {championId: 10}']);
  });
}
