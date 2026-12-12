import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// The paired phone, persisted so pairing survives restarts.
class PairedDevice {
  final String name; // e.g. "Pixel 8"
  final String token; // secret the phone sends on every connect
  final DateTime pairedAt;

  PairedDevice({required this.name, required this.token, required this.pairedAt});

  Map<String, dynamic> toJson() => {'name': name, 'token': token, 'pairedAt': pairedAt.toIso8601String()};

  factory PairedDevice.fromJson(Map<String, dynamic> j) => PairedDevice(
        name: j['name'] as String,
        token: j['token'] as String,
        pairedAt: DateTime.parse(j['pairedAt'] as String),
      );
}

/// Stores connector id + paired phone in %APPDATA%\lolremote\pairing.json.
/// One phone at a time: pairing a new one replaces the old.
class PairingStore {
  final String? _dirOverride; // tests use a temp folder
  late final File _file;
  late String connectorId; // stable id, lets the phone recognize this PC after an IP change
  PairedDevice? device;

  /// Identity on the internet relay (issued by the relay on first connect).
  String? relayId;
  String? relaySecret;

  PairingStore({String? dir}) : _dirOverride = dir;

  Future<void> load() async {
    final dir = Directory(_dirOverride ?? '${Platform.environment['APPDATA']}\\lolremote');
    await dir.create(recursive: true);
    _file = File('${dir.path}\\pairing.json');
    try {
      final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      connectorId = j['connectorId'] as String;
      final d = j['device'];
      device = d == null ? null : PairedDevice.fromJson(d as Map<String, dynamic>);
      final relay = j['relay'] as Map<String, dynamic>?;
      relayId = relay?['id'] as String?;
      relaySecret = relay?['secret'] as String?;
    } catch (_) {
      // First start or unreadable file: fresh identity, no phone.
      connectorId = randomToken(12);
      device = null;
      await _save();
    }
  }

  Future<PairedDevice> pair(String deviceName) async {
    device = PairedDevice(name: deviceName, token: randomToken(32), pairedAt: DateTime.now());
    await _save();
    return device!;
  }

  Future<void> unpair() async {
    device = null;
    await _save();
  }

  /// Null clears them (the relay no longer accepts them: register again).
  Future<void> setRelayCredentials(String? id, String? secret) async {
    relayId = id;
    relaySecret = secret;
    await _save();
  }

  Future<void> _save() => _file.writeAsString(jsonEncode({
        'connectorId': connectorId,
        'device': device?.toJson(),
        if (relayId != null && relaySecret != null) 'relay': {'id': relayId, 'secret': relaySecret},
      }));

  /// URL-safe random string from [bytes] random bytes.
  static String randomToken(int bytes) {
    final r = Random.secure();
    return base64Url.encode(List.generate(bytes, (_) => r.nextInt(256))).replaceAll('=', '');
  }
}
