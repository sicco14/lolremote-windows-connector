import 'dart:typed_data';

import 'lcu_client.dart';

/// Logged-in player, shown in the connector window.
class SummonerInfo {
  final String gameName;
  final String tagLine;
  final int level;
  final int profileIconId; // phone loads the image from CommunityDragon
  final String? region; // e.g. EUW
  final String? soloRank; // e.g. "Gold II", null if unranked
  final Uint8List? icon; // profile icon image bytes

  const SummonerInfo({
    required this.gameName,
    required this.tagLine,
    required this.level,
    required this.profileIconId,
    this.region,
    this.soloRank,
    this.icon,
  });

  String get riotId => '$gameName#$tagLine';

  /// Loads everything from the LCU. Only the summoner call is required;
  /// region, rank and icon are optional extras.
  static Future<SummonerInfo> load(LcuClient c) async {
    final me = await c.request('GET', '/lol-summoner/v1/current-summoner') as Map;

    String? region;
    try {
      region = (await c.request('GET', '/riotclient/region-locale'))['region'] as String?;
    } catch (_) {}

    String? rank;
    try {
      final stats = await c.request('GET', '/lol-ranked/v1/current-ranked-stats');
      final solo = stats['queueMap']?['RANKED_SOLO_5x5'] as Map?;
      rank = _formatRank(solo?['tier'] as String?, solo?['division'] as String?);
    } catch (_) {}

    Uint8List? icon;
    try {
      icon = await c.requestBytes('/lol-game-data/assets/v1/profile-icons/${me['profileIconId']}.jpg');
    } catch (_) {}

    return SummonerInfo(
      gameName: me['gameName'] as String? ?? me['displayName'] as String? ?? '?',
      tagLine: me['tagLine'] as String? ?? '',
      level: me['summonerLevel'] as int? ?? 0,
      profileIconId: me['profileIconId'] as int? ?? 0,
      region: region,
      soloRank: rank,
      icon: icon,
    );
  }

  // "GOLD" + "II" -> "Gold II"; apex tiers have no division ("NA").
  static String? _formatRank(String? tier, String? division) {
    if (tier == null || tier.isEmpty || tier == 'NONE') return null;
    final name = tier[0] + tier.substring(1).toLowerCase();
    return (division == null || division == 'NA') ? name : '$name $division';
  }
}
