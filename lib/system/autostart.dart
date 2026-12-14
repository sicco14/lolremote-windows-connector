import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// "Start with Windows": the startup task in the MSIX package (see msix_config in
/// pubspec.yaml), switched through windows/runner/startup_task.cpp.
/// On by default; only works in the installed app, not in plain exe builds.
class Autostart extends ChangeNotifier {
  static const _channel = MethodChannel('lolremote/startup');

  /// enabled, disabled, disabledByUser (off in Task Manager), disabledByPolicy,
  /// enabledByPolicy, unsupported; null while loading.
  String? state;

  bool get supported => state != null && state != 'unsupported';
  bool get enabled => state == 'enabled' || state == 'enabledByPolicy';

  /// Windows decides: the app can't turn it back on after the user switched it off
  /// in Task Manager, nor change what a policy enforces.
  bool get changeable => state == 'enabled' || state == 'disabled';

  Future<void> load() => _call('get');

  Future<void> set(bool on) => _call('set', on);

  Future<void> _call(String method, [Object? args]) async {
    try {
      state = await _channel.invokeMethod<String>(method, args) ?? 'unsupported';
    } catch (_) {
      state = 'unsupported'; // e.g. tests, no runner channel
    }
    notifyListeners();
  }
}
