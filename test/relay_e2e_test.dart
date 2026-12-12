import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/bridge/bridge_server.dart';
import 'package:lolremote_connector/bridge/pairing_store.dart';
import 'package:lolremote_connector/lcu/lcu_connection.dart';
import 'package:lolremote_connector/relay/relay_client.dart';

// Opt-in: talks to a real relay. Run with
//   $env:LOLREMOTE_RELAY_E2E='https://relay.lolremote.com'; flutter test test/relay_e2e_test.dart
// (or http://127.0.0.1:8080 for a local uvicorn relay with SECURE_COOKIES=false).
final relayBase = Platform.environment['LOLREMOTE_RELAY_E2E'];

/// Full flow: connector registers, phone pairs with the 6-digit code,
/// connects with the cookie, gets the state and runs a command.
void main() {
  test('phone pairs and talks to the connector through the relay', () async {
    final base = Uri.parse(relayBase!);
    final wsBase = base.replace(scheme: base.scheme == 'https' ? 'wss' : 'ws');
    final tmp = await Directory.systemTemp.createTemp('lolremote_relay_e2e');
    final store = PairingStore(dir: tmp.path);
    await store.load();
    final lcu = LcuConnection(); // not started: "no League Client"
    final relay = RelayClient(store: store, pcName: 'e2e-test', log: print, url: '${wsBase.resolve('/connector')}');
    final bridge = BridgeServer(lcu: lcu, store: store, port: 47933, udpPort: 47934, relay: relay);
    final http = HttpClient();
    try {
      await bridge.start();
      await _until(() => relay.online, 'relay online');
      expect(store.relayId, isNotNull); // registered and saved

      bridge.startPairing();
      await _until(() => relay.pairCode != null, 'pair code');
      final code = relay.pairCode!;
      expect(code, matches(RegExp(r'^\d{6}$')));

      // Phone: enter the code.
      final req = await http.postUrl(base.resolve('/api/pair'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'code': code, 'device': 'E2E Phone'}));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      expect(res.statusCode, 200, reason: body);
      final cookie = res.cookies.firstWhere((c) => c.name == 'lr_phone');
      expect(store.device?.name, 'E2E Phone');
      expect(bridge.pairingCode, isNull); // pairing finished

      // Phone: connect with the cookie.
      final ws = await WebSocket.connect('${wsBase.resolve('/phone')}', headers: {'Cookie': '${cookie.name}=${cookie.value}'});
      final it = StreamIterator(ws.map((m) => jsonDecode(m as String) as Map<String, dynamic>));
      Future<Map<String, dynamic>> next(String type) async {
        while (await it.moveNext().timeout(const Duration(seconds: 10))) {
          if (it.current['type'] == type) return it.current;
        }
        fail('socket closed waiting for $type');
      }

      expect((await next('welcome'))['name'], 'e2e-test');
      await next('state');
      await _until(() => bridge.phoneConnected && bridge.phoneVia == 'internet', 'phone connected via relay');

      // Command round trip (fails without LCU, but the result must come back).
      ws.add(jsonEncode({'type': 'cmd', 'id': 7, 'action': 'acceptMatch'}));
      final result = await next('result');
      expect(result['id'], 7);

      // Unpair on the PC: the relay drops the phone.
      await bridge.unpair();
      // Read on (the iterator pauses the socket otherwise, the close frame would never arrive).
      while (await it.moveNext().timeout(const Duration(seconds: 10))) {}
      expect(ws.closeCode, 4001);
    } finally {
      http.close(force: true);
      bridge.dispose();
      relay.dispose();
      await tmp.delete(recursive: true);
    }
  }, skip: relayBase == null ? 'set LOLREMOTE_RELAY_E2E to run' : false, timeout: const Timeout(Duration(seconds: 60)));
}

Future<void> _until(bool Function() ok, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timeout waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
