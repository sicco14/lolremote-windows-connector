import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Writes debugging data to %APPDATA%\lolremote:
/// - connector.log: every debug log line (overwritten on each start)
/// - recordings\champselect-*.jsonl: every champ select update, with names and
///   account ids removed, plus champion lists and command results.
/// Lets us fix behavior against real client data.
///
/// Development only: release builds (the Store version) write and keep nothing.
class DebugRecorder {
  /// Off in release builds.
  static const enabled = !kReleaseMode;

  static const _keepRecordings = 10; // oldest ones get deleted

  // Personal/secret fields stripped before writing.
  static const _privateKeys = {
    'chatDetails', 'puuid', 'obfuscatedPuuid', 'summonerId', 'obfuscatedSummonerId', //
    'gameName', 'tagLine', 'internalName', 'playerAlias', 'jwt', 'multiUserChatPassword',
  };

  final String? _dirOverride;
  IOSink? _log;
  IOSink? _recording;
  Future<void>? _closing; // last finished recording still flushing

  DebugRecorder({String? dir}) : _dirOverride = dir;

  String get _dir => _dirOverride ?? '${Platform.environment['APPDATA']}\\lolremote';

  void start() {
    if (!enabled) return;
    try {
      Directory('$_dir\\recordings').createSync(recursive: true);
      _log = File('$_dir\\connector.log').openWrite();
    } catch (_) {
      // Debug output is optional.
    }
  }

  // Every log line of this session, for "Copy log" (capped so it can't grow forever).
  static const _maxSessionLines = 20000;
  final List<String> _sessionLines = [];

  String get sessionLog => _sessionLines.join('\n');

  /// Folder with connector.log and the recordings.
  String get folder => _dir;

  void logLine(String line) {
    if (!enabled) return;
    _log?.writeln(line);
    _sessionLines.add(line);
    if (_sessionLines.length > _maxSessionLines) _sessionLines.removeAt(0);
  }

  /// Called for every champ select session event.
  void champSelectEvent(String eventType, Object? data) {
    if (!enabled) return;
    if (eventType == 'Delete') {
      _write({'event': 'Delete'});
      _closing = _recording?.close();
      _recording = null;
      return;
    }
    _recording ??= _openRecording();
    _write({'event': eventType, 'data': sanitize(data)});
  }

  /// Extra lines (champion lists, command results) go into the current recording.
  void note(String kind, Object? data) {
    if (_recording != null) _write({'note': kind, 'data': sanitize(data)});
  }

  void _write(Map<String, Object?> entry) =>
      _recording?.writeln(jsonEncode({'t': DateTime.now().toIso8601String(), ...entry}));

  IOSink? _openRecording() {
    try {
      final dir = Directory('$_dir\\recordings');
      final stamp = DateTime.now().toIso8601String().replaceAll(':', '-').substring(0, 19);
      final sink = File('${dir.path}\\champselect-$stamp.jsonl').openWrite();
      // Prune old recordings.
      final files = dir.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path));
      if (files.length > _keepRecordings) {
        for (final f in files.take(files.length - _keepRecordings)) {
          f.deleteSync();
        }
      }
      return sink;
    } catch (_) {
      return null;
    }
  }

  /// Deep copy without personal fields.
  static Object? sanitize(Object? v) {
    if (v is Map) {
      return {
        for (final e in v.entries)
          if (!_privateKeys.contains(e.key)) e.key: sanitize(e.value),
      };
    }
    if (v is List) return [for (final x in v) sanitize(x)];
    return v;
  }

  Future<void> close() async {
    await _closing;
    await _recording?.close();
    await _log?.close();
  }
}
