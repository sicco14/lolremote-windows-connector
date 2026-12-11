import 'dart:convert';
import 'dart:io';

/// Connection data for the local League Client (LCU) API.
class LcuCredentials {
  final int port;
  final String password;

  const LcuCredentials({required this.port, required this.password});

  /// Basic auth header value: user is always "riot".
  String get authHeader => 'Basic ${base64.encode(utf8.encode('riot:$password'))}';

  /// Tries the running process first (works for any install path),
  /// then falls back to the lockfile in the default install folder.
  static Future<LcuCredentials?> find() async {
    return await _fromProcess() ?? await _fromLockfile(_defaultLockfile);
  }

  static const _defaultLockfile = r'C:\Riot Games\League of Legends\lockfile';

  // Reads --app-port and --remoting-auth-token from LeagueClientUx.exe's command line.
  static Future<LcuCredentials?> _fromProcess() async {
    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        "(Get-CimInstance Win32_Process -Filter \"name='LeagueClientUx.exe'\").CommandLine",
      ]);
      final cmd = result.stdout.toString();
      final port = RegExp(r'--app-port=(\d+)').firstMatch(cmd)?.group(1);
      final token = RegExp(r'--remoting-auth-token=([\w-]+)').firstMatch(cmd)?.group(1);
      if (port == null || token == null) return null;
      return LcuCredentials(port: int.parse(port), password: token);
    } catch (_) {
      return null;
    }
  }

  // Lockfile format: name:pid:port:password:protocol
  static Future<LcuCredentials?> _fromLockfile(String path) async {
    try {
      final parts = (await File(path).readAsString()).split(':');
      if (parts.length < 5) return null;
      return LcuCredentials(port: int.parse(parts[2]), password: parts[3]);
    } catch (_) {
      return null;
    }
  }
}
