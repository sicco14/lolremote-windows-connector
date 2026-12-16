import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lcu_credentials.dart';

/// One event pushed by the LCU WebSocket.
class LcuEvent {
  final String uri; // e.g. /lol-champ-select/v1/session
  final String eventType; // Create | Update | Delete
  final dynamic data;

  LcuEvent(this.uri, this.eventType, this.data);
}

/// Talks to the League Client: REST calls + live event stream.
class LcuClient {
  final LcuCredentials creds;
  final _events = StreamController<LcuEvent>.broadcast();
  late final HttpClient _http;
  WebSocket? _ws;

  LcuClient(this.creds) {
    // LCU uses a self-signed Riot cert; only trust it for localhost.
    _http = HttpClient()
      ..badCertificateCallback = (cert, host, port) => host == '127.0.0.1';
  }

  Stream<LcuEvent> get events => _events.stream;

  String get _base => 'https://127.0.0.1:${creds.port}';

  /// Topics we subscribe to on the WebSocket (WAMP 1.0 style).
  static const _topics = [
    'OnJsonApiEvent_lol-gameflow_v1_gameflow-phase', // None/Lobby/Matchmaking/ReadyCheck/ChampSelect/InProgress...
    'OnJsonApiEvent_lol-lobby_v2_lobby', // lobby (queue type, can start)
    'OnJsonApiEvent_lol-matchmaking_v1_search', // queue timer + search state
    'OnJsonApiEvent_lol-matchmaking_v1_ready-check', // match found popup
    'OnJsonApiEvent_lol-champ-select_v1_session', // full champ select state
    'OnJsonApiEvent_lol-perks_v1_pages', // rune pages
    'OnJsonApiEvent_lol-perks_v1_currentpage', // selected rune page
    // All chat conversations (friends too!): LcuConnection keeps only the champ select chat.
    'OnJsonApiEvent_lol-chat_v1_conversations',
  ];

  /// Opens the WebSocket; completes when connected. [onDone] fires when it closes.
  Future<void> connect({void Function()? onDone}) async {
    // Own HttpClient: reusing a pooled REST connection for the upgrade can 404.
    final wsHttp = HttpClient()
      ..badCertificateCallback = (cert, host, port) => host == '127.0.0.1';
    _ws = await WebSocket.connect(
      'wss://127.0.0.1:${creds.port}/',
      headers: {'Authorization': creds.authHeader},
      customClient: wsHttp,
    );
    _subscribe();
    _ws!.listen(
      (msg) {
        if (msg is! String || msg.isEmpty) return;
        final decoded = jsonDecode(msg);
        // Event frame: [8, topic, {data, eventType, uri}]
        if (decoded is List && decoded.length >= 3 && decoded[0] == 8) {
          final payload = decoded[2] as Map<String, dynamic>;
          _events.add(LcuEvent(
            payload['uri'] as String,
            payload['eventType'] as String,
            payload['data'],
          ));
        }
      },
      onDone: onDone,
      onError: (_) => onDone?.call(),
      cancelOnError: true,
    );
  }

  void _subscribe() {
    for (final t in _topics) {
      _ws?.add(jsonEncode([5, t])); // 5 = subscribe
    }
  }

  /// Subscribes again. Topics subscribed while the client was still starting can stay
  /// silent (seen with lol-matchmaking: no ready check events), so call this once logged in.
  void resubscribe() {
    for (final t in _topics) {
      _ws?.add(jsonEncode([6, t])); // 6 = unsubscribe, so events don't arrive twice
    }
    _subscribe();
  }

  /// Generic REST call; returns decoded JSON (or null for empty bodies).
  Future<dynamic> request(String method, String path, [Object? body]) async {
    final bytes = await _send(method, path, body);
    final text = utf8.decode(bytes);
    return text.isEmpty ? null : jsonDecode(text);
  }

  /// Raw bytes, e.g. for images served by the client (/lol-game-data/assets/...).
  Future<Uint8List> requestBytes(String path) => _send('GET', path);

  Future<Uint8List> _send(String method, String path, [Object? body]) async {
    final req = await _http.openUrl(method, Uri.parse('$_base$path'));
    req.headers.set('Authorization', creds.authHeader);
    req.headers.contentType = ContentType.json;
    if (body != null) req.write(jsonEncode(body));
    final res = await req.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (res.statusCode >= 400) {
      throw HttpException('$method $path -> ${res.statusCode}: ${utf8.decode(bytes, allowMalformed: true)}');
    }
    return bytes;
  }

  Future<void> close() async {
    await _ws?.close();
    _http.close(force: true);
    await _events.close();
  }
}
