import '../lcu/lcu_client.dart';
import '../lcu/lcu_connection.dart';

/// A command failed with a message the phone can show.
class CommandError implements Exception {
  final String message;

  CommandError(this.message);

  @override
  String toString() => message;
}

/// Phone commands executed against the real League Client.
/// Returns optional data for the phone (e.g. recommended rune pages).
class LcuCommands {
  final LcuConnection lcu;

  LcuCommands(this.lcu);

  static const _champSelect = '/lol-champ-select/v1/session';

  /// After accepting a match from the phone, post [acceptChatNote] in the champ select chat.
  /// Off for now (user decision 2026-12-14): flip to true to enable it for everyone.
  static const announceAcceptInChat = false;
  static const acceptChatNote = 'accepted this match via lolremote.com';

  static const _maxChatLength = 200; // longer messages are cut

  // Swap kind (as named in the session) -> URL segment.
  static const _swapPaths = {
    'pickOrderSwaps': 'pick-order-swaps',
    'positionSwaps': 'position-swaps',
    'trades': 'trades',
  };

  Future<Object?> run(String action, Map<String, dynamic> msg) async {
    final c = lcu.client;
    if (c == null) throw CommandError('League Client not running');
    switch (action) {
      // lobby / queue
      case 'createLobby':
        return c.request('POST', '/lol-lobby/v2/lobby', {'queueId': msg['queueId']});
      case 'leaveLobby':
        return c.request('DELETE', '/lol-lobby/v2/lobby');
      case 'startQueue':
        return c.request('POST', '/lol-lobby/v2/lobby/matchmaking/search');
      case 'cancelQueue':
        return c.request('DELETE', '/lol-lobby/v2/lobby/matchmaking/search');
      case 'accept':
        final r = await c.request('POST', '/lol-matchmaking/v1/ready-check/accept');
        if (announceAcceptInChat) lcu.queuedChatMessage = acceptChatNote; // posted when champ select starts
        return r;
      case 'decline':
        return c.request('POST', '/lol-matchmaking/v1/ready-check/decline');

      // champ select
      case 'hover':
        final a = _myAction(allowPlanning: true);
        return c.request('PATCH', '$_champSelect/actions/${a['id']}', {'championId': msg['championId']});
      case 'lock':
        final a = _myAction(allowPlanning: false);
        final champ = a['championId'] as int? ?? 0;
        if (champ == 0) throw CommandError('Choose a champion first');
        // PATCH with completed=true is what the client itself does; /complete as fallback.
        try {
          return await c.request('PATCH', '$_champSelect/actions/${a['id']}', {'championId': champ, 'completed': true});
        } catch (_) {
          return c.request('POST', '$_champSelect/actions/${a['id']}/complete');
        }
      case 'setSpells':
        return c.request('PATCH', '$_champSelect/my-selection', {'spell1Id': msg['spell1'], 'spell2Id': msg['spell2']});
      case 'swapRequest' || 'swapAccept' || 'swapDecline' || 'swapCancel':
        final path = _swapPaths[msg['kind']];
        if (path == null) throw CommandError('Unknown swap kind');
        final verb = action.substring(4).toLowerCase(); // request | accept | decline | cancel
        // Not 'id': that key is the command's own request id.
        return c.request('POST', '$_champSelect/$path/${msg['offerId']}/$verb');

      // chat
      case 'chatSend':
        final text = (msg['text'] as String? ?? '').trim();
        if (text.isEmpty) throw CommandError('Empty message');
        if (!lcu.chatReady) throw CommandError('Chat not available yet');
        await lcu.sendChat(text.length > _maxChatLength ? text.substring(0, _maxChatLength) : text);
        return null;

      // runes
      case 'selectRunePage':
        return c.request('PUT', '/lol-perks/v1/currentpage', msg['pageId']);
      case 'recommendedRunes':
        return _recommendedRunes(c, msg['championId'] as int? ?? 0, msg['position'] as String? ?? '');
      case 'applyRunes':
        await _applyRunes(c, msg);
        return null;
    }
    throw CommandError('Unknown action: $action');
  }

  /// My current action: the one in progress, or during planning my pick (hover = declare intent).
  Map _myAction({required bool allowPlanning}) {
    final s = lcu.resources[LcuConnection.champSelectUri] as Map?;
    if (s == null) throw CommandError('Not in champ select');
    final cell = s['localPlayerCellId'];
    final actions = [for (final g in (s['actions'] as List? ?? const [])) ...(g as List).cast<Map>()];
    final mine = actions.where((a) => a['actorCellId'] == cell && a['completed'] != true);
    // During PLANNING the client already marks the bans as in progress: hovering must go
    // to the pick action (declare intent), and nothing can be locked yet.
    if (s['timer']?['phase'] == 'PLANNING') {
      final pick = allowPlanning ? mine.where((a) => a['type'] == 'pick').firstOrNull : null;
      if (pick != null) return pick;
      throw CommandError('Not your turn');
    }
    final inProgress = mine.where((a) => a['isInProgress'] == true).firstOrNull;
    if (inProgress != null) return inProgress;
    throw CommandError('Not your turn');
  }

  Future<List<Map<String, dynamic>>> _recommendedRunes(LcuClient c, int championId, String position) async {
    if (championId <= 0) throw CommandError('Choose a champion first');
    // Position must be uppercase (MIDDLE); lowercase silently returns the default page.
    final pos = position.isEmpty ? 'NONE' : position.toUpperCase();
    final recs = await c.request('GET', '/lol-perks/v1/recommended-pages/champion/$championId/position/$pos/map/11') as List;
    return [
      for (final r in recs.cast<Map>())
        {
          'primaryStyleId': r['primaryPerkStyleId'],
          'subStyleId': r['secondaryPerkStyleId'],
          'perks': [for (final p in (r['perks'] as List).cast<Map>()) p['id']],
          'position': r['position'],
        },
    ];
  }

  static const _pagePrefix = 'lolremote'; // pages we create, replaced on the next apply

  /// Writes a page and makes it current. Replaces our previous page; if no slot is free,
  /// overwrites the current page (if editable).
  Future<void> _applyRunes(LcuClient c, Map<String, dynamic> msg) async {
    final page = {
      'name': '$_pagePrefix: ${msg['name'] ?? 'Runes'}',
      'primaryStyleId': msg['primaryStyleId'],
      'subStyleId': msg['subStyleId'],
      'selectedPerkIds': msg['perks'],
      'current': true,
    };
    final pages = (await c.request('GET', '/lol-perks/v1/pages') as List).cast<Map>();
    for (final p in pages) {
      if ((p['name'] as String? ?? '').startsWith(_pagePrefix) && p['isDeletable'] == true) {
        await c.request('DELETE', '/lol-perks/v1/pages/${p['id']}');
      }
    }
    try {
      await c.request('POST', '/lol-perks/v1/pages', page);
    } catch (_) {
      final current = await c.request('GET', '/lol-perks/v1/currentpage') as Map;
      if (current['isEditable'] != true) {
        throw CommandError('No free rune page. Delete one in the client.');
      }
      await c.request('PUT', '/lol-perks/v1/pages/${current['id']}', {...page, 'id': current['id']});
    }
  }
}
