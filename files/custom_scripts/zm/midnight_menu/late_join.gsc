#using scripts/zm/_zm;
#namespace midnight_late_join;

// Anyone can join a match late. Whoever joins while round 1 is running waits as a spectator
// and plays from round 2, on every map. Some maps never bring spectators back; this does.
// Turn off with: set midnight_late_join 0
function autoexec __init__()
{
    if (getdvarstring("midnight_late_join") == "0")
        return;

    level thread watch_rounds();
}

function watch_rounds()
{
    level endon("end_game");

    for (;;)
    {
        allow_respawns();
        level waittill("start_of_round");
        allow_respawns();

        if (!isdefined(level.round_number) || level.round_number < 2)
            continue;

        level thread bring_back_spectators();
    }
}

// Maps that switch spectator respawns off would leave late joiners watching forever.
function allow_respawns()
{
    if (isdefined(level.zombie_vars))
        level.zombie_vars["spectators_respawn"] = 1;
}

// A few seconds into the round, anyone still watching is put into the game. Players who are
// already back (the game's own respawn) are left alone.
function bring_back_spectators()
{
    level endon("end_game");
    wait 6;

    players = getplayers();
    brought = 0;
    for (index = 0; index < players.size; index++)
    {
        player = players[index];
        if (!isdefined(player) || !isdefined(player.sessionstate) || player.sessionstate != "spectator")
            continue;
        if (!isdefined(player.spectator_respawn))
            continue;
        // Still loading: spawning them now can drop them. The next round tries again.
        if (isdefined(level.midnight_player_loaded) && !(player [[level.midnight_player_loaded]]()))
            continue;

        player zm::spectator_respawn_player();
        brought++;
    }

    if (brought > 0)
        logprint("MIDNIGHT_LATE_JOIN brought " + brought + " player(s) in at round " + level.round_number + "\n");
}
