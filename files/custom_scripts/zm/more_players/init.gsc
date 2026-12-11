#namespace more_players;

// More than 4 players in Zombies. The player cap itself is com_maxclients in ptero_zombies.cfg
// (the start script makes the Zombies lobby respect it). This plugin fixes what the game does
// when a 5th player arrives:
//   1. The stock game ends the match as soon as there are more than 4 players. That check now
//      uses com_maxclients instead.
//   2. There are only 4 characters. Players 5 and up get the least used one instead of all
//      becoming character 0.
//   3. Maps have about 4 start points, so extra players spawn inside each other. Anyone who
//      spawns on top of another player is moved a short way onto open ground.
//   4. The engine keeps per-player stats and gum loot for 4 players only. Writing them for
//      player 5+ crashed the server (seen when player 5 took a gum). Players 1-4 keep the
//      stock behaviour; for 5+ those engine writes are skipped. Same approach as the
//      "[ZM] All-around Enhancement" mod's 8-player support.
// Turn off with: set plugin_more_players 0
function autoexec __init__()
{
    if (getdvarstring("plugin_more_players") == "0")
        return;

    level thread replace_player_cap_check();
    level thread wrap_character_setup();
    level thread watch_connects();
}

function max_players()
{
    count = getdvarint("com_maxclients");
    if (count < 4)
        count = 4;
    return count;
}

// _zm sets its own check during map init, which runs after autoexec, so wait for it.
function replace_player_cap_check()
{
    for (tries = 0; tries < 600; tries++)
    {
        if (isdefined(level.player_too_many_players_check_func))
        {
            level.player_too_many_players_check_func = &player_cap_check;
            return;
        }
        wait 0.05;
    }
}

function player_cap_check()
{
    if (getplayers().size > max_players())
    {
        println("more_players: " + getplayers().size + " players is over com_maxclients " + max_players());
    }
    // Never ends the game. The engine already refuses connections over com_maxclients.
}

function wrap_character_setup()
{
    for (tries = 0; tries < 600; tries++)
    {
        if (isdefined(level.givecustomcharacters) && !isdefined(level.more_players_wrapped))
        {
            level.more_players_original_characters = level.givecustomcharacters;
            level.givecustomcharacters = &give_characters;
            level.more_players_wrapped = 1;
            return;
        }
        wait 0.05;
    }
}

function give_characters()
{
    if (!isdefined(self.characterindex))
    {
        index = spare_character_index(self);
        if (isdefined(index))
            self.characterindex = index;
    }

    self [[ level.more_players_original_characters ]]();
}

// Undefined while one of the 4 characters is free, so the map picks as usual.
// Once all 4 are taken: the character the fewest players are using, lowest first.
function spare_character_index(newcomer)
{
    counts = array(0, 0, 0, 0);
    players = getplayers();
    for (i = 0; i < players.size; i++)
    {
        if (players[i] == newcomer || !isdefined(players[i].characterindex))
            continue;
        index = players[i].characterindex;
        if (index >= 0 && index < 4)
            counts[index]++;
    }

    best = 0;
    for (i = 0; i < 4; i++)
    {
        if (counts[i] == 0)
            return undefined;
        if (counts[i] < counts[best])
            best = i;
    }
    return best;
}

function watch_connects()
{
    for (;;)
    {
        level waittill("connected", player);
        player thread watch_spawns();
    }
}

function watch_spawns()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("spawned_player");
        self thread unstack();
        if (is_extra_slot(self))
            self thread drop_gum_loot_tracking();
    }
}

// Moves this player off anyone they spawned inside.
function unstack()
{
    self endon("disconnect");
    wait 0.1;

    if (!isalive(self) || self.sessionstate != "playing" || !blocked_at(self.origin))
        return;

    start = self.origin;
    for (ring = 1; ring <= 3; ring++)
    {
        for (step = 0; step < 8; step++)
        {
            yaw = step * 45 + ring * 20;
            spot = start + (cos(yaw) * 48 * ring, sin(yaw) * 48 * ring, 0);
            spot = getclosestpointonnavmesh(spot, 64, 16);
            if (!isdefined(spot) || abs(spot[2] - start[2]) > 40 || blocked_at(spot))
                continue;
            if (!bullettracepassed(start + (0, 0, 40), spot + (0, 0, 40), 0, self))
                continue;
            self setorigin(spot);
            return;
        }
    }
}

function blocked_at(spot)
{
    players = getplayers();
    for (i = 0; i < players.size; i++)
    {
        other = players[i];
        if (other == self || !isalive(other) || other.sessionstate != "playing")
            continue;
        if (distancesquared(other.origin, spot) < 32 * 32)
            return true;
    }
    return false;
}

function is_extra_slot(player)
{
    return (player getentitynumber()) >= 4;
}

// The gum script fills self.bgb_stats when the player spawns and, at game end, reports the
// consumable gums used through an engine call that is not safe for player 5+. Without
// entries nothing is reported; gums themselves still work.
function drop_gum_loot_tracking()
{
    self endon("disconnect");
    wait 0.5;
    self.bgb_stats = [];
}

// Stock zm_stats::increment_player_stat, minus the engine write for player 5+.
detour scripts\zm\_zm_stats::increment_player_stat(stat_name)
{
    if (isdefined(level.zm_disable_recording_stats) && level.zm_disable_recording_stats)
        return;
    if ((self getentitynumber()) >= 4)
        return;

    self incrementplayerstat(stat_name, 1);
}

// Stock zm_stats::increment_challenge_stat, minus the engine write for player 5+.
detour scripts\zm\_zm_stats::increment_challenge_stat(stat_name, amount)
{
    if (!isdefined(amount))
        amount = 1;
    if (isdefined(level.zm_disable_recording_stats) && (!level.onlinegame || level.zm_disable_recording_stats))
        return;
    if ((self getentitynumber()) >= 4)
        return;

    self addplayerstat(stat_name, amount);
}
