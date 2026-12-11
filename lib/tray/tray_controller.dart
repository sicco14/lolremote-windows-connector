import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// What the tray icon color shows.
enum TrayStatus { idle, client, phone }

/// System tray icon + menu. Left click opens the window, right click shows the menu.
class TrayController with TrayListener {
  final VoidCallback onPairNewPhone;
  TrayStatus? _status;

  TrayController({required this.onPairNewPhone});

  Future<void> init() async {
    trayManager.addListener(this);
    await setStatus(TrayStatus.idle);
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: 'Öffnen'),
      MenuItem(key: 'pair', label: 'Neues Handy pairen'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: 'Beenden'),
    ]));
  }

  /// Swaps icon + tooltip; no-op if unchanged.
  Future<void> setStatus(TrayStatus s) async {
    if (s == _status) return;
    _status = s;
    final (icon, tip) = switch (s) {
      TrayStatus.idle => ('idle', 'lolremote – kein League Client'),
      TrayStatus.client => ('client', 'lolremote – League Client verbunden'),
      TrayStatus.phone => ('connected', 'lolremote – Handy verbunden'),
    };
    await trayManager.setIcon('assets/tray/$icon.ico');
    await trayManager.setToolTip(tip);
  }

  static Future<void> showWindow() async {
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
