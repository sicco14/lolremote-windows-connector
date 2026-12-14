import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Connection status, shown in the tray tooltip (the icon itself never changes).
enum TrayStatus { idle, client, phone }

/// System tray icon + menu. Left click opens the window, right click shows the menu.
class TrayController with TrayListener {
  final VoidCallback onPairNewPhone;
  TrayStatus? _status;

  TrayController({required this.onPairNewPhone});

  Future<void> init() async {
    trayManager.addListener(this);
    await trayManager.setIcon('assets/tray/client.ico'); // same gold icon as the app, always
    await setStatus(TrayStatus.idle);
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: 'Open'),
      MenuItem(key: 'pair', label: 'Pair new phone'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: 'Quit'),
    ]));
  }

  /// Updates the tooltip; no-op if unchanged.
  Future<void> setStatus(TrayStatus s) async {
    if (s == _status) return;
    _status = s;
    await trayManager.setToolTip(switch (s) {
      TrayStatus.idle => 'lolremote – no League Client',
      TrayStatus.client => 'lolremote – League Client connected',
      TrayStatus.phone => 'lolremote – phone connected',
    });
  }

  static Future<void> showWindow() async {
    if (await windowManager.isMinimized()) await windowManager.restore(); // hidden via minimize
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onTrayIconMouseDown() => showWindow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    switch (menuItem.key) {
      case 'open':
        await showWindow();
      case 'pair':
        await showWindow();
        onPairNewPhone();
      case 'quit':
        await trayManager.destroy();
        await windowManager.setPreventClose(false);
        await windowManager.destroy();
        exit(0);
    }
  }

  void dispose() => trayManager.removeListener(this);
}
