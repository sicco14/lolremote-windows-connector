import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../bridge/phone_bridge.dart';
import '../bridge/pairing_store.dart';
import '../lcu/debug_recorder.dart';
import '../lcu/gameflow_phase.dart';
import '../lcu/lcu_connection.dart';
import '../lcu/summoner_info.dart';
import '../relay/relay_client.dart';
import '../system/autostart.dart';
import '../tray/tray_controller.dart';
import 'pairing_dialog.dart';

class HomePage extends StatefulWidget {
  final PairingStore store;

  const HomePage({super.key, required this.store});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WindowListener {
  final _lcu = LcuConnection()..start();
  late final _relay = RelayClient(store: widget.store, pcName: Platform.localHostname, log: _lcu.addLog);
  late final _bridge = PhoneBridge(lcu: _lcu, store: widget.store, relay: _relay)..start();
  late final _tray = TrayController(onPairNewPhone: _showPairing);
  final _autostart = Autostart()..load();

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _tray.init();
    _lcu.addListener(_syncTray);
    _bridge.addListener(_syncTray);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _lcu.removeListener(_syncTray);
    _bridge.removeListener(_syncTray);
    _tray.dispose();
    _bridge.dispose();
    _relay.dispose();
    _lcu.dispose();
    _autostart.dispose();
    super.dispose();
  }

  // Tray tooltip: phone connected / client only / nothing.
  void _syncTray() {
    _tray.setStatus(_bridge.phoneConnected
        ? TrayStatus.phone
        : _lcu.status == LcuStatus.connected
            ? TrayStatus.client
            : TrayStatus.idle);
  }

  // X button: hide to tray (preventClose is on, so the app keeps running).
  @override
  void onWindowClose() => windowManager.hide();

  // Minimize does the same: off the taskbar, into the tray.
  @override
  void onWindowMinimize() => windowManager.hide();

  Future<void> _showPairing() async {
    if (_bridge.pairing) return; // dialog already open (e.g. via tray)
    _bridge.startPairing();
    // The window is only as tall as the cards; make sure the dialog fits.
    _dialogOpen = true;
    final size = await windowManager.getSize();
    if (size.height < _pairingWindowHeight) await windowManager.setSize(Size(size.width, _pairingWindowHeight));
    if (!mounted) return;
    await showDialog<void>(context: context, builder: (_) => PairingDialog(bridge: _bridge));
    _bridge.stopPairing(); // dialog closed (paired, cancelled or expired)
    _dialogOpen = false;
    _scheduleFit(); // back to content height
  }

  static const _pairingWindowHeight = 460.0;
  bool _dialogOpen = false; // no auto-fit while the pairing dialog needs the space

  // ---------- window fits its content ----------

  final _contentKey = GlobalKey();
  static const _maxWindowHeight = 900.0; // beyond that the content scrolls
  bool _fitScheduled = false;

  // Called whenever the content changes size (cards, debug log opening/closing).
  bool _onContentResized(SizeChangedLayoutNotification _) {
    _scheduleFit();
    return true;
  }

  void _scheduleFit() {
    if (_fitScheduled) return;
    _fitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _fitScheduled = false;
      if (_dialogOpen) return;
      final box = _contentKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !mounted) return;
      // Title bar + borders = outer window size minus the area Flutter draws in.
      final outer = await windowManager.getSize();
      if (!mounted) return;
      final frame = outer.height - MediaQuery.sizeOf(context).height;
      final target = (box.size.height + frame).clamp(0.0, _maxWindowHeight);
      if ((target - outer.height).abs() > 1) await windowManager.setSize(Size(outer.width, target));
    });
  }

  @override
  Widget build(BuildContext context) {
    _scheduleFit(); // status texts can change the height too
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([_lcu, _bridge, _autostart]),
        builder: (context, _) => SingleChildScrollView(
          child: NotificationListener<SizeChangedLayoutNotification>(
            onNotification: _onContentResized,
            child: SizeChangedLayoutNotifier(
              child: Padding(
                key: _contentKey,
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _ClientCard(lcu: _lcu),
                    const SizedBox(height: 12),
                    _PhoneCard(bridge: _bridge, onPair: _showPairing),
                    if (_autostart.supported) ...[
                      const SizedBox(height: 12),
                      _AutostartCard(autostart: _autostart),
                    ],
                    if (DebugRecorder.enabled) ...[
                      const SizedBox(height: 12),
                      _DebugLog(lines: _lcu.log, recorder: _lcu.recorder), // development builds only
                    ],
                    const SizedBox(height: 12),
                    // Riot developer policy: "not endorsed" notice readily visible to players.
                    Text(
                      "lolremote isn't endorsed by Riot Games and doesn't reflect the views or opinions of Riot Games "
                      'or anyone officially involved in producing or managing Riot Games properties. Riot Games, '
                      'and all associated properties are trademarks or registered trademarks of Riot Games, Inc.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 9, color: Colors.white38),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Section with title + status dot.
class _Section extends StatelessWidget {
  final String title;
  final bool ok;
  final String statusText;
  final Widget child;

  const _Section({required this.title, required this.ok, required this.statusText, required this.child});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const Spacer(),
                Icon(Icons.circle, size: 10, color: ok ? Colors.green : Colors.orange),
                const SizedBox(width: 6),
                Text(statusText, style: theme.textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class _ClientCard extends StatelessWidget {
  final LcuConnection lcu;

  const _ClientCard({required this.lcu});

  @override
  Widget build(BuildContext context) {
    final connected = lcu.status == LcuStatus.connected;
    final s = lcu.summoner;
    return _Section(
      title: 'League Client',
      ok: connected,
      statusText: connected ? 'connected' : 'not found',
      child: !connected
          ? const Text('Start League of Legends – the connector connects automatically.')
          : s == null
              ? const Text('Waiting for login …')
              : _SummonerRow(summoner: s, phase: lcu.gameflowPhase),
    );
  }
}

class _SummonerRow extends StatelessWidget {
  final SummonerInfo summoner;
  final String phase;

  const _SummonerRow({required this.summoner, required this.phase});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final details = [
      'Level ${summoner.level}',
      ?summoner.region,
      summoner.soloRank ?? 'Unranked',
    ].join(' · ');
    return Row(
      children: [
        // Profile icon from the client, or a placeholder.
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: summoner.icon != null
              ? Image.memory(summoner.icon!, width: 56, height: 56, fit: BoxFit.cover)
              : Container(width: 56, height: 56, color: Colors.white10, child: const Icon(Icons.person)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(summoner.riotId, style: theme.textTheme.titleMedium),
              Text(details, style: theme.textTheme.bodySmall),
              Text('Status: ${gameflowLabel(phase)}', style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}

class _PhoneCard extends StatelessWidget {
  final PhoneBridge bridge;
  final VoidCallback onPair;

  const _PhoneCard({required this.bridge, required this.onPair});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final device = bridge.store.device;
    // Below the card content: can phones reach this PC at all?
    final footer = <Widget>[
      const SizedBox(height: 8),
      _RelayLine(relay: bridge.relay),
    ];
    if (device == null) {
      return _Section(
        title: 'Phone',
        ok: false,
        statusText: 'not paired',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(child: Text('No phone paired yet.')),
                FilledButton.tonal(onPressed: onPair, child: const Text('Pair phone')),
              ],
            ),
            ...footer,
          ],
        ),
      );
    }
    final d = device.pairedAt;
    return _Section(
      title: 'Phone',
      ok: bridge.phoneConnected,
      statusText: bridge.phoneConnected ? 'connected' : 'offline',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.smartphone, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(device.name, style: theme.textTheme.titleMedium),
                    Text('Paired on ${d.day}.${d.month}.${d.year}', style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              TextButton(onPressed: bridge.unpair, child: const Text('Unpair')),
              const Spacer(),
              FilledButton.tonal(onPressed: onPair, child: const Text('Pair new phone')),
            ],
          ),
          ...footer,
        ],
      ),
    );
  }
}

/// "lolremote.com: online" — whether phones can reach this PC through the relay.
class _RelayLine extends StatelessWidget {
  final RelayClient relay;

  const _RelayLine({required this.relay});

  @override
  Widget build(BuildContext context) {
    final (color, text) = switch (relay.status) {
      RelayStatus.online => (Colors.green, 'lolremote.com: online'),
      RelayStatus.connecting => (Colors.orange, 'lolremote.com: connecting …'),
      RelayStatus.offline => (Colors.red, 'lolremote.com: offline, retrying …'),
    };
    return Row(
      children: [
        Icon(Icons.circle, size: 8, color: color),
        const SizedBox(width: 6),
        Text(text, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

/// "Start with Windows" switch (installed app only).
class _AutostartCard extends StatelessWidget {
  final Autostart autostart;

  const _AutostartCard({required this.autostart});

  @override
  Widget build(BuildContext context) {
    final subtitle = switch (autostart.state) {
      'disabledByUser' => 'Turned off in Task Manager. Turn it on there under Startup apps.',
      'disabledByPolicy' || 'enabledByPolicy' => 'Set by your administrator.',
      _ => 'Starts in the tray when you log in.',
    };
    return Card(
      margin: EdgeInsets.zero,
      child: SwitchListTile(
        title: const Text('Start with Windows'),
        subtitle: Text(subtitle),
        value: autostart.enabled,
        onChanged: autostart.changeable ? autostart.set : null,
      ),
    );
  }
}

/// Collapsible event log, mostly for development.
class _DebugLog extends StatelessWidget {
  final List<String> lines;
  final DebugRecorder recorder;

  const _DebugLog({required this.lines, required this.recorder});

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: recorder.sessionLog));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Log copied to clipboard')));
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        title: Text('Debug log', style: Theme.of(context).textTheme.titleSmall),
        children: [
          // Copies the whole session log, not just the lines shown below.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                TextButton.icon(
                  onPressed: () => _copy(context),
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copy log'),
                ),
                // Opens %APPDATA%\lolremote (connector.log + champ select recordings).
                TextButton.icon(
                  onPressed: () => Process.run('explorer', [recorder.folder]),
                  icon: const Icon(Icons.folder_open, size: 16),
                  label: const Text('Open folder'),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 200,
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              itemCount: lines.length,
              itemBuilder: (_, i) => SelectableText(
                lines[i],
                style: const TextStyle(fontFamily: 'Consolas', fontSize: 11),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
