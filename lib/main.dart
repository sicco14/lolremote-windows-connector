import 'package:flutter/material.dart';

import 'lcu/lcu_connection.dart';

void main() {
  runApp(const ConnectorApp());
}

class ConnectorApp extends StatelessWidget {
  const ConnectorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'lolremote connector',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFC8AA6E), brightness: Brightness.dark),
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _lcu = LcuConnection()..start();

  @override
  void dispose() {
    _lcu.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('lolremote connector')),
      body: ListenableBuilder(
        listenable: _lcu,
        builder: (context, _) {
          final connected = _lcu.status == LcuStatus.connected;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Status header
              ListTile(
                leading: Icon(Icons.circle, color: connected ? Colors.green : Colors.orange, size: 14),
                title: Text(connected ? 'League Client verbunden' : 'Suche League Client …'),
                subtitle: Text('Phase: ${_lcu.gameflowPhase}'),
              ),
              const Divider(height: 1),
              // Event log (newest first)
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.all(8),
                  itemCount: _lcu.log.length,
                  itemBuilder: (_, i) => SelectableText(
                    _lcu.log[i],
                    style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
