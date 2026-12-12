import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolremote_connector/bridge/pairing_store.dart';
import 'package:lolremote_connector/bridge/phone_bridge.dart';
import 'package:lolremote_connector/lcu/lcu_connection.dart';
import 'package:lolremote_connector/relay/relay_client.dart';

/// Relay without a network: records what the bridge sends, tests play the relay's part
/// by calling the handlers the bridge installed.
class FakeRelay extends RelayClient {
  FakeRelay(PairingStore store) : super(store: store, pcName: 'test', log: (_) {});

  final sent = <Map<String, dynamic>>[];
  int kicks = 0;
  bool codeRequested = false;

  @override
  void start() {}

  @override
  void requestPairCode() {
    codeRequested = true;
    pairCode = '123456';
  }

  @override
  void cancelPairCode() {
    codeRequested = false;
    pairCode = null;
  }

  @override
  void sendToPhone(Map<String, dynamic> msg) => sent.add(msg);

  @override
  void kickPhone() => kicks++;
}

void main() {
  late Directory tmp;
  late PairingStore store;
  late FakeRelay relay;
  late PhoneBridge bridge;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('lolremote_test');
    store = PairingStore(dir: tmp.path);
    await store.load();
    relay = FakeRelay(store);
    // LcuConnection not started: behaves like "no League Client".
    bridge = PhoneBridge(lcu: LcuConnection(), store: store, relay: relay)..start();
  });

  tearDown(() async {
    bridge.dispose();
    await tmp.delete(recursive: true);
  });

  test('pair requests are refused unless the pairing dialog is open', () async {
    expect(await relay.onPairRequest!('Phone'), isNull);
    expect(store.device, isNull);
  });

  test('pairing issues a token and ends pairing', () async {
    bridge.startPairing();
    expect(relay.codeRequested, isTrue);
    final token = await relay.onPairRequest!('Test Phone');
    expect(token, isNotNull);
    expect(store.device?.name, 'Test Phone');
    expect(store.device?.token, token);
    expect(bridge.pairing, isFalse); // single use
    expect(relay.codeRequested, isFalse);
  });

  test('phone with the right token gets the state and can run commands', () async {
    bridge.startPairing();
    final token = (await relay.onPairRequest!('Phone'))!;

    expect(relay.onPhoneHello!('nope'), isFalse);
    expect(relay.onPhoneHello!(token), isTrue);
    relay.onPhoneAccepted!();
    expect(bridge.phoneConnected, isTrue);
    expect(relay.sent.single['type'], 'state');
    expect(relay.sent.single['clientConnected'], isFalse);

    // No League Client in tests -> command fails cleanly, result goes back.
    relay.onFromPhone!({'type': 'cmd', 'id': 1, 'action': 'startQueue'});
    await Future<void>.delayed(Duration.zero);
    final result = relay.sent.last;
    expect(result['type'], 'result');
    expect(result['id'], 1);
    expect(result['ok'], isFalse);

    relay.onPhoneGone!();
    expect(bridge.phoneConnected, isFalse);
  });

  test('pairing a new phone kicks the old one', () async {
    bridge.startPairing();
    final old = (await relay.onPairRequest!('Old'))!;
    relay.onPhoneHello!(old);
    relay.onPhoneAccepted!();

    bridge.startPairing();
    await relay.onPairRequest!('New');
    expect(relay.kicks, 1);
    expect(bridge.phoneConnected, isFalse);
    expect(relay.onPhoneHello!(old), isFalse); // old token is dead
  });

  test('unpair kicks the phone and forgets the token', () async {
    bridge.startPairing();
    final token = (await relay.onPairRequest!('Phone'))!;
    await bridge.unpair();
    expect(relay.kicks, 1);
    expect(store.device, isNull);
    expect(relay.onPhoneHello!(token), isFalse);
  });

  test('pairing store keeps device and relay identity', () async {
    await store.pair('Phone');
    await store.setRelayCredentials('id1', 'secret1');
    final again = PairingStore(dir: tmp.path);
    await again.load();
    expect(again.device?.name, 'Phone');
    expect(again.relayId, 'id1');
    expect(again.relaySecret, 'secret1');
  });
}
