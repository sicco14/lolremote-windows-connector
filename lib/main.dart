import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'ui/home_page.dart';

/// Passed by autostart: start in the tray without showing the window.
const _minimizedArg = '--minimized';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();

  const options = WindowOptions(
    size: Size(400, 560), // compact, phone-like panel
    minimumSize: Size(360, 420),
    center: true,
    title: 'lolremote connector',
  );
  await windowManager.waitUntilReadyToShow(options, () async {
    await windowManager.setPreventClose(true); // X hides to tray instead of quitting
    if (args.contains(_minimizedArg)) {
      await windowManager.hide();
    } else {
      await windowManager.show();
      await windowManager.focus();
    }
  });

  runApp(const ConnectorApp());
}

class ConnectorApp extends StatelessWidget {
  const ConnectorApp({super.key});

  // League-ish gold on dark blue.
  static const gold = Color(0xFFC8AA6E);
  static const background = Color(0xFF0A1428);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'lolremote connector',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: gold,
          brightness: Brightness.dark,
          surface: background,
        ),
        scaffoldBackgroundColor: background,
      ),
      home: const HomePage(),
    );
  }
}
