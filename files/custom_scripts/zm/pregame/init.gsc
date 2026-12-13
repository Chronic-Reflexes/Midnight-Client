#using scripts/zm/_zm;
#namespace pregame;

// Pre-game lobby with a ready-up vote. Only shown before round one: a player who joins a
// match that has already started never sees it.
//
// While it is open, round one is held, players are frozen in place and each one presses
// Use (F) to ready up (or types !ready / !unready). Once enough players are ready a short
// countdown starts the match. Anyone with pregame.force can start it right away with
// Aim + F or !start.
//
// If the startup map vote (midnight_menu) is running, the lobby opens after it.
//
// Settings (put in the server cfg):
//   set plugin_pregame 0            turn the plugin off
//   set pregame_ready_percent 60    share of players that must be ready (1-100)
//   set pregame_countdown 5         seconds between enough ready and the start
//   set pregame_timeout 180         start anyway after this many seconds with 2+ players in the lobby (0 = never)
//   set pregame_freeze 1            freeze players while waiting (0 = let them walk)
//   set pregame_mode_vote 1         game mode vote in the lobby (0 = off)
//   set pregame_default_mode normal mode when nobody votes, on a tie, or with the vote off
//   set pregame_mode ""             force a mode and skip the vote (normal / roguelike)
//
// Game modes: Normal (HQ box, normal play) and Roguelike (no HQ box, pick 1 of 3 free
// upgrades / perks / ordnance after every round; see headquarters/roguelike.gsc).
// The result is level.midnight_game_mode, announced with level notify "midnight_game_mode".
// Fire changes your mode vote, or type !normal / !rogue.
function autoexec __init__()
{
    if (getdvarstring("plugin_pregame") == "0")
        return;

    // Chained so other plugins that hold round one (the map vote) still run.
    level.pregame_previous_round_wait = level.initial_round_wait_func;
    level.initial_round_wait_func = &hold_first_round;
    level thread register_permissions();
}

function register_permissions()
{
    deadline = gettime() + 30000;
    while (!isdefined(level.lp_register) && gettime() < deadline)
        wait(0.05);
    if (isdefined(level.lp_register))
        [[level.lp_register]]("pregame.force", "Force start the match from the pre-game lobby");
}

// The game calls this once, just before round one.
function hold_first_round()
{
    level endon("end_game");
    if (isdefined(level.pregame_previous_round_wait))
        [[level.pregame_previous_round_wait]]();

    // Round one already ran (map restarts reuse level state on some maps): game is in progress.
    if (isdefined(level.round_number) && level.round_number > 1)
        return;
    if (isdefined(level.pregame_done))
        return;

    run_lobby();
    level.pregame_done = true;
}

function run_lobby()
{
    level endon("end_game");

    // Wait for the intro to finish and the startup map vote to close.
    while (!lobby_ready() || isdefined(level.midnight_map_vote_pending))
        wait(0.05);
    // Give the map vote a moment to change map if another one won.
    wait(0.5);

    level.pregame_active = true;
    level.pregame_forced = undefined;
    // The auto start timer only runs while 2 or more players are in the lobby.
    timer_started = undefined;
    countdown_end = undefined;
    logprint("PREGAME open map=" + getdvarstring("mapname") + "\n");

    level.pregame_next_window = 0;
    while (true)
    {
        bring_in_spectators();
        players = lobby_players();
        foreach (player in players)
        {
            // The window waits until the player has finished loading, and windows open
            // one at a time. A map change carries everyone over while their game is still
            // loading; building every window at that moment sent more new text than the
            // loading games could take, and they were dropped (EXE_ERR_RELIABLE_CYCLED_OUT).
            if (!isdefined(player.pregame_hud) && player settled() && gettime() >= level.pregame_next_window)
            {
                level.pregame_next_window = gettime() + 500;
                player thread join_lobby();
            }
            player read_input();
        }

        need = needed_count(players.size);
        ready = ready_count(players);
        timeout = getdvarint("pregame_timeout", 180);
        if (players.size >= 2 && !isdefined(timer_started))
            timer_started = gettime();
        else if (players.size < 2)
            timer_started = undefined;
        seconds_waited = 0;
        if (isdefined(timer_started))
            seconds_waited = int((gettime() - timer_started) / 1000);

        if (isdefined(level.pregame_forced))
            break;
        if (timeout > 0 && isdefined(timer_started) && seconds_waited >= timeout)
        {
            logprint("PREGAME start reason=timeout\n");
            break;
        }

        if (players.size > 0 && ready >= need)
        {
            if (!isdefined(countdown_end))
                countdown_end = gettime() + 1000 * max_int(getdvarint("pregame_countdown", 5), 0);
            if (gettime() >= countdown_end)
            {
                logprint("PREGAME start reason=ready ready=" + ready + " players=" + players.size + "\n");
                break;
            }
        }
        else
            countdown_end = undefined;

        countdown_left = undefined;
        if (isdefined(countdown_end))
            countdown_left = int((countdown_end - gettime() + 999) / 1000);
        timeout_left = undefined;
        if (timeout > 0 && isdefined(timer_started))
            timeout_left = timeout - seconds_waited;

        foreach (player in players)
        {
            if (isdefined(player.pregame_hud))
                player update_hud(players, ready, need, countdown_left, timeout_left);
        }
        wait(0.05);
    }

    mode = winning_mode(lobby_players());
    level.pregame_active = undefined;
    foreach (player in getplayers())
        player leave_lobby();
    set_game_mode(mode);
    iprintlnbold("Match starting!  Mode: " + mode_name(mode));
}

// ---------------------------------------------------------------- Game mode

function modes()
{
    return array("normal", "roguelike");
}

function mode_name(mode)
{
    if (mode == "roguelike")
        return "Roguelike";
    return "Normal";
}

function valid_mode(mode)
{
    foreach (known in modes())
    {
        if (known == mode)
            return true;
    }
    return false;
}

function forced_mode()
{
    mode = tolower(getdvarstring("pregame_mode", ""));
    if (valid_mode(mode))
        return mode;
    return undefined;
}

function mode_vote_on()
{
    return getdvarstring("pregame_mode_vote", "1") == "1" && !isdefined(forced_mode());
}

function default_mode()
{
    mode = tolower(getdvarstring("pregame_default_mode", "normal"));
    if (valid_mode(mode))
        return mode;
    return "normal";
}

function mode_votes(players, mode)
{
    count = 0;
    foreach (player in players)
    {
        if (isdefined(player.pregame_mode) && player.pregame_mode == mode)
            count++;
    }
    return count;
}

// Most votes wins. Nobody voting or a tie keeps the default.
function winning_mode(players)
{
    if (isdefined(forced_mode()))
        return forced_mode();
    if (!mode_vote_on())
        return default_mode();
    best = default_mode();
    best_count = 0;
    tie = false;
    foreach (mode in modes())
    {
        count = mode_votes(players, mode);
        if (count > best_count)
        {
            best = mode;
            best_count = count;
            tie = false;
        }
        else if (count == best_count && count > 0)
            tie = true;
    }
    if (tie || best_count == 0)
        return default_mode();
    return best;
}

function set_game_mode(mode)
{
    level.midnight_game_mode = mode;
    logprint("PREGAME mode=" + mode + "\n");
    level notify("midnight_game_mode", mode);
}

function cycle_mode_vote()
{
    list = modes();
    next = 0;
    if (isdefined(self.pregame_mode))
    {
        for (index = 0; index < list.size; index++)
        {
            if (list[index] == self.pregame_mode)
                next = (index + 1) % list.size;
        }
    }
    self set_mode_vote(list[next]);
}

function set_mode_vote(mode)
{
    if (!mode_vote_on() || !is_true(level.pregame_active))
        return;
    self.pregame_mode = mode;
    self iprintln("Mode vote: " + mode_name(mode));
}

// Anyone who joins after the map has loaded waits as a spectator (the game counts round
// one as running even while the lobby holds it), so they never showed up in the lobby.
// While it is open they are put into the game, the same way a bled-out player comes back.
function bring_in_spectators()
{
    foreach (player in getplayers())
    {
        if (isdefined(player.pers["isBot"]) && player.pers["isBot"])
            continue;
        if (!isdefined(player.sessionstate) || player.sessionstate != "spectator")
            continue;
        if (isdefined(player.pregame_spawn_try) && gettime() - player.pregame_spawn_try < 2000)
            continue;
        // Spawning a player whose game is still loading sends them more than it can take.
        if (isdefined(level.midnight_player_loaded) && !(player [[level.midnight_player_loaded]]()))
            continue;
        player.pregame_spawn_try = gettime();
        if (!isdefined(player.spectator_respawn))
        {
            logprint("PREGAME spectator waiting player=" + player.name + " (no respawn point yet)\n");
            continue;
        }
        player zm::spectator_respawn_player();
        logprint("PREGAME brought in spectator player=" + player.name + "\n");
    }
}

// True once the player's game has finished loading. midnight_menu/join_ready.gsc decides
// (client report, a button press or looking around). Without it, this falls back to waiting
// for the player to look around or press something. There is no time limit: opening the
// window on a game that was still loading (the old 30 second fallback) dropped players on
// big maps like Kowloon with EXE_ERR_RELIABLE_CYCLED_OUT.
function settled()
{
    if (is_true(self.pregame_settled))
        return true;
    if (!isdefined(self.pregame_seen_time))
        self.pregame_seen_time = gettime();
    if (isdefined(level.midnight_player_loaded))
        loaded = self [[level.midnight_player_loaded]]();
    else
    {
        angles = self getplayerangles();
        if (!isdefined(self.pregame_seen_angles))
            self.pregame_seen_angles = angles;
        turned = abs(angles[0] - self.pregame_seen_angles[0]) + abs(angles[1] - self.pregame_seen_angles[1]) > 0.5;
        loaded = turned || self usebuttonpressed() || self attackbuttonpressed() || self meleebuttonpressed() ||
            self adsbuttonpressed() || self jumpbuttonpressed();
    }
    if (loaded)
    {
        self.pregame_settled = true;
        logprint("PREGAME settled player=" + self.name + " waited=" + int((gettime() - self.pregame_seen_time) / 1000) + "s\n");
    }
    return is_true(self.pregame_settled);
}

function lobby_ready()
{
    return isdefined(level.passed_introscreen) && level.passed_introscreen &&
        isdefined(level.n_gameplay_start_time);
}

// Spawned, non-bot players. Bots never block the start.
function lobby_players()
{
    list = array();
    foreach (player in getplayers())
    {
        if (isdefined(player.pers["isBot"]) && player.pers["isBot"])
            continue;
        if (!isdefined(player.sessionstate) || player.sessionstate != "playing")
            continue;
        list[list.size] = player;
    }
    return list;
}

function needed_count(player_count)
{
    percent = getdvarint("pregame_ready_percent", 60);
    if (percent < 1)
        percent = 1;
    if (percent > 100)
        percent = 100;
    need = int((player_count * percent + 99) / 100);
    if (need < 1)
        need = 1;
    return need;
}

function ready_count(players)
{
    count = 0;
    foreach (player in players)
    {
        if (is_true(player.pregame_ready))
            count++;
    }
    return count;
}

function join_lobby()
{
    self endon("disconnect");
    self.pregame_ready = false;
    self.pregame_previous_use = self usebuttonpressed();
    self.pregame_previous_attack = self attackbuttonpressed();
    self.pregame_mode = undefined;
    if (getdvarstring("pregame_freeze", "1") == "1")
    {
        self freezecontrols(true);
        self.pregame_frozen = true;
    }
    self create_hud();
    self thread chat_listener();
}

function leave_lobby()
{
    self notify("pregame_closed");
    if (is_true(self.pregame_frozen))
    {
        self freezecontrols(false);
        self.pregame_frozen = undefined;
    }
    self destroy_hud();
    self.pregame_ready = undefined;
}

function can_force()
{
    return isdefined(level.lp_has) && [[level.lp_has]](self, "pregame.force");
}

function read_input()
{
    if (!isdefined(self.pregame_hud))
        return;
    attack = self attackbuttonpressed();
    if (attack && !self.pregame_previous_attack && mode_vote_on())
        self cycle_mode_vote();
    self.pregame_previous_attack = attack;

    use = self usebuttonpressed();
    if (use && !self.pregame_previous_use)
    {
        if (self adsbuttonpressed() && self can_force())
            self force_start();
        else
            self set_ready(!is_true(self.pregame_ready));
    }
    self.pregame_previous_use = use;
}

function set_ready(ready)
{
    if (is_true(self.pregame_ready) == ready)
        return;
    self.pregame_ready = ready;
    if (ready)
        iprintln(self.name + " is ^2ready");
    else
        iprintln(self.name + " is ^1not ready");
}

function force_start()
{
    if (!is_true(level.pregame_active))
        return;
    level.pregame_forced = true;
    logprint("PREGAME start reason=forced by=" + self.name + "\n");
    iprintln(self.name + " started the match");
}

function chat_listener()
{
    self endon("disconnect");
    self endon("pregame_closed");
    level endon("end_game");

    while (true)
    {
        self waittill("say", message);
        if (!isdefined(message) || !is_true(level.pregame_active))
            continue;
        text = tolower(message);
        if (text == "!ready" || text == "!r")
            self set_ready(true);
        else if (text == "!unready" || text == "!notready")
            self set_ready(false);
        else if (text == "!normal")
            self set_mode_vote("normal");
        else if (text == "!rogue" || text == "!roguelike")
            self set_mode_vote("roguelike");
        else if (text == "!start")
        {
            if (self can_force())
                self force_start();
            else
                self iprintln("You do not have permission for that");
        }
    }
}

// ---------------------------------------------------------------- HUD

function create_hud()
{
    // Clients can only show a limited number of HUD elements (other plugins use some too),
    // so each column is one element with a line per row, and the lines that matter most
    // are made first.
    accent = (0.43, 0.80, 1);
    hud = spawnstruct();
    hud.row_count = 8;
    footer_y = 112 + hud.row_count * 19;
    mode_y = footer_y;
    if (mode_vote_on())
        footer_y += 22 + modes().size * 18;
    else
        footer_y += 20;

    hud.background = self hud_bar(-190, 44, 380, footer_y - 44 + 78, (0.035, 0.052, 0.086), 0.94, 10);
    hud.border = self hud_bar(-190, 44, 380, 2, accent, 1, 11);
    hud.title = self hud_text(-178, 52, 1.35, accent);
    hud.title settext("PRE-GAME LOBBY");
    // Ready count on the map-name line, toward the right.
    hud.status = self hud_text(125, 73, 1.05, accent);
    // Controls, left-aligned under the status lines at the same size as them. Centred
    // text at a smaller scale showed up huge and out of place on clients.
    hud.pick_hint = self hud_text(-178, footer_y + 24, 0.96, (0.74, 0.82, 0.91));
    if (isdefined(level.mc_class_name))
        hud.pick_hint settext("Melee to change class (one person each to a class)");
    hud.footer = self hud_text(-178, footer_y + 46, 0.96, (0.74, 0.82, 0.91));
    // Force start, bottom right of the window.
    hud.admin = self hud_text(178, footer_y + 46, 0.96, (0.95, 0.75, 0.35));
    hud.admin.alignx = "right";
    if (self can_force())
        hud.admin settext("Aim + F  /  Force start");
    // Classes plugin: "Class: <name>" on the title line.
    // Right-aligned to the window edge so "Selected Class: Mobile Armory" fits.
    hud.pick_label = self hud_text(178, 55, 1.05, (1, 1, 1));
    hud.pick_label.alignx = "right";

    hud.names = self hud_text(-175, 98, 1.05, (1, 1, 1));
    // Wide enough for "Class: Mobile Armory" between the names and the ready column.
    hud.picks = self hud_text(-62, 98, 1.05, accent);
    hud.states = self hud_text(108, 98, 1.05, (1, 1, 1));

    hud.mode_label = self hud_text(-178, mode_y, 0.96, (0.70, 0.79, 0.89));
    hud.modes = self hud_text(-175, mode_y + 16, 1.05, (1, 1, 1));
    hud.mode_counts = self hud_text(150, mode_y + 16, 1.05, accent);
    if (mode_vote_on())
        hud.mode_label settext("GAME MODE VOTE");
    else
        hud.mode_label settext("GAME MODE  /  " + mode_name(winning_mode(array())));

    hud.subtitle = self hud_text(-178, 73, 0.96, (0.70, 0.79, 0.89));
    hud.subtitle settext(getdvarstring("mapname"));
    // "Auto start" sits where the ready count used to be. The seconds are a game clock
    // (settimer), not new text each second: every new HUD text goes to all players as a
    // must-arrive message, and players still loading a map fell out of sync.
    hud.timer = self hud_text(-178, footer_y, 0.96, accent);
    hud.clock = self hud_text(-60, footer_y, 0.96, (1, 1, 1));
    hud.clock.alpha = 0;
    if (class_box_on())
        self create_class_box(hud, footer_y - 44 + 78);
    self.pregame_hud = hud;
    // Hide the crosshair behind the lobby window. The client menu script (lp_midnight)
    // turns cg_drawCrosshair off and back on; without it nothing changes.
    self iprintln("^0MM|XH|0");
    // Hide the game's own HUD (score, ammo, round, perks) behind the lobby too.
    self setclientuivisibilityflag("hud_visible", 0);
    self setclientuivisibilityflag("weapon_hud_visible", 0);
}

function update_hud(players, ready, need, countdown_left, timeout_left)
{
    hud = self.pregame_hud;
    names = "";
    picks = "";
    states = "";
    for (row = 0; row < hud.row_count && row < players.size; row++)
    {
        if (row > 0)
        {
            names += "\n";
            picks += "\n";
            states += "\n";
        }
        if (row == hud.row_count - 1 && players.size > hud.row_count)
        {
            names += "+" + (players.size - row) + " more";
            continue;
        }
        name = clean(players[row].name);
        // Classes plugin: the picked class in its own column.
        if (isdefined(level.mc_class_name))
        {
            if (name.size > 14)
                name = getsubstr(name, 0, 14);
            picks += "Class: " + [[level.mc_class_name]](players[row]);
        }
        names += name;
        if (is_true(players[row].pregame_ready))
            states += "^2READY";
        else
            states += "^1NOT READY";
    }
    set_if_changed(hud.names, names);
    set_if_changed(hud.picks, picks);
    set_if_changed(hud.states, states);

    if (mode_vote_on())
    {
        list = modes();
        mode_text = "";
        counts = "";
        for (index = 0; index < list.size; index++)
        {
            if (index > 0)
            {
                mode_text += "\n";
                counts += "\n";
            }
            text = mode_name(list[index]);
            if (isdefined(self.pregame_mode) && self.pregame_mode == list[index])
                text = "> " + text + "  (your vote)";
            mode_text += text;
            counts += "" + mode_votes(players, list[index]);
        }
        set_if_changed(hud.modes, mode_text);
        set_if_changed(hud.mode_counts, counts);
    }

    status = ready + " / " + players.size + " ready";
    set_if_changed(hud.status, status);

    if (is_true(self.pregame_ready))
        footer = "F  /  Unready";
    else
        footer = "F  /  Ready up";
    if (mode_vote_on())
        footer = "Fire  /  Vote mode      " + footer;
    set_if_changed(hud.footer, footer);
    if (isdefined(level.mc_class_name))
        set_if_changed(hud.pick_label, "Selected Class: " + [[level.mc_class_name]](self));

    timer = "";
    left = undefined;
    if (isdefined(countdown_left))
    {
        timer = "Match starting in";
        left = countdown_left;
    }
    else if (isdefined(timeout_left))
    {
        timer = "Auto start in";
        left = timeout_left;
    }
    set_if_changed(hud.timer, timer);
    set_clock(hud, left);

    if (isdefined(hud.class_items))
    {
        for (index = 0; index < hud.class_items.size; index++)
        {
            text = "";
            foreach (member in hud.class_groups[index])
            {
                if (text != "")
                    text += "\n\n";
                text += self class_box_text(hud.class_list[member]);
            }
            set_if_changed(hud.class_items[index], text);
        }
    }
}

// ---------------------------------------------------------------- Class list box
// With the classes plugin, a second box to the right of the lobby window lists every class
// with its perks underneath, in two columns. The lobby window moves left to make room.
// A class someone has is marked (taken), the same for every player (your own pick is on the
// title line). Text that differs per player is sent once per player; the same text only once.
// Turn it off with: set pregame_class_box 0
function class_box_on()
{
    return isdefined(level.mc_classes) && getdvarstring("pregame_class_box", "1") != "0";
}

// How far the lobby window moves left when the class box is shown.
function lobby_shift()
{
    if (class_box_on())
        return -80;
    return 0;
}

function create_class_box(hud, height)
{
    accent = (0.43, 0.80, 1);
    left = 120;
    width = 305;

    // classes after "No class", split into two columns of about the same length
    list = array();
    total = 0;
    foreach (entry in level.mc_classes)
    {
        if (entry.id == "none")
            continue;
        list[list.size] = entry;
        total += 1 + entry.desc.size;
    }
    split = list.size;
    count = 0;
    for (index = 0; index < list.size; index++)
    {
        count += 1 + list[index].desc.size;
        if (count * 2 >= total)
        {
            split = index + 1;
            break;
        }
    }

    hud.class_bg = self hud_bar(0, 44, width, height, (0.035, 0.052, 0.086), 0.94, 10);
    hud.class_bg.x = left;
    // (no accent line on this box: every HUD element counts toward the client's limit)
    hud.class_title = self hud_text(0, 52, 1.35, accent);
    hud.class_title.x = left + 12;
    hud.class_title settext("CLASSES");

    // A HUD text longer than about 255 characters is not drawn at all, and a client can
    // only show so many HUD elements. So classes that are next to each other in a column
    // share one element when their text together stays short enough (the last class was
    // missing when each class had its own). Text scaled below about 0.95 is drawn huge,
    // so it stays at 1.0.
    // Measured on screen: one line of text at scale 1.0 is 12 units tall. With the exact
    // height every class is followed by the same one-line gap, inside a shared element or not.
    line = getdvarfloat("pregame_class_line", 12);
    hud.class_list = list;
    hud.class_items = array();
    hud.class_groups = array();
    y = array(80.0, 80.0);
    index = 0;
    while (index < list.size)
    {
        column = 0;
        if (index >= split)
            column = 1;
        group = array(index);
        size = class_text_size(list[index]);
        lines = 1 + list[index].desc.size;
        next = index + 1;
        while (next < list.size && (next < split) == (index < split))
        {
            extra = class_text_size(list[next]);
            if (size + 2 + extra > 230)
                break;
            group[group.size] = next;
            size += 2 + extra;
            lines += 2 + list[next].desc.size;
            next++;
        }

        item = self hud_text(0, int(y[column]), 1.0, (1, 1, 1));
        // the second column starts far enough right for Medic's longest line
        item.x = left + 12 + column * getdvarint("pregame_class_column", 152);
        hud.class_items[hud.class_items.size] = item;
        hud.class_groups[hud.class_groups.size] = group;
        y[column] += (lines + 1) * line;
        index = next;
    }
}

// Longest the text of one class can get, with the "(taken)" mark.
function class_text_size(entry)
{
    size = 4 + entry.name.size + 11;
    foreach (row in entry.desc)
        size += 1 + row.size + 3;
    return size;
}

function class_box_text(entry)
{
    mine = "none";
    if (isdefined(self.mc_class))
        mine = self.mc_class;

    mark = "";
    foreach (player in getplayers())
    {
        if (isdefined(player.mc_class) && player.mc_class == entry.id)
        {
            mark = "  ^1(taken)";
            break;
        }
    }

    text = "^5" + entry.name + mark + "^7";
    foreach (row in entry.desc)
        text += "\n" + no_percent(row);
    return text;
}

// HUD text cannot show a percent sign (it comes out as "."), so "15%" is written "15 pct".
function no_percent(text)
{
    out = "";
    for (index = 0; index < text.size; index++)
    {
        letter = text[index];
        if (letter == "%")
            out += " pct";
        else
            out += letter;
    }
    return out;
}

// Shows the seconds left on the game clock. Only reset when the end time moves.
function set_clock(hud, left)
{
    if (!isdefined(left))
    {
        hud.clock.alpha = 0;
        hud.clock_end = undefined;
        return;
    }
    end = gettime() + left * 1000;
    if (isdefined(hud.clock_end) && abs(end - hud.clock_end) <= 1500)
        return;
    hud.clock_end = end;
    if (left < 1)
        left = 1;
    hud.clock settimer(left);
    hud.clock.alpha = 1;
}

function set_if_changed(elem, text)
{
    if (isdefined(elem.pregame_text) && elem.pregame_text == text)
        return;
    elem.pregame_text = text;
    elem settext(text);
}

function destroy_hud()
{
    if (!isdefined(self.pregame_hud))
        return;
    hud = self.pregame_hud;
    self.pregame_hud = undefined;
    self iprintln("^0MM|XH|1");
    self setclientuivisibilityflag("hud_visible", 1);
    self setclientuivisibilityflag("weapon_hud_visible", 1);
    elems = array(hud.background, hud.border, hud.title, hud.status, hud.pick_hint, hud.footer,
        hud.admin, hud.pick_label, hud.names, hud.picks, hud.states, hud.mode_label, hud.modes,
        hud.mode_counts, hud.subtitle, hud.timer, hud.clock, hud.class_bg, hud.class_title);
    if (isdefined(hud.class_items))
    {
        foreach (elem in hud.class_items)
            elems[elems.size] = elem;
    }
    foreach (elem in elems)
    {
        if (isdefined(elem))
            elem destroy();
    }
}

function clean(text)
{
    text = "" + text;
    out = "";
    for (index = 0; index < text.size && out.size < 22; index++)
    {
        if (text[index] == "^")
        {
            index++;
            continue;
        }
        if (text[index] == "'" || text[index] == "%" || text[index] == "&")
            continue;
        out += text[index];
    }
    return out;
}

function hud_text(x, y, scale, color)
{
    elem = self hud_element(x, y, color, 1, 12);
    elem.font = "default";
    elem.fontscale = scale;
    return elem;
}

function hud_bar(x, y, width, height, color, alpha, sort)
{
    elem = self hud_element(x, y, color, alpha, sort);
    elem setshader("white", width, height);
    return elem;
}

function hud_element(x, y, color, alpha, sort)
{
    elem = newclienthudelem(self);
    elem.alignx = "left";
    elem.aligny = "top";
    elem.horzalign = "center";
    elem.vertalign = "top";
    elem.x = x + lobby_shift();
    elem.y = y;
    elem.color = color;
    elem.alpha = alpha;
    elem.sort = sort;
    elem.hidewheninmenu = true;
    return elem;
}

function is_true(value)
{
    return isdefined(value) && value;
}

function max_int(a, b)
{
    if (a > b)
        return a;
    return b;
}
