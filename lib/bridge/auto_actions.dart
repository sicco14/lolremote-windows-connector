import '../lcu/lcu_connection.dart';
import 'lcu_commands.dart';

/// Things the connector does by itself, switched on from the phone. They run here,
/// not on the phone, so they also work while the phone is locked or the web app sleeps.
///
/// - Auto accept: accepts the ready check right away.
/// - Pre-hover: hovers a champion in champ select as soon as possible. Never locks in.
/// - Pre-ban: hovers a ban when my ban turn starts. Never confirms; the client bans
///   the hovered champion when the timer runs out.
///
/// Settings live in memory only: after a connector restart everything is off again.
class AutoActions {
  final LcuConnection lcu;

  AutoActions(this.lcu);

  bool autoAccept = false;
  int preHover = 0; // champion id, 0 = off
  int preBan = 0;

  Map<String, dynamic> toJson() => {'autoAccept': autoAccept, 'preHover': preHover, 'preBan': preBan};

  /// From the phone's "setAutomation" command; missing keys stay unchanged.
  void update(Map<String, dynamic> msg) {
    if (msg['autoAccept'] is bool) autoAccept = msg['autoAccept'] as bool;
    if (msg['preHover'] is int) preHover = msg['preHover'] as int;
    if (msg['preBan'] is int) preBan = msg['preBan'] as int;
    lcu.addLog('Automation: accept=$autoAccept preHover=$preHover preBan=$preBan');
    check(); // e.g. switched on while a ready check is already showing
  }

  // Done-markers, so each automation fires once per ready check / champ select / ban turn.
  bool _accepted = false;
  bool _hovered = false;
  final Set<Object?> _bannedActions = {};
  bool _busy = false;

  /// Called on every LCU change.
  void check() {
    final r = lcu.resources;
    final ready = r[LcuConnection.readyCheckUri] as Map?;
    if (ready == null || ready['state'] != 'InProgress') _accepted = false;
    final session = r[LcuConnection.champSelectUri] as Map?;
    if (session == null) {
      _hovered = false;
      _bannedActions.clear();
    }
    if (_busy) return;
    if (autoAccept && !_accepted && ready?['state'] == 'InProgress' && ready?['playerResponse'] == 'None') {
      _run('Auto accept', () async {
        await lcu.client!.request('POST', '/lol-matchmaking/v1/ready-check/accept');
        if (LcuCommands.announceAcceptInChat) lcu.queuedChatMessage = LcuCommands.acceptChatNote;
      }, () => _accepted = true);
      return;
    }
    if (session != null) _checkChampSelect(session);
  }

  void _checkChampSelect(Map session) {
    final cell = session['localPlayerCellId'];
    final planning = session['timer']?['phase'] == 'PLANNING';
    final actions = [for (final g in (session['actions'] as List? ?? const [])) ...(g as List).cast<Map>()];
    final mine = actions.where((a) => a['actorCellId'] == cell && a['completed'] != true);

    // Champions nobody can take anymore: banned, locked, or a teammate wants them.
    final taken = <int>{
      for (final a in actions)
        if (a['completed'] == true && (a['championId'] as int? ?? 0) > 0) a['championId'] as int,
      for (final id in [...?(session['bans']?['myTeamBans'] as List?), ...?(session['bans']?['theirTeamBans'] as List?)])
        if (id is int && id > 0) id,
    };
    final teammateIntents = <int>{
      for (final p in (session['myTeam'] as List? ?? const []).cast<Map>())
        if (p['cellId'] != cell) ...[
          if ((p['championPickIntent'] as int? ?? 0) > 0) p['championPickIntent'] as int,
          if ((p['championId'] as int? ?? 0) > 0) p['championId'] as int,
        ],
    };

    // Pre-ban: my ban turn is running and nothing hovered yet.
    final ban = planning ? null : mine.where((a) => a['type'] == 'ban' && a['isInProgress'] == true).firstOrNull;
    if (preBan > 0 && ban != null && !_bannedActions.contains(ban['id']) && (ban['championId'] as int? ?? 0) == 0) {
      // Ranked sends a 1-entry bannable list: only trust a real list (same rule as PhoneBridge).
      final bannable = lcu.bannableIds;
      final ok = !taken.contains(preBan) &&
          !teammateIntents.contains(preBan) && // the client refuses those anyway
          (bannable == null || bannable.length < 10 || bannable.contains(preBan));
      if (!ok) {
        _bannedActions.add(ban['id']);
        lcu.addLog('Pre-ban skipped: champion not bannable now');
        return;
      }
      _run('Pre-ban', () => _patch(ban['id'], preBan), () => _bannedActions.add(ban['id']));
      return;
    }

    // Pre-hover: my pick isn't done and I haven't chosen anything myself yet.
    final pick = mine.where((a) => a['type'] == 'pick').firstOrNull;
    final me = (session['myTeam'] as List? ?? const []).cast<Map>().where((p) => p['cellId'] == cell).firstOrNull;
    final chosen = (pick?['championId'] as int? ?? 0) > 0 || (me?['championPickIntent'] as int? ?? 0) > 0;
    if (preHover > 0 && !_hovered && pick != null && !chosen) {
      final pickable = lcu.pickableIds;
      if (pickable == null || pickable.isEmpty) return; // lists still loading: try on the next change
      if (taken.contains(preHover) || teammateIntents.contains(preHover) || !pickable.contains(preHover)) {
        _hovered = true;
        lcu.addLog('Pre-hover skipped: champion not available');
        return;
      }
      _run('Pre-hover', () => _patch(pick['id'], preHover), () => _hovered = true);
    }
  }

  // Hover only: no "completed", so nothing gets locked or banned by us.
  Future<void> _patch(Object? actionId, int championId) =>
      lcu.client!.request('PATCH', '/lol-champ-select/v1/session/actions/$actionId', {'championId': championId});

  /// One automation at a time; [done] is set on success and on failure (no retry loops).
  Future<void> _run(String what, Future<void> Function() action, void Function() done) async {
    if (lcu.client == null) return;
    _busy = true;
    try {
      await action();
      lcu.addLog(what);
    } catch (e) {
      lcu.addLog('$what failed: $e');
    } finally {
      done();
      _busy = false;
    }
  }
}
