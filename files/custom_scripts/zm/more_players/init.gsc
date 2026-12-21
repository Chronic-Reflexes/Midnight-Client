#using scripts\shared\array_shared;
#using scripts\shared\clientfield_shared;
#using scripts\shared\demo_shared;
#using scripts\shared\flag_shared;
#using scripts\shared\laststand_shared;
#using scripts\shared\util_shared;
#using scripts\shared\visionset_mgr_shared;
#using scripts\zm\_zm;
#using scripts\zm\_zm_laststand;
#using scripts\zm\_zm_perks;
#using scripts\zm\_zm_pers_upgrades_functions;
#using scripts\zm\_zm_stats;
#using scripts\zm\_zm_utility;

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
//   5. Reviving: the stock revive gives the REVIVER stats, XP and a telemetry record before it
//      clears the downed marker. For a reviver in slot 5+ one of those fails and the rest of the
//      revive never runs (player is up, but the marker stays and weapons may not come back).
//      revive_success and auto_revive are stock copies that skip the reviver's stat calls for
//      slot 5+ (2026-12-12; stock source: decomp/stock, zm_common.ff).
//   6. Match start: the stock game waits, with no time limit, until EVERY expected player has
//      loaded. One slow or stuck client keeps everyone on the loading screen until it leaves.
//      zm::onallplayersready is a stock copy that stops waiting join_wait_timeout seconds
//      (default 60; 0 = stock, wait forever) after the first player is in. Whoever is still
//      loading joins late. Solo mode still follows the expected player count. While it waits it
//      logs "MORE_PLAYERS join_wait" every 15 s: connected/expected/playing and each player's state.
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

// Reviver stat calls are only safe for slots 0-3 (see 5. above).
function stats_slot(player)
{
    return isplayer(player) && (player getentitynumber()) < 4;
}

// Stock zm_laststand::revive_success; the reviver's stats, XP and telemetry are skipped for
// slot 5+ so the marker clean-up below always runs.
detour scripts\zm\_zm_laststand::revive_success(reviver, b_track_stats)
{
    if (!isdefined(b_track_stats))
        b_track_stats = 1;

    if (!isplayer(self))
    {
        self notify("player_revived", reviver);
        return;
    }

    if (isdefined(b_track_stats) && b_track_stats)
        demo::bookmark("zm_player_revived", gettime(), reviver, self);

    self notify("player_revived", reviver);
    reviver notify("player_did_a_revive", self);
    self reviveplayer();
    self zm_perks::perk_set_max_health_if_jugg("health_reboot", 1, 0);

    if (isdefined(self.pers_upgrades_awarded["perk_lose"]) && self.pers_upgrades_awarded["perk_lose"])
        self thread zm_pers_upgrades_functions::pers_upgrade_perk_lose_restore();

    tracked = stats_slot(reviver);
    if (!(isdefined(level.isresetting_grief) && level.isresetting_grief) && (isdefined(b_track_stats) && b_track_stats))
    {
        reviver.revives++;
        if (tracked)
        {
            reviver zm_stats::increment_client_stat("revives");
            reviver zm_stats::increment_player_stat("revives");
            reviver zm_laststand::xp_revive_once_per_round(self);
            self recordplayerrevivezombies(reviver);
        }
        reviver.upgrade_fx_origin = self.origin;
    }

    if (tracked && zm_utility::is_classic() && (isdefined(b_track_stats) && b_track_stats))
        zm_pers_upgrades_functions::pers_increment_revive_stat(reviver);

    if (tracked && isdefined(b_track_stats) && b_track_stats)
        reviver thread zm_laststand::check_for_sacrifice();

    self clientfield::set("zmbLastStand", 0);
    self.revivetrigger delete();
    self.revivetrigger = undefined;
    self laststand::cleanup_suicide_hud();
    self util::delay(2.0, "death", &zm_laststand::set_ignoreme, 0);
    visionset_mgr::deactivate("visionset", "zombie_last_stand", self);
    visionset_mgr::deactivate("visionset", "zombie_death", self);
    wait 0.05;
    self zm_laststand::laststand_enable_player_weapons();
}

// Stock zm_laststand::auto_revive (gums, remote revives); same reviver stat skip for slot 5+,
// so "player_revived" and the weapon hand-back always run.
detour scripts\zm\_zm_laststand::auto_revive(reviver, dont_enable_weapons)
{
    if (isdefined(self.revivetrigger))
    {
        self.revivetrigger.auto_revive = 1;

        if (self.revivetrigger.beingrevived == 1)
        {
            while (true)
            {
                if (!isdefined(self.revivetrigger) || self.revivetrigger.beingrevived == 0)
                    break;

                util::wait_network_frame();
            }
        }

        if (isdefined(self.revivetrigger))
            self.revivetrigger.auto_trigger = 0;
    }

    self reviveplayer();
    self zm_perks::perk_set_max_health_if_jugg("health_reboot", 1, 0);
    self clientfield::set("zmbLastStand", 0);
    self notify("stop_revive_trigger");

    if (isdefined(self.revivetrigger))
    {
        self.revivetrigger delete();
        self.revivetrigger = undefined;
    }

    self laststand::cleanup_suicide_hud();
    visionset_mgr::deactivate("visionset", "zombie_last_stand", self);
    visionset_mgr::deactivate("visionset", "zombie_death", self);
    self notify("clear_red_flashing_overlay");
    self allowjump(1);
    self util::delay(2.0, "death", &zm_laststand::set_ignoreme, 0);
    self.laststand = undefined;

    if (!(isdefined(level.isresetting_grief) && level.isresetting_grief))
    {
        if (isplayer(reviver))
        {
            reviver.revives++;
            if (stats_slot(reviver))
            {
                reviver zm_stats::increment_client_stat("revives");
                reviver zm_stats::increment_player_stat("revives");
                self recordplayerrevivezombies(reviver);
            }
            demo::bookmark("zm_player_revived", gettime(), reviver, self);
        }
    }

    self notify("player_revived", reviver);
    wait 0.05;

    if (!isdefined(dont_enable_weapons) || dont_enable_weapons == 0)
        self zm_laststand::laststand_enable_player_weapons();
}

// Stock zm::onallplayersready with a time limit on the wait for every expected player
// (see 6. above). Everything after the wait is unchanged, except that solo mode is decided by
// the expected player count rather than by who happened to be in when the wait ended.
detour scripts\zm\_zm::onallplayersready()
{
    timeout = gettime() + 5000;

    while (isloadingcinematicplaying() || getnumexpectedplayers() == 0 && gettime() < timeout)
        wait 0.1;

    limit = getdvarint("join_wait_timeout", 60);
    first_in = undefined;
    next_report = undefined;
    player_count_actual = 0;

    while (getnumconnectedplayers() < getnumexpectedplayers() || player_count_actual != getnumexpectedplayers())
    {
        players = getplayers();
        player_count_actual = 0;

        for (i = 0; i < players.size; i++)
        {
            players[i] freezecontrols(1);

            if (players[i].sessionstate == "playing")
                player_count_actual++;
        }

        if (player_count_actual > 0 && !isdefined(first_in))
            first_in = gettime();
        // Every 15 s of waiting, log who the game is waiting for.
        if (!isdefined(next_report))
            next_report = gettime() + 15000;
        if (gettime() >= next_report)
        {
            next_report = gettime() + 15000;
            states = "";
            for (i = 0; i < players.size; i++)
            {
                state = "none";
                if (isdefined(players[i].sessionstate))
                    state = players[i].sessionstate;
                states += " " + players[i].name + "=" + state;
            }
            logprint("MORE_PLAYERS join_wait connected=" + getnumconnectedplayers() + " expected=" +
                getnumexpectedplayers() + " playing=" + player_count_actual + " |" + states + "\n");
        }
        if (limit > 0 && isdefined(first_in) && gettime() - first_in >= limit * 1000)
        {
            logprint("MORE_PLAYERS join_wait_timeout after " + limit + "s: in=" + player_count_actual +
                " connected=" + getnumconnectedplayers() + " expected=" + getnumexpectedplayers() + "\n");
            break;
        }

        wait 0.1;
    }

    setinitialplayersconnected();
    level flag::set("all_players_connected");
    setdvar("all_players_are_connected", "1");

    if (1 == getnumconnectedplayers() && getdvarint("scr_zm_enable_bots") == 1)
    {
        level thread zm::add_bots();
        level flag::set("initial_players_connected");
    }
    else
    {
        players = getplayers();

        if (players.size == 1 && getnumexpectedplayers() <= 1)
        {
            level flag::set("solo_game");
            level.solo_lives_given = 0;

            foreach (player in players)
                player.lives = 0;

            level zm::set_default_laststand_pistol(1);
        }

        level flag::set("initial_players_connected");
        array::thread_all(getplayers(), &zm::initialblack);

        while (!aretexturesloaded())
            wait 0.05;

        if (isdefined(level.added_initial_streamer_blackscreen))
            wait(level.added_initial_streamer_blackscreen);

        thread zm::start_zombie_logic_in_x_sec(3.0);
    }

    zm::set_intermission_point();
    n_black_screen = 5.0;
    level thread zm::fade_out_intro_screen_zm(n_black_screen, 1.5, 1);
    wait(n_black_screen);
    level.n_gameplay_start_time = gettime();
    clientfield::set("game_start_time", level.n_gameplay_start_time);
}
