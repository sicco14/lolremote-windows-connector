/// Human-readable label for an LCU gameflow phase, worded like the client's friend list.
String gameflowLabel(String phase) => switch (phase) {
      'None' => 'Online',
      'Lobby' => 'In Lobby',
      'Matchmaking' => 'In Queue',
      'CheckedIntoTournament' => 'Checked In (Clash)',
      'ReadyCheck' => 'Match Found',
      'ChampSelect' => 'In Champ Select',
      'GameStart' => 'Loading Game',
      'FailedToLaunch' => 'Game Failed to Launch',
      'InProgress' => 'In Game',
      'Reconnect' => 'Reconnect Needed',
      'WaitingForStats' || 'PreEndOfGame' || 'EndOfGame' => 'Post Game',
      'TerminatedInError' => 'Error',
      _ => phase, // unknown/new phase: show raw value
    };
