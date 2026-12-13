#namespace midnight_join_ready;

// Knows when a joining player's game has actually finished loading.
//
// The game marks a player as connected and spawned while their game can still be on the
// loading screen. Anything sent to them then (HUD windows, new HUD text, messages) piles up
// until they can confirm it, and a big map like Kowloon drops them with
// EXE_ERR_RELIABLE_CYCLED_OUT. Other plugins ask this before sending a joining player anything:
//
//     if (isdefined(level.midnight_player_loaded) && !(player [[level.midnight_player_loaded]]()))
//         continue; // still loading, try again later
//
// A player counts as loaded when:
//   - their client scripts (ui_scripts/lp_midnight) say the in-game HUD is up ("mm:loaded"), or
//   - they press a button, or look around while alive (a game that is still loading sends neither).
// There is no time limit: a player who never does either is simply left alone until they do.
// Turn off with: set midnight_join_ready 0 (everyone counts as loaded right away).
function autoexec __init__()
{
    level.midnight_player_loaded = &is_loaded;
    if (getdvarstring("midnight_join_ready") == "0")
        return;

    level thread watch_connects();
}

function is_loaded()
{
    if (getdvarstring("midnight_join_ready") == "0")
        return true;
    if (isdefined(self.pers) && isdefined(self.pers["isBot"]) && self.pers["isBot"])
        return true;
    return isdefined(self.mm_loaded) && self.mm_loaded;
}

function watch_connects()
{
    // Players already in when the scripts start (map restart) are tracked too.
    foreach (player in getplayers())
    {
        if (!isdefined(player.mm_join_time))
            player thread track();
    }
    for (;;)
    {
        level waittill("connected", player);
        if (!isdefined(player.mm_join_time))
            player thread track();
    }
}

function track()
{
    self endon("disconnect");
    self.mm_loaded = false;
    self.mm_join_time = gettime();
    self.mm_last_spawn = 0;
    self thread client_report();
    self thread spawn_watch();

    angles = undefined;
    how = undefined;
    while (!isdefined(how))
    {
        wait(0.25);
        if (isdefined(self.mm_loaded_client) && self.mm_loaded_client)
        {
            how = "client";
            break;
        }
        if (self usebuttonpressed() || self attackbuttonpressed() || self meleebuttonpressed() ||
            self adsbuttonpressed() || self jumpbuttonpressed())
        {
            how = "input";
            break;
        }

        // Spawning or a teleport turns the view without the player; only count turning
        // while alive and not right after a spawn.
        alive = isdefined(self.sessionstate) && self.sessionstate == "playing";
        if (!alive || gettime() - self.mm_last_spawn < 1500)
        {
            angles = undefined;
            continue;
        }
        now = self getplayerangles();
        if (isdefined(angles) && abs(now[0] - angles[0]) + abs(now[1] - angles[1]) > 0.5)
            how = "look";
        angles = now;
    }

    self.mm_loaded = true;
    logprint("JOIN_READY loaded player=" + self.name + " how=" + how +
        " after=" + int((gettime() - self.mm_join_time) / 1000) + "s\n");
    self notify("mm_loaded");
}

function spawn_watch()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("spawned_player");
        self.mm_last_spawn = gettime();
    }
}

function client_report()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("menuresponse", menu, response);
        if (isdefined(response) && response == "mm:loaded")
        {
            self.mm_loaded_client = true;
            return;
        }
    }
}
