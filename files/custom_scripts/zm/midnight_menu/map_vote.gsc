#namespace midnight_map_vote;

// Map list, map change and map vote for the admin menu.
// The vote before round one is off unless: set midnight_map_vote_startup 1
// A vote at the end of every match is on unless: set midnight_map_vote_end 0
function autoexec __init__()
{
    if (getdvarstring("plugin_midnight_menu") == "0")
        return;

    level.midnight_get_enabled_maps = &enabled_maps;
    level.midnight_start_admin_vote = &start_admin_vote;
    level.midnight_request_admin_map = &request_admin_map;
    level thread startup_vote();
    level thread end_of_match_vote();
    level thread hop_arrival();
    level thread replay_hop_setup();
}

function startup_vote()
{
    wait(0.05);
    if (getdvarstring("midnight_map_vote_enabled", "1") != "1")
    {
        trace_vote("skipped", "reason=disabled");
        return;
    }

    maps = enabled_maps();
    if (maps.size < 2)
    {
        trace_vote("skipped", "reason=too_few_maps");
        return;
    }

    current_map = getdvarstring("mapname", "");
    initial_choice = 0;
    while (initial_choice < maps.size && maps[initial_choice].id != current_map)
        initial_choice++;
    if (initial_choice == maps.size)
    {
        trace_vote("skipped", "reason=current_map_unlisted");
        return;
    }

    // Players arriving from this vote should begin the selected match.
    skip_map = getdvarstring("midnight_map_vote_skip_map", "");
    if (skip_map != "")
    {
        setdvar("midnight_map_vote_skip_map", "");
        if (skip_map == current_map)
        {
            trace_vote("skipped", "reason=arrived_from_vote");
            return;
        }
    }

    if (getdvarstring("midnight_map_vote_startup") != "1")
        return;

    level.midnight_map_vote_pending = true;
    level.midnight_vote_previous_round_wait = level.initial_round_wait_func;
    level.initial_round_wait_func = &hold_first_round;
    trace_vote("waiting_for_players", "choices=" + maps.size);
    level thread run_vote(maps, initial_choice, true);
}

function trace_vote(event, detail)
{
    if (getdvarstring("midnight_trace", "0") == "1")
        logprint("MIDNIGHT_TRACE t_ms=" + gettime() + " map=" + getdvarstring("mapname", "") +
            " component=vote event=" + event + " " + detail + "\n");
}

function enabled_maps()
{
    catalog = array(
        map_choice("zm_tomb", "Origins"),
        map_choice("zm_zod", "Shadows of Evil"),
        map_choice("zm_factory", "The Giant"),
        map_choice("zm_castle", "Der Eisendrache"),
        map_choice("zm_island", "Zetsubou No Shima"),
        map_choice("zm_stalingrad", "Gorod Krovi"),
        map_choice("zm_genesis", "Revelations"),
        map_choice("zm_prototype", "Nacht der Untoten"),
        map_choice("zm_asylum", "Verruckt"),
        map_choice("zm_sumpf", "Shi No Numa"),
        map_choice("zm_theater", "Kino der Toten"),
        map_choice("zm_cosmodrome", "Ascension"),
        map_choice("zm_temple", "Shangri-La"),
        map_choice("zm_moon", "Moon"));
    installed = strtok(getdvarstring("midnight_map_vote_maps", "zm_zod"), " ");
    maps = array();
    for (index = 0; index < catalog.size; index++)
    {
        choice = catalog[index];
        // Listed in the setting, or its zone file is found in the zone folder.
        if (is_named(installed, choice.id) || fileexists("zonefiles/" + choice.id + ".ff"))
            maps[maps.size] = choice;
    }
    return add_usermaps(maps);
}

function is_named(names, id)
{
    for (index = 0; index < names.size; index++)
    {
        if (names[index] == id)
            return true;
    }
    return false;
}

// Adds every Zombies map in <game>/usermaps. Scanned on each call.
// Scripts can only read under boiii/scriptdata, so usermaps must be linked there.
function add_usermaps(maps)
{
    if (getdvarstring("midnight_map_vote_usermaps", "1") != "1" || !directoryexists("usermaps"))
        return maps;

    entries = ls("usermaps", false, true);
    if (!isdefined(entries))
        return maps;

    for (index = 0; index < entries.size; index++)
    {
        // Entries are paths; the folder name is the map name.
        parts = strtok(entries[index], "/\\");
        if (parts.size == 0)
            continue;
        id = parts[parts.size - 1];
        if (!is_map_id(id) || is_listed(maps, id) ||
            !fileexists("usermaps/" + id + "/zone/" + id + ".ff"))
            continue;
        maps[maps.size] = map_choice(id, usermap_name(id));
    }
    return maps;
}

// The name goes into sv_maprotation, so allow only safe characters.
function is_map_id(id)
{
    lower = tolower(id);
    if (lower.size < 4 || getsubstr(lower, 0, 3) != "zm_")
        return false;
    for (index = 3; index < lower.size; index++)
    {
        if (!issubstr("abcdefghijklmnopqrstuvwxyz0123456789_", lower[index]))
            return false;
    }
    return true;
}

function is_listed(maps, id)
{
    for (index = 0; index < maps.size; index++)
    {
        if (maps[index].id == id)
            return true;
    }
    return false;
}

// Title from the map's workshop.json, or the folder name without one.
// The server's start script renames that file to workshop.json.bak.
function usermap_name(id)
{
    folder = "usermaps/" + id + "/";
    files = array(folder + "zone/workshop.json", folder + "workshop.json",
        folder + "zone/workshop.json.bak", folder + "workshop.json.bak");
    for (index = 0; index < files.size; index++)
    {
        if (!fileexists(files[index]))
            continue;
        title = jsonparse(readfile(files[index]), "Title");
        if (title != "")
        {
            if (title.size > 32)
                title = getsubstr(title, 0, 32);
            return title;
        }
    }
    return id;
}

function map_choice(id, name)
{
    choice = spawnstruct();
    choice.id = id;
    choice.name = name;
    return choice;
}

function start_admin_vote()
{
    if (getdvarstring("midnight_map_vote_enabled", "1") != "1" ||
        isdefined(level.midnight_map_vote_pending) || isdefined(level.midnight_map_transition_pending) ||
        !vote_ready())
        return false;

    maps = enabled_maps();
    if (maps.size < 2)
        return false;
    current = getdvarstring("mapname", "");
    for (index = 0; index < maps.size; index++)
    {
        if (maps[index].id == current)
        {
            level.midnight_map_vote_pending = true;
            trace_vote("admin_vote_requested", "choices=" + maps.size);
            level thread run_vote(maps, index, false);
            return true;
        }
    }
    return false;
}

function request_admin_map(target)
{
    if (isdefined(level.midnight_map_vote_pending) || isdefined(level.midnight_map_transition_pending))
        return false;
    maps = enabled_maps();
    for (index = 0; index < maps.size; index++)
    {
        if (maps[index].id == target)
        {
            trace_vote("admin_map_requested", "target=" + target);
            // Same banner as the vote result, so everyone sees where they are going.
            if (target == getdvarstring("mapname", ""))
                show_winner_text(maps[index].name, "restart");
            else
                show_winner_text(maps[index].name, "admin");
            change_to_map(target);
            return true;
        }
    }
    return false;
}

function change_to_map(target)
{
    level.midnight_map_transition_pending = true;
    set_next_map(target);
    trace_vote("map_change_requested", "target=" + target);
    level notify("end_game");
}

// The server loads whatever the rotation holds when the match ends.
function set_next_map(target)
{
    current = getdvarstring("mapname", "");
    bridge = getdvarstring("midnight_map_hop_map", "zm_zod");
    destination = target;

    // Going straight from one custom map to another leaves the client with no HUD or crashes it.
    // Go through a stock map first. Turn off with: set midnight_map_hop 0
    // A few maps also need the stop to replay themselves (midnight_map_hop_replay).
    changing = target != current || needs_replay_hop(current);
    if (getdvarstring("midnight_map_hop", "1") == "1" && changing && bridge != current && bridge != target &&
        is_custom_map(current) && is_custom_map(target) && fileexists("zonefiles/" + bridge + ".ff"))
    {
        setdvar("midnight_map_hop_target", target);
        destination = bridge;
        trace_vote("map_hop", "from=" + current + " via=" + bridge + " to=" + target);
    }

    rotation = "gametype zclassic map " + destination;
    setdvar("sv_maprotation", rotation);
    setdvar("sv_maprotationcurrent", rotation);
    setdvar("midnight_map_vote_skip_map", destination);
}

// Maps that must load the stop map before they can be played again. Space separated.
function needs_replay_hop(id)
{
    list = getdvarstring("midnight_map_hop_replay", "zm_verrukt_remastered zm_evkla_vk");
    return issubstr(" " + tolower(list) + " ", " " + tolower(id) + " ");
}

// On such a map the next map is the stop from the start, so even a match that ends with no
// vote (or no one voting) goes through it. A later vote or admin change replaces this.
function replay_hop_setup()
{
    current = getdvarstring("mapname", "");
    if (!needs_replay_hop(current))
        return;
    // Let the start vote read where the players came from first.
    wait 1;
    if (isdefined(level.midnight_map_transition_pending))
        return;
    set_next_map(current);
}

function is_custom_map(id)
{
    return is_map_id(id) && fileexists("usermaps/" + id + "/zone/" + id + ".ff");
}

// Runs on the stock map used as a stop. Once players are in, carry on to the real destination.
function hop_arrival()
{
    target = getdvarstring("midnight_map_hop_target", "");
    if (target == "")
        return;
    setdvar("midnight_map_hop_target", "");
    if (getdvarstring("mapname", "") == target)
        return;

    level endon("end_game");
    // Players who stay connected load the stop map and are sent on again. Leaving before
    // they are in left them stuck on the loading screen until they reconnected, so wait
    // until everyone is in the game and nobody new has arrived for 3 seconds (at most 40).
    // set midnight_map_hop_wait_player 0 to leave at once instead.
    wait 0.05;
    if (getdvarstring("midnight_map_hop_wait_player", "1") != "0")
    {
        for (waited = 0; waited < 40 && getplayers().size == 0; waited++)
            wait 1;

        known = getplayers().size;
        quiet = 0;
        for (waited = 0; waited < 40 && quiet < 3; waited++)
        {
            wait 1;
            players = getplayers();
            all_in = true;
            for (index = 0; index < players.size; index++)
            {
                if (!isdefined(players[index].sessionstate) ||
                    (players[index].sessionstate != "playing" && players[index].sessionstate != "spectator"))
                    all_in = false;
            }
            if (players.size != known)
            {
                known = players.size;
                quiet = 0;
            }
            else if (all_in)
                quiet++;
            else
                quiet = 0;
        }
        trace_vote("map_hop_players_in", "players=" + getplayers().size + " waited=" + waited);
    }
    delay = int(getdvarstring("midnight_map_hop_delay", "0"));
    if (delay > 0)
        wait delay;

    level.midnight_map_transition_pending = true;
    set_next_map(target);
    trace_vote("map_hop_continue", "target=" + target);
    // Skip the game over screen and intermission, which take about 20 seconds.
    // set midnight_map_hop_fast 0 to use the normal end of match instead.
    if (getdvarstring("midnight_map_hop_fast", "1") == "1")
    {
        exitlevel(false);
        return;
    }
    level notify("end_game");
}

function end_vote_seconds()
{
    seconds = int(getdvarstring("midnight_map_vote_end_seconds", "30"));
    if (seconds < 5)
        seconds = 5;
    return seconds;
}

// Keeps the game's intermission at least a few seconds longer than the vote.
function stretch_intermission_now()
{
    if (getdvarstring("midnight_map_vote_enabled", "1") != "1" ||
        getdvarstring("midnight_map_vote_end", "1") != "1")
        return;
    if (!isdefined(level.zombie_vars))
        return;
    wanted = end_vote_seconds() + 3;
    if (!isdefined(level.zombie_vars["zombie_intermission_time"]) ||
        level.zombie_vars["zombie_intermission_time"] < wanted)
        level.zombie_vars["zombie_intermission_time"] = wanted;
}

// Marks the match as live once a real player has been playing for a few seconds.
function watch_match_live()
{
    for (;;)
    {
        if (vote_ready() && has_spawned_player(getplayers()))
        {
            wait 5;
            if (has_spawned_player(getplayers()))
            {
                level.midnight_match_live_time = gettime();
                trace_vote("match_live", "");
                return;
            }
        }
        wait 0.25;
    }
}

function stretch_intermission()
{
    level endon("end_game");
    // Map scripts set their own value while loading, so wait for the game to be running.
    wait 10;
    stretch_intermission_now();
}

// Vote shown while the game over screen is up. "Replay" (the current map) is always the first
// choice, then every other detected map. The leading
// map is written to the rotation as votes come in, so the result holds even if the server
// reloads before the timer ends. No votes or a tie: stay on this map.
function end_of_match_vote()
{
    // The game over screen ends the match after zombie_intermission_time, so the vote can
    // only last as long as that. Raise it to fit the vote, now and again when the match ends.
    level thread stretch_intermission();
    level thread watch_match_live();
    // An end_game notify can arrive while players are still loading in on a fresh map (some
    // maps end the match with nobody spawned yet). That is not a finished match, so no vote.
    for (;;)
    {
        level waittill("end_game");
        if (isdefined(level.midnight_map_transition_pending) || isdefined(level.midnight_match_live_time))
            break;
        trace_vote("end_vote_skipped", "reason=end_game_before_match_live");
    }
    stretch_intermission_now();
    if (getdvarstring("midnight_map_vote_enabled", "1") != "1" ||
        getdvarstring("midnight_map_vote_end", "1") != "1")
        return;
    // An admin or an earlier vote already chose the next map.
    if (isdefined(level.midnight_map_transition_pending))
        return;

    // Replay (the current map) is always the first choice, then every other map.
    detected = enabled_maps();
    current_map = getdvarstring("mapname", "");
    current_name = current_map;
    others = array();
    for (index = 0; index < detected.size; index++)
    {
        if (detected[index].id == current_map)
            current_name = detected[index].name;
        else
            others[others.size] = detected[index];
    }
    maps = array(map_choice(current_map, "Replay  (" + current_name + ")"));
    for (index = 0; index < others.size; index++)
        maps[maps.size] = others[index];
    initial_choice = 0;
    if (maps.size < 2)
    {
        trace_vote("end_vote_skipped", "reason=too_few_maps");
        return;
    }

    seconds = end_vote_seconds();
    level.midnight_map_vote_pending = true;
    level.midnight_vote_title = "NEXT MAP";
    trace_vote("end_vote_opened", "choices=" + maps.size + " seconds=" + seconds);

    deadline = gettime() + seconds * 1000;
    leader = initial_choice;
    everyone_voted = false;
    while (gettime() < deadline)
    {
        players = getplayers();
        seconds_left = int((deadline - gettime() + 999) / 1000);
        for (index = 0; index < players.size; index++)
        {
            player = players[index];
            if (!player can_vote())
                continue;
            // The game over screen freezes controls and opens its own menu.
            player freezecontrols(false);
            if (!isdefined(player.midnight_vote_hud))
            {
                player closeingamemenu();
                player create_ballot(maps, initial_choice, false);
            }
            player read_ballot(maps);
        }

        counts = count_votes(players, maps.size);
        for (index = 0; index < players.size; index++)
        {
            if (isdefined(players[index].midnight_vote_hud))
            {
                players[index] update_ballot(maps, counts, seconds_left);
                players[index] client_ballot_tick(maps, counts, seconds_left);
            }
        }

        winner = winning_choice(counts, initial_choice);
        if (winner != leader)
        {
            leader = winner;
            set_next_map(maps[winner].id);
        }
        // Everyone has voted: no need to wait for the timer.
        if (all_voted(players))
        {
            everyone_voted = true;
            break;
        }
        wait(0.05);
    }

    players = getplayers();
    counts = count_votes(players, maps.size);
    for (index = 0; index < players.size; index++)
        players[index] destroy_ballot();

    winner = winning_choice(counts, initial_choice);
    result = "MIDNIGHT_VOTE end result map=" + maps[winner].id;
    for (index = 0; index < maps.size; index++)
        result += " " + maps[index].id + "=" + counts[index];
    logprint(result + "\n");
    if (winner != initial_choice)
    {
        set_next_map(maps[winner].id);
        show_winner_text(maps[winner].name);
    }
    level.midnight_map_vote_pending = undefined;

    // The game over screen would otherwise run out its own timer first. Leave for the next
    // map now (the same call the game makes at the end of the intermission).
    if (everyone_voted)
    {
        trace_vote("end_vote_everyone_voted", "target=" + maps[winner].id);
        wait(1.5);
        level notify("stop_intermission");
        exitlevel(false);
    }
}

// True when at least one player can vote and every one of them has cast a vote.
function all_voted(players)
{
    voters = 0;
    for (index = 0; index < players.size; index++)
    {
        if (!(players[index] can_vote()))
            continue;
        voters++;
        ballot = players[index].midnight_vote_hud;
        if (!isdefined(ballot) || !isdefined(ballot.vote))
            return false;
    }
    return voters > 0;
}

// Shown near the top of the screen in its own box, well above the GAME OVER text.
// kind: "admin" for a map change made by an admin ("Map change: <map>"),
// "restart" for the same map again ("Map Restarting..."), unset for the vote result.
function show_winner_text(name, kind)
{
    text = "Next map: " + name;
    command = "WIN|";
    if (isdefined(kind) && kind == "admin")
    {
        text = "Map change: " + name;
        command = "MC|";
    }
    else if (isdefined(kind) && kind == "restart")
    {
        text = "Map Restarting...";
        command = "MR|";
    }
    everyone = true;
    players = getplayers();
    for (index = 0; index < players.size; index++)
    {
        if (client_vote_map() && isdefined(players[index].midnight_vote_client))
            players[index] iprintln("^0MM|VT|" + command + clean_vote_text(name));
        else
            everyone = false;
    }
    // Players with the client scripts see it drawn there; draw it here for the rest.
    if (client_vote_map() && everyone && players.size > 0)
        return;

    width = int(text.size * 8 * ui_scale()) + 36;
    top = 28;

    box = winner_element(0, top, 20);
    box.aligny = "top";
    box setshader("white", width, 34);
    box.color = (0.035, 0.052, 0.086);
    box.alpha = 0.94;

    edge = winner_element(0, top, 21);
    edge.aligny = "top";
    edge setshader("white", width, 2);
    edge.color = (0.43, 0.8, 1);
    edge.alpha = 1;

    label = winner_element(0, top + 18, 22);
    label.font = ui_font();
    label.fontscale = 1.4 * ui_scale();
    label.color = (1, 1, 1);
    label.alpha = 1;
    label settext(text);
}

function winner_element(x, y, sort)
{
    elem = newhudelem();
    elem.alignx = "center";
    elem.aligny = "middle";
    elem.horzalign = "center";
    elem.vertalign = "top";
    elem.x = x;
    elem.y = y;
    elem.sort = sort;
    elem.archived = true;
    elem.foreground = true;
    elem.hidewheninmenu = false;
    return elem;
}

function hold_first_round()
{
    level endon("end_game");
    if (isdefined(level.midnight_vote_previous_round_wait))
        [[level.midnight_vote_previous_round_wait]]();

    deadline = gettime() + 45000;
    while (isdefined(level.midnight_map_vote_pending) && gettime() < deadline)
        wait(0.05);

    // Let round one run if the vote never finishes.
    if (isdefined(level.midnight_map_vote_pending))
        trace_vote("round_wait_expired", "");
    level.midnight_map_vote_pending = undefined;
}

function run_vote(maps, initial_choice, lobby)
{
    level endon("end_game");
    level endon("game_ended");

    deadline = undefined;
    ready_deadline = gettime() + 45000;
    while (isdefined(level.midnight_map_vote_pending) &&
           getdvarstring("midnight_map_vote_enabled", "1") == "1")
    {
        players = getplayers();
        if (!isdefined(deadline))
        {
            if (!vote_ready() || !has_spawned_player(players))
            {
                if (gettime() >= ready_deadline)
                {
                    trace_vote("cancelled", "reason=no_spawned_player");
                    level.midnight_map_vote_pending = undefined;
                    break;
                }
                wait(0.05);
                continue;
            }
            deadline = gettime() + 20000;
            trace_vote("opened", "players=" + players.size + " lobby=" + lobby);
            logprint("MIDNIGHT_VOTE open map=" + maps[initial_choice].id + "\n");
        }
        if (gettime() >= deadline)
            break;

        seconds_left = int((deadline - gettime() + 999) / 1000);
        for (index = 0; index < players.size; index++)
        {
            player = players[index];
            if (!player can_vote())
                continue;
            if (!isdefined(player.midnight_vote_hud))
                player create_ballot(maps, initial_choice, lobby);
            player read_ballot(maps);
        }

        counts = count_votes(players, maps.size);
        for (index = 0; index < players.size; index++)
        {
            player = players[index];
            if (isdefined(player.midnight_vote_hud))
            {
                player update_ballot(maps, counts, seconds_left);
                player client_ballot_tick(maps, counts, seconds_left);
            }
        }
        // Everyone has voted: no need to wait for the timer.
        if (all_voted(players))
        {
            trace_vote("everyone_voted", "");
            break;
        }
        wait(0.05);
    }

    players = getplayers();
    counts = count_votes(players, maps.size);
    trace_vote("ballot_cleanup_begin", "players=" + players.size);
    for (index = 0; index < players.size; index++)
        players[index] destroy_ballot();
    trace_vote("ballot_cleanup_end", "");

    if (isdefined(level.midnight_map_vote_pending) &&
        getdvarstring("midnight_map_vote_enabled", "1") == "1")
    {
        winner = winning_choice(counts, initial_choice);
        trace_vote("winner", "target=" + maps[winner].id + " players=" + players.size);
        result = "MIDNIGHT_VOTE result map=" + maps[winner].id;
        for (index = 0; index < maps.size; index++)
            result += " " + maps[index].id + "=" + counts[index];
        logprint(result + "\n");
        if (winner != initial_choice && players.size > 0)
        {
            iprintlnbold("Map vote winner: " + maps[winner].name);
            change_to_map(maps[winner].id);
            return;
        }
    }
    level.midnight_map_vote_pending = undefined;
}

function vote_ready()
{
    return isdefined(level.passed_introscreen) && level.passed_introscreen &&
        isdefined(level.n_gameplay_start_time) && isdefined(level.uiparent);
}

function has_spawned_player(players)
{
    for (index = 0; index < players.size; index++)
    {
        player = players[index];
        if (player can_vote() && player.sessionstate == "playing")
            return true;
    }
    return false;
}

function can_vote()
{
    return isdefined(self.sessionstate) && !(isdefined(self.pers["isBot"]) && self.pers["isBot"]);
}

function count_votes(players, map_count)
{
    counts = array();
    for (index = 0; index < map_count; index++)
        counts[index] = 0;
    for (index = 0; index < players.size; index++)
    {
        ballot = players[index].midnight_vote_hud;
        if (isdefined(ballot) && isdefined(ballot.vote))
            counts[ballot.vote]++;
    }
    return counts;
}

function winning_choice(counts, initial_choice)
{
    winner = initial_choice;
    high_count = 0;
    for (index = 0; index < counts.size; index++)
    {
        if (counts[index] > high_count)
        {
            winner = index;
            high_count = counts[index];
        }
        else if (counts[index] == high_count)
            winner = initial_choice;
    }
    return winner;
}

function create_ballot(maps, initial_choice, lobby)
{
    accent = (0.43, 0.80, 1);
    ballot = spawnstruct();
    ballot.cursor = initial_choice;
    ballot.lobby = lobby;
    ballot.show_info = false;
    ballot.previous_melee = self meleebuttonpressed() ||
        (isdefined(level.midnight_vote_title) && self attackbuttonpressed());
    ballot.previous_use = self usebuttonpressed();
    row_count = maps.size;
    if (lobby || row_count > 6)
        row_count = 6;
    footer_y = 108 + row_count * 21;
    panel_height = footer_y - 14;
    if (lobby)
        panel_height += 14;
    ballot.background = self vote_bar(-118, 44, 236, panel_height, (0.035, 0.052, 0.086), 0.94, 10);
    ballot.border = self vote_bar(-118, 44, 236, 2, accent, 1, 11);
    ballot.highlight = self vote_bar(-112, 96, 224, 19, (0.13, 0.28, 0.43), 0.96, 11);
    logprint("MIDNIGHT_VOTE ui map=" + getdvarstring("mapname") + " scale=" + ui_scale() + " font=" + ui_font() + "\n");
    ballot.title = self vote_text(-106, 52, 1.35, accent);
    ballot.subtitle = self vote_text(-106, 73, 0.96, (0.70, 0.79, 0.89));
    ballot.timer = self vote_text(69, 73, 1, accent);
    ballot.rows = array();
    ballot.totals = array();
    for (index = 0; index < row_count; index++)
    {
        ballot.rows[index] = self vote_text(-103, 98 + index * 21, 1.10, (1, 1, 1));
        ballot.totals[index] = self vote_text(86, 98 + index * 21, 1.10, accent);
    }
    ballot.footer = self vote_text(-106, footer_y, 0.96, (0.74, 0.82, 0.91));
    status_y = footer_y + 14;
    if (lobby)
    {
        ballot.info_hint = self vote_text(-106, status_y, 0.96, accent);
        ballot.info_hint settext("Aim + Use  /  Server info");
        status_y += 14;
    }
    ballot.status = self vote_text(-106, status_y, 0.96, (0.55, 0.91, 0.64));
    self.midnight_vote_hud = ballot;
    self show_map_ballot(maps);
    if (client_vote_map())
        self iprintln("^0MM|VT|HELLO");
    trace_vote("ballot_created", "");
}

function show_map_ballot(maps)
{
    ballot = self.midnight_vote_hud;
    ballot.show_info = false;
    ballot.start = undefined;
    ballot.highlight.alpha = 0.96;
    if (ballot.lobby)
    {
        ballot.title settext("MIDNIGHT GAMING");
        ballot.info_hint.alpha = 1;
    }
    else if (isdefined(level.midnight_vote_title))
        ballot.title settext(level.midnight_vote_title);
    else
        ballot.title settext("CHOOSE A MAP");

    if (isdefined(level.midnight_vote_title))
        ballot.footer settext("Click Next  /  Aim + Click Back  /  F Vote");
    else if (maps.size > ballot.rows.size)
        ballot.footer settext("Melee Next  /  Aim + Melee Back  /  Use Vote");
    else
        ballot.footer settext("Melee  Browse   /   Use  Vote");
    ballot.status.alpha = 0;
    if (isdefined(ballot.vote))
        ballot.status.alpha = 1;
}

function show_server_info(maps)
{
    ballot = self.midnight_vote_hud;
    ballot.show_info = true;
    ballot.title settext("MIDNIGHT GAMING");
    ballot.subtitle settext("SERVER INFO");
    ballot.highlight.alpha = 0;
    ballot.info_hint.alpha = 0;
    ballot.status.alpha = 0;
    slots = getdvarstring("com_maxclients", "4");
    lines = array("Mode: Classic Zombies", "Capacity: " + slots + " players", "Map pool: " + maps.size + " maps",
        "Vote to choose the next map", "No votes or a tie: stay here", "Admins: Aim + Melee after the vote");
    for (index = 0; index < ballot.rows.size; index++)
    {
        ballot.rows[index] settext(lines[index]);
        ballot.rows[index].alpha = 1;
        ballot.totals[index].alpha = 0;
    }
    ballot.footer settext("Use  /  Return to map vote");
    trace_vote("server_info_opened", "");
}

function read_ballot(maps)
{
    ballot = self.midnight_vote_hud;
    melee = self meleebuttonpressed();
    if (isdefined(level.midnight_vote_title))
        melee = melee || self attackbuttonpressed();
    use = self usebuttonpressed();
    if (ballot.show_info)
    {
        if (use && !ballot.previous_use)
            self show_map_ballot(maps);
    }
    else if (ballot.lobby && use && !ballot.previous_use && self adsbuttonpressed())
        self show_server_info(maps);
    else if (melee && !ballot.previous_melee)
    {
        direction = 1;
        if (self adsbuttonpressed())
            direction = -1;
        ballot.cursor = (ballot.cursor + direction + maps.size) % maps.size;
    }
    else if (use && !ballot.previous_use)
    {
        ballot.vote = ballot.cursor;
        trace_vote("ballot_cast", "target=" + maps[ballot.vote].id);
        ballot.status.alpha = 1;
        ballot.status settext("Your vote  /  " + maps[ballot.vote].name);
    }
    ballot.previous_melee = melee;
    ballot.previous_use = use;
}

function update_ballot(maps, counts, seconds_left)
{
    ballot = self.midnight_vote_hud;
    if (!isdefined(ballot.last_seconds) || ballot.last_seconds != seconds_left)
    {
        // A clock instead of new text each second (see headquarters/roguelike.gsc).
        if (seconds_left > 0)
            ballot.timer settimer(seconds_left);
        else
            ballot.timer settext("0:00");
        ballot.last_seconds = seconds_left;
    }
    if (ballot.show_info)
        return;

    row_count = ballot.rows.size;
    active_row = ballot.cursor % row_count;
    start = ballot.cursor - active_row;
    ballot.highlight.y = 96 + active_row * 21;
    change_page = !isdefined(ballot.start) || ballot.start != start;
    if (change_page)
    {
        ballot.start = start;
        ballot.last_counts = array();
        subtitle = "CLASSIC ZOMBIES";
        if (ballot.lobby)
            subtitle = "MAP VOTE";
        if (maps.size > row_count)
            subtitle += "  /  " + (1 + int(start / row_count)) + " OF " + (1 + int((maps.size - 1) / row_count));
        ballot.subtitle settext(subtitle);
    }
    for (row = 0; row < row_count; row++)
    {
        index = start + row;
        if (change_page)
        {
            if (index >= maps.size)
            {
                ballot.rows[row].alpha = 0;
                ballot.totals[row].alpha = 0;
            }
            else
            {
                ballot.rows[row] settext(maps[index].name);
                ballot.rows[row].alpha = 1;
                ballot.totals[row].alpha = 1;
            }
        }
        if (index < maps.size && (!isdefined(ballot.last_counts[row]) || ballot.last_counts[row] != counts[index]))
        {
            ballot.totals[row] setvalue(counts[index]);
            ballot.last_counts[row] = counts[index];
        }
    }
}

function destroy_ballot()
{
    if (!isdefined(self.midnight_vote_hud))
        return;

    ballot = self.midnight_vote_hud;
    self.midnight_vote_hud = undefined;
    if (client_vote_map() && isdefined(self.midnight_vote_client))
        self iprintln("^0MM|VT|END");
    for (index = 0; index < ballot.rows.size; index++)
    {
        ballot.rows[index] destroy();
        ballot.totals[index] destroy();
    }
    ballot.status destroy();
    if (isdefined(ballot.info_hint))
        ballot.info_hint destroy();
    ballot.footer destroy();
    ballot.timer destroy();
    ballot.subtitle destroy();
    ballot.title destroy();
    ballot.highlight destroy();
    ballot.border destroy();
    ballot.background destroy();
}

// Some maps ship their own font, which draws wider than the normal one. Text is made
// smaller there. Change it with: set midnight_ui_scale_supermario 0.8
function ui_scale()
{
    if (tolower(getdvarstring("mapname")) == "zm_supermario64")
    {
        // The vote screen is drawn far bigger than the menu on this map, so it has its own
        // number: set midnight_ui_scale_supermario_vote 0.25
        scale = getdvarfloat("midnight_ui_scale_supermario_vote", 0.25);
        if (scale < 0.05)
            scale = 0.05;
        if (scale > 1)
            scale = 1;
        return scale;
    }
    return 1;
}

// Super Mario 64 swaps the "default" font for a huge one that ignores small sizes, so the
// vote screen uses another font there. Try: set midnight_vote_font_supermario objective
// (small, objective, big, default)
function ui_font()
{
    if (tolower(getdvarstring("mapname")) == "zm_supermario64")
        return getdvarstring("midnight_vote_font_supermario", "small");
    return "default";
}

// On these maps the vote is drawn by the client script, because the map's font cannot be
// made smaller from here. Space separated: set midnight_vote_client_maps "zm_supermario64"
function client_vote_map()
{
    list = getdvarstring("midnight_vote_client_maps", "zm_supermario64");
    return issubstr(" " + tolower(list) + " ", " " + tolower(getdvarstring("mapname")) + " ");
}

function clean_vote_text(text)
{
    text = "" + text;
    out = "";
    for (index = 0; index < text.size && out.size < 40; index++)
    {
        letter = text[index];
        if (letter == "~" || letter == "|" || letter == "^")
            out += " ";
        else
            out += letter;
    }
    return out;
}

// Hides the server's own ballot and sends the client what to draw.
function client_ballot_tick(maps, counts, seconds_left)
{
    if (!client_vote_map() || !isdefined(self.midnight_vote_client))
        return;
    ballot = self.midnight_vote_hud;

    ballot.background.alpha = 0;
    ballot.border.alpha = 0;
    ballot.highlight.alpha = 0;
    ballot.title.alpha = 0;
    ballot.subtitle.alpha = 0;
    ballot.timer.alpha = 0;
    ballot.footer.alpha = 0;
    ballot.status.alpha = 0;
    if (isdefined(ballot.info_hint))
        ballot.info_hint.alpha = 0;
    for (index = 0; index < ballot.rows.size; index++)
    {
        ballot.rows[index].alpha = 0;
        ballot.totals[index].alpha = 0;
    }

    row_count = ballot.rows.size;
    active_row = ballot.cursor % row_count;
    start = ballot.cursor - active_row;

    title = "CHOOSE A MAP";
    if (ballot.lobby || ballot.show_info)
        title = "MIDNIGHT GAMING";
    else if (isdefined(level.midnight_vote_title))
        title = level.midnight_vote_title;

    subtitle = "CLASSIC ZOMBIES";
    if (ballot.lobby)
        subtitle = "MAP VOTE";
    if (maps.size > row_count)
        subtitle += "  /  " + (1 + int(start / row_count)) + " OF " + (1 + int((maps.size - 1) / row_count));
    footer = "Melee  Browse   /   Use  Vote";
    if (isdefined(level.midnight_vote_title))
        footer = "Click Next  /  Aim + Click Back  /  F Vote";
    else if (maps.size > row_count)
        footer = "Melee Next  /  Aim + Melee Back  /  Use Vote";
    hint = "";
    if (ballot.lobby)
        hint = "Aim + Use  /  Server info";
    rows = "";
    cursor = active_row;
    if (ballot.show_info)
    {
        subtitle = "SERVER INFO";
        footer = "Use  /  Return to map vote";
        hint = "";
        cursor = -1;
        slots = getdvarstring("com_maxclients", "4");
        lines = array("Mode: Classic Zombies", "Capacity: " + slots + " players", "Map pool: " + maps.size + " maps",
            "Vote to choose the next map", "No votes or a tie: stay here", "Admins: F9 after the vote");
        for (row = 0; row < row_count && row < lines.size; row++)
            rows += "~R|" + clean_vote_text(lines[row]) + "|";
    }
    else
    {
        for (row = 0; row < row_count; row++)
        {
            index = start + row;
            if (index >= maps.size)
                break;
            rows += "~R|" + clean_vote_text(maps[index].name) + "|" + counts[index];
        }
    }
    status = "";
    if (isdefined(ballot.vote) && !ballot.show_info)
        status = "Your vote  /  " + clean_vote_text(maps[ballot.vote].name);

    body = clean_vote_text(title) + "~" + clean_vote_text(subtitle) + "~" + cursor + "~" + clean_vote_text(footer) +
        "~" + clean_vote_text(status) + "~" + clean_vote_text(hint) + rows;

    if (!isdefined(ballot.client_body) || ballot.client_body != body)
    {
        ballot.client_body = body;
        self vote_send(body);
    }
    if (!isdefined(ballot.client_seconds) || ballot.client_seconds != seconds_left)
    {
        ballot.client_seconds = seconds_left;
        self iprintln("^0MM|VT|T|" + seconds_left);
    }
}

function vote_send(body)
{
    limit = 150;
    count = int((body.size + limit - 1) / limit);
    if (!isdefined(self.midnight_vote_gen))
        self.midnight_vote_gen = 0;
    self.midnight_vote_gen++;
    if (self.midnight_vote_gen > 9999)
        self.midnight_vote_gen = 1;
    for (index = 0; index < count; index++)
    {
        start = index * limit;
        end = start + limit;
        if (end > body.size)
            end = body.size;
        self iprintln("^0MM|VP|" + self.midnight_vote_gen + "|" + (index + 1) + "/" + count + "|" + getsubstr(body, start, end));
        wait(0.05);
    }
}

function vote_text(x, y, scale, color)
{
    elem = self vote_element(x, y, color, 1, 12);
    elem.font = ui_font();
    elem.fontscale = scale * ui_scale();
    return elem;
}

function vote_bar(x, y, width, height, color, alpha, sort)
{
    elem = self vote_element(x, y, color, alpha, sort);
    elem setshader("white", width, height);
    return elem;
}

function vote_element(x, y, color, alpha, sort)
{
    elem = newclienthudelem(self);
    elem.alignx = "left";
    elem.aligny = "top";
    elem.horzalign = "center";
    elem.vertalign = "top";
    elem.x = x;
    elem.y = y;
    elem.color = color;
    elem.alpha = alpha;
    elem.sort = sort;
    // The end of match vote must stay visible through the intermission, which hides
    // elements that are not archived. The other votes run during play.
    elem.archived = isdefined(level.midnight_vote_title);
    elem.foreground = isdefined(level.midnight_vote_title);
    elem.hidewheninmenu = !isdefined(level.midnight_vote_title);
    return elem;
}
