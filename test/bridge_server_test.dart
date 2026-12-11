import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/bridge/bridge_server.dart';
import 'package:lolremote_connector/bridge/pairing_store.dart';
import 'package:lolremote_connector/lcu/lcu_connection.dart';
import 'package:lolremote_connector/sim/champ_select_simulator.dart';

// Own ports, so tests also run while the real connector is open.
const testPort = 47923;
const testUdpPort = 47924;

/// Talks to a real BridgeServer over localhost, like the phone would.
void main() {
  late Directory tmp;
  late PairingStore store;
  late LcuConnection lcu;
  late BridgeServer bridge;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('lolremote_test');
    store = PairingStore(dir: tmp.path);
    await store.load();
    lcu = LcuConnection(); // not started: behaves like "no League Client"
    bridge = BridgeServer(lcu: lcu, store: store, sim: ChampSelectSimulator(), port: testPort, udpPort: testUdpPort);
    await bridge.start();
    expect(bridge.startError, isNull);
  });

  tearDown(() async {
    bridge.dispose();
    await tmp.delete(recursive: true);
  });

  // Opens a socket and returns it with a queue of decoded incoming messages.
  Future<(WebSocket, StreamIterator<Map<String, dynamic>>)> open() async {
    final ws = await WebSocket.connect('ws://127.0.0.1:$testPort/ws');
    final it = StreamIterator(ws.map((m) => jsonDecode(m as String) as Map<String, dynamic>));
    return (ws, it);
  }

  Future<Map<String, dynamic>> next(StreamIterator<Map<String, dynamic>> it) async {
    expect(await it.moveNext().timeout(const Duration(seconds: 5)), isTrue);
    return it.current;
  }

  test('discovery answers with id and port', () async {
    final sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final got = Completer<Datagram>();
    sock.listen((e) {
      final dg = e == RawSocketEvent.read ? sock.receive() : null;
      if (dg != null && !got.isCompleted) got.complete(dg);
    });
    sock.send(utf8.encode('lolremote-discover'), InternetAddress.loopbackIPv4, testUdpPort);
    final reply = jsonDecode(utf8.decode((await got.future.timeout(const Duration(seconds: 5))).data)) as Map;
    expect(reply['service'], 'lolremote');
    expect(reply['id'], store.connectorId);
    expect(reply['port'], testPort);
    sock.close();
  });

  test('wrong pairing code is rejected', () async {
    bridge.startPairing();
    final (ws, it) = await open();
    ws.add(jsonEncode({'type': 'pair', 'code': '0000', 'device': 'Test'})); // real codes are 1000-9999
    expect((await next(it))['type'], 'error');
    expect(store.device, isNull);
  });

  test('code is cancelled after too many wrong attempts', () async {
    bridge.startPairing();
    expect(bridge.pairingCode, hasLength(4));
    for (var i = 0; i < BridgeServer.maxPairAttempts; i++) {
      final (ws, it) = await open();
      ws.add(jsonEncode({'type': 'pair', 'code': '0000', 'device': 'Test'}));
      expect((await next(it))['type'], 'error');
    }
    expect(bridge.pairingCode, isNull);
  });

  test('pair, receive state, reconnect with token, run command', () async {
    bridge.startPairing();
    var (ws, it) = await open();
    ws.add(jsonEncode({'type': 'pair', 'code': bridge.pairingCode, 'device': 'Test Phone'}));
    final paired = await next(it);
    expect(paired['type'], 'paired');
    expect(store.device?.name, 'Test Phone');
    expect(bridge.pairingCode, isNull); // code is single-use

    final state = await next(it);
    expect(state['type'], 'state');
    expect(state['clientConnected'], isFalse);
    await ws.close();

    // Reconnect with the token, like after an app restart.
    (ws, it) = await open();
    ws.add(jsonEncode({'type': 'hello', 'token': paired['token']}));
    expect((await next(it))['type'], 'welcome');
    expect((await next(it))['type'], 'state');

    // No League Client in tests -> command fails cleanly.
    ws.add(jsonEncode({'type': 'cmd', 'id': 1, 'action': 'startQueue'}));
    final result = await next(it);
    expect(result['type'], 'result');
    expect(result['id'], 1);
    expect(result['ok'], isFalse);
    await ws.close();
  });

  test('wrong token is rejected', () async {
    await store.pair('Phone');
    final (ws, it) = await open();
    ws.add(jsonEncode({'type': 'hello', 'token': 'nope'}));
    expect((await next(it))['type'], 'error');
    expect(bridge.phoneConnected, isFalse);
  });
}
