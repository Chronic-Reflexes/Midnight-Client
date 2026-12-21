#using scripts/shared/laststand_shared;
#using scripts/shared/util_shared;
#using scripts/shared/ai/zombie_utility;
#using scripts/zm/_zm;
#using scripts/zm/_zm_score;
#using scripts/zm/_zm_perks;
#using scripts/zm/_zm_powerups;
#using scripts/zm/_zm_utility;
#using scripts/zm/_zm_weapons;
#namespace midnight_menu;

// Zombies admin menu. Hold Aim and tap Melee to open it.
// Access comes from the permissions plugin: see register_permissions().
// Turn the plugin off from a cfg with: set plugin_midnight_menu 0

function autoexec __init__()
{
    if (getdvarstring("plugin_midnight_menu") == "0")
        return;

    level thread start();
}

function start()
{
    while (!isdefined(level.lp_register))
        wait(0.05);

    register_permissions();
    // For other plugins: shows their own pages in the mouse window.
    level.midnight_open_window = &open_plugin_window;
    level.midnight_roster_serial = 0;
    level.midnight_pages = build_pages();
    level.midnight_headings = build_headings();
    logprint("MIDNIGHT_BOOT map=" + getdvarstring("mapname", "") + " build=mouse1\n");
    level thread watch_players();
    level thread trace_heartbeat();
    level thread track_round_clock();
    level thread hide_round_huds_at_match_end();
}

function register_permissions()
{
    [[level.lp_register]]("midnight.menu", "Open the Midnight Menu");
    [[level.lp_register]]("midnight.points", "Give yourself points");
    [[level.lp_register]]("midnight.recovery", "Restore your health and ammo");
    [[level.lp_register]]("midnight.perks", "Give yourself perks");
    [[level.lp_register]]("midnight.armory", "Weapons and Pack-a-Punch");
    [[level.lp_register]]("midnight.powerups", "Drop power-ups");
    [[level.lp_register]]("midnight.rounds", "Advance or jump rounds");
    [[level.lp_register]]("midnight.practice", "God mode and practice settings");
    [[level.lp_register]]("midnight.hud", "Live round HUD");
    [[level.lp_register]]("midnight.squad", "Help the whole squad");
    [[level.lp_register]]("midnight.players", "View, revive, heal and resupply players");
    [[level.lp_register]]("midnight.players.give", "Give points and perks to players");
    [[level.lp_register]]("midnight.players.kick", "Kick players");
    [[level.lp_register]]("midnight.map.change", "Change or restart the map");
    [[level.lp_register]]("midnight.map.vote", "Start a map vote");
}

function allowed(node)
{
    return [[level.lp_has]](self, node);
}

// The permission a menu item needs. Empty means anyone with the menu.
function item_node(item)
{
    switch (item.action)
    {
        case "points": return "midnight.points";
        case "heal":
        case "ammo":
        case "grenades": return "midnight.recovery";
        case "perk":
        case "all_perks": return "midnight.perks";
        case "weapon":
        case "upgrade": return "midnight.armory";
        case "drop": return "midnight.powerups";
        case "round": return "midnight.rounds";
        case "hq": return "hq.place";
        case "setting":
        case "reset_practice": return "midnight.practice";
        case "round_hud": return "midnight.hud";
        case "team_points":
        case "team_support":
        case "team_revive": return "midnight.squad";
        case "kick_player": return "midnight.players.kick";
        case "player_action":
            if (item.value == "status" || item.value == "revive" || item.value == "resurrect" || item.value == "heal" || item.value == "resupply")
                return "midnight.players";
            return "midnight.players.give";
        case "map_action":
            if (item.value == "vote")
                return "midnight.map.vote";
            return "midnight.map.change";
    }
    return "";
}

function can_open_permissions()
{
    return isdefined(level.lp_can_open_menu) && isdefined(level.lp_open_menu) && self [[level.lp_can_open_menu]]();
}

function can_see_players()
{
    return self allowed("midnight.players") || self allowed("midnight.players.give") ||
        self allowed("midnight.players.kick");
}

function item_allowed(item)
{
    if (item.action == "page")
        return self page_allowed(item.value);
    if (item.action == "player")
        return self can_see_players();
    if (item.action == "open_permissions")
        return self can_open_permissions();

    node = item_node(item);
    return node == "" || self allowed(node);
}

// A page shows when it holds at least one thing this player may do.
function page_allowed(page)
{
    if (page == "map_armory" || page == "special_upgrades")
        return self allowed("midnight.armory");
    if (page == "maps")
        return self allowed("midnight.map.change");
    if (page == "players")
        return self can_see_players();
    if (page == "permissions")
        return self can_open_permissions();

    // Hidden unless the headquarters plugin is loaded.
    if (page == "hq" && !isdefined(level.hq_place))
        return false;

    items = level.midnight_pages[page];
    for (index = 0; index < items.size; index++)
    {
        item = items[index];
        if (item.action == "page")
        {
            if (self page_allowed(item.value))
                return true;
            continue;
        }
        node = item_node(item);
        if (node != "" && self allowed(node))
            return true;
    }
    return false;
}

function track_round_clock()
{
    level endon("end_game");
    level endon("game_ended");
    for (;;)
    {
        level waittill("start_of_round");
        level.midnight_round_clock_start = gettime();
        level.midnight_round_clock_end = undefined;
        level waittill("end_of_round");
        level.midnight_round_clock_end = gettime();
    }
}

function hide_round_huds_at_match_end()
{
    level waittill("end_game");
    players = getplayers();
    for (index = 0; index < players.size; index++)
    {
        players[index] close_mouse_menu();
        players[index] set_round_hud_visible(false);
    }
}

function trace_menu(event, detail)
{
    if (getdvarstring("midnight_trace", "0") == "1")
        logprint("MIDNIGHT_TRACE t_ms=" + gettime() + " map=" + getdvarstring("mapname", "") +
            " component=menu event=" + event + " " + detail + "\n");
}

function trace_heartbeat()
{
    level endon("end_game");
    level endon("game_ended");
    last_players = -1;
    last_round = -1;
    next_heartbeat = gettime() + 15000;
    for (;;)
    {
        wait(1);
        if (getdvarstring("midnight_trace", "0") != "1")
            continue;
        players = getplayers();
        round = 0;
        if (isdefined(level.round_number))
            round = level.round_number;
        state = "players=" + players.size + " round=" + round;
        if (players.size != last_players || round != last_round)
        {
            trace_menu("match_state", state);
            last_players = players.size;
            last_round = round;
        }
        if (gettime() >= next_heartbeat)
        {
            trace_menu("heartbeat", state);
            next_heartbeat = gettime() + 15000;
        }
    }
}

function watch_players()
{
    level endon("end_game");
    level endon("game_ended");

    for (;;)
    {
        players = getplayers();
        for (index = 0; index < players.size; index++)
        {
            player = players[index];
            if (!isdefined(player.midnight_menu_watching) && player allowed("midnight.menu"))
            {
                player.midnight_menu_watching = true;
                player thread watch_buttons();
            }
        }
        wait(0.5);
    }
}

// The client sends "mm:open" when F8 is pressed. Remember it until the button loop sees it.
function open_request_watch()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("menuresponse", menu, response);
        if (isdefined(response) && response == "mm:open")
            self.midnight_open_request = true;
        // The client script says it can draw the map vote itself.
        if (isdefined(response) && response == "mm:vc")
            self.midnight_vote_client = true;
    }
}

// Chat fallback for players without the client scripts: type !admin or !menu.
function open_chat_watch()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("say", message);
        if (!isdefined(message))
            continue;
        text = tolower(message);
        if (text == "!admin" || text == "!menu" || text == "/admin" || text == "/menu")
            self.midnight_open_request = true;
    }
}

function watch_buttons()
{
    self endon("disconnect");
    level endon("end_game");
    level endon("game_ended");

    if (!isdefined(self.midnight_open_watch))
    {
        self.midnight_open_watch = true;
        self thread open_request_watch();
        self thread open_chat_watch();
    }

    nav = spawnstruct();
    next_update_tick = 0;
    previous_melee = self meleebuttonpressed();
    previous_use = self usebuttonpressed();
    previous_up = false;
    previous_down = false;
    for (;;)
    {
        if (!self allowed("midnight.menu"))
        {
            // Keep the HUD elements for reuse; just hide them.
            self close_menu();
            self set_round_hud_enabled(false);
            self clear_practice();
            self.midnight_menu_watching = undefined;
            return;
        }

        // Another plugin's window has its own loop.
        if (isdefined(self.midnight_window_open))
        {
            previous_melee = self meleebuttonpressed();
            previous_use = self usebuttonpressed();
            wait(0.05);
            continue;
        }

        melee = self meleebuttonpressed();
        use = self usebuttonpressed();
        menu_open = isdefined(self.midnight_hud) && self.midnight_hud.open;
        keyboard = menu_open && self.midnight_hud.keyboard;
        up = keyboard && self actionslotthreebuttonpressed();
        down = keyboard && self actionslotfourbuttonpressed();
        melee_tapped = melee && !previous_melee;
        aim_melee = melee_tapped && self adsbuttonpressed();
        // F9 opens the menu. Aim + Melee only works with: set midnight_menu_open_melee 1
        open_key = isdefined(self.midnight_open_request);
        self.midnight_open_request = undefined;
        if (getdvarstring("midnight_menu_open_melee", "0") != "1" && !menu_open)
            aim_melee = false;
        playing = self can_use_menu();
        usable = self menu_available();
        permissions_open = isdefined(self.lp_menu_open) && self.lp_menu_open;
        if (self mouse_open())
        {
            if (isdefined(level.midnight_map_vote_pending) || !usable || permissions_open || melee_tapped)
            {
                self close_menu();
                if (!playing)
                    self clear_practice();
            }
            else
                self mouse_tick(nav);
        }
        else if (isdefined(level.midnight_map_vote_pending) || !usable)
        {
            if (aim_melee)
            {
                if (isdefined(level.midnight_map_vote_pending))
                    logprint("MIDNIGHT_MENU waiting for vote\n");
                else
                    logprint("MIDNIGHT_MENU waiting for active player\n");
            }
            self close_menu();
            if (!playing)
                self clear_practice();
        }
        else if ((aim_melee || open_key) && !menu_open)
        {
            if (!permissions_open)
            {
                trace_menu("open_begin", "");
                reset_nav(nav);
                // Mouse menu if the client has it, otherwise the HUD menu.
                if (!(self open_mouse_menu(nav)))
                {
                    self open_menu();
                    self draw_menu(nav);
                }
                trace_menu("open_end", "");
            }
        }
        else if (menu_open && aim_melee)
        {
            if (nav.page == "main")
                self close_menu();
            else
            {
                self menu_back(nav);
            }
        }
        else if (menu_open && (melee_tapped || (up && !previous_up) || (down && !previous_down)))
        {
            count = nav.shown.size;
            direction = 1;
            if (up && !previous_up)
                direction = -1;
            nav.selection = (nav.selection + direction + count) % count;
            self draw_menu(nav);
        }
        else if (menu_open && use && !previous_use)
            self menu_activate(nav, nav.shown[nav.selection]);

        if (gettime() >= next_update_tick)
        {
            if (isdefined(self.midnight_practice) && !self allowed("midnight.practice"))
                self clear_practice();
            if (self round_hud_enabled() && !self allowed("midnight.hud"))
                self set_round_hud_enabled(false);
            if (((isdefined(self.midnight_hud) && self.midnight_hud.open) || self mouse_open()) &&
                self items_signature(self menu_items(nav)) != nav.signature)
                self draw_menu(nav);
            if (isdefined(self.midnight_practice))
                self maintain_practice();
            if (self round_hud_enabled())
                self update_round_hud();
            next_update_tick = gettime() + 500;
        }
        previous_melee = melee;
        previous_use = use;
        previous_up = up;
        previous_down = down;
        wait(0.05);
    }
}

function reset_nav(nav)
{
    nav.page = "main";
    nav.selection = 0;
    nav.parents = array();
    nav.pending = undefined;
    nav.player = undefined;
}

// Runs one menu item. Shared by the HUD menu and the mouse menu.
function menu_activate(nav, item)
{
    trace_menu("select", "page=" + nav.page + " row=" + (nav.selection + 1) + " action=" + item.action);
    // Permissions can change while the menu is open, so check again.
    action = item.action;
    if (!self item_allowed(item) || (action == "confirm" && !self item_allowed(nav.pending)))
    {
        self iprintln("You no longer have permission for that");
        action = "refresh";
        self draw_menu(nav);
    }
    switch (action)
    {
        case "page":
            self menu_enter(nav, item.value);
            break;
        case "back":
            self menu_back(nav);
            break;
        case "refresh":
            break;
        case "close":
            self close_menu();
            break;
        case "open_permissions":
            self close_menu();
            self thread [[level.lp_open_menu]]();
            break;
        case "round":
        case "map_action":
        case "kick_player":
            nav.pending = item;
            self menu_enter(nav, "confirm");
            break;
        case "confirm":
            self close_menu();
            self apply_confirmed(nav);
            nav.pending = undefined;
            break;
        case "player":
            nav.player = item.value;
            self menu_enter(nav, "player_actions");
            break;
        case "player_action":
            self apply_player_action(nav.player, item.value);
            break;
        default:
            // Things done to your own player need you standing; the rest work from anywhere.
            if (!self can_use_menu() && action != "team_points" && action != "team_support" &&
                action != "team_revive" && action != "round_hud")
            {
                self iprintln("You need to be alive and standing for that");
                break;
            }
            self apply_item(item);
            trace_menu("action_returned", "action=" + item.action + " label=" + item.label);
            if (item.action == "setting" || item.action == "round_hud" || item.action == "reset_practice")
                self draw_menu(nav);
            break;
    }
}

function menu_items(nav)
{
    all = menu_all_items(nav);
    items = array();
    for (index = 0; index < all.size; index++)
    {
        if (self item_allowed(all[index]))
            items[items.size] = all[index];
    }
    return items;
}

function items_signature(items)
{
    signature = "";
    for (index = 0; index < items.size; index++)
        signature += items[index].label + ";";
    return signature;
}

function menu_all_items(nav)
{
    switch (nav.page)
    {
        case "map_armory": return nav.armory;
        case "special_upgrades": return nav.special_upgrades;
        case "maps": return nav.maps;
        case "players": return nav.players;
    }
    return level.midnight_pages[nav.page];
}

function menu_enter(nav, page)
{
    parent = spawnstruct();
    parent.page = nav.page;
    parent.selection = nav.selection;
    nav.parents[nav.parents.size] = parent;
    nav.page = page;
    nav.selection = 0;
    switch (page)
    {
        case "map_armory": nav.armory = build_weapon_page(map_armory_catalog()); break;
        case "special_upgrades": nav.special_upgrades = build_weapon_page(special_upgrade_catalog()); break;
        case "maps": nav.maps = build_map_choices(); break;
        case "players": nav.players = self build_player_choices(); break;
    }
    self draw_menu(nav);
}

function menu_back(nav)
{
    index = nav.parents.size - 1;
    parent = nav.parents[index];
    nav.parents[index] = undefined;
    nav.page = parent.page;
    nav.selection = parent.selection;
    nav.pending = undefined;
    self draw_menu(nav);
}

function build_map_choices()
{
    items = array();
    if (isdefined(level.midnight_get_enabled_maps))
    {
        maps = [[level.midnight_get_enabled_maps]]();
        current = getdvarstring("mapname", "");
        for (index = 0; index < maps.size; index++)
        {
            if (maps[index].id != current)
                items[items.size] = menu_item(maps[index].name, "map_action", maps[index].id);
        }
    }
    items[items.size] = menu_item("Back", "back");
    return items;
}

function build_player_choices()
{
    items = array();
    players = getplayers();
    for (index = 0; index < players.size; index++)
    {
        player = players[index];
        if (player == self || !isdefined(player.name))
            continue;
        if (!isdefined(player.midnight_roster_serial))
        {
            level.midnight_roster_serial++;
            player.midnight_roster_serial = level.midnight_roster_serial;
        }
        target = spawnstruct();
        target.slot = player getentitynumber();
        target.serial = player.midnight_roster_serial;
        target.label = (target.slot + 1) + ". " + player.name;
        items[items.size] = menu_item(target.label, "player", target);
    }
    items[items.size] = menu_item("Back", "back");
    return items;
}

function find_selected_player(target)
{
    players = getplayers();
    for (index = 0; index < players.size; index++)
    {
        player = players[index];
        if ((player getentitynumber()) == target.slot &&
            isdefined(player.midnight_roster_serial) && player.midnight_roster_serial == target.serial)
            return player;
    }
    return undefined;
}

function apply_confirmed(nav)
{
    item = nav.pending;
    switch (item.action)
    {
        case "round":
            trace_menu("round_confirmed", "target=" + item.value);
            self change_round(item.value);
            break;
        case "map_action":
            self apply_map_action(item.value);
            break;
        case "kick_player":
            player = find_selected_player(nav.player);
            if (!isdefined(player) || player == self || player allowed("midnight.players.kick"))
            {
                self iprintln("Player is unavailable for kick");
                return;
            }
            trace_menu("kick_requested", "slot=" + nav.player.slot);
            kick(player getentitynumber());
            break;
    }
}

function apply_map_action(action)
{
    if (isdefined(level.midnight_map_transition_pending) || isdefined(level.midnight_map_vote_pending) ||
        isdefined(level.midnight_round_changing))
    {
        self iprintln("Wait for the current match action");
        return;
    }
    if (action == "restart")
    {
        current = getdvarstring("mapname", "");
        if (isdefined(level.midnight_request_admin_map))
        {
            trace_menu("map_restart_requested", "target=" + current + " path=rotation");
            self destroy_menu();
            self clear_practice();
            if ([[level.midnight_request_admin_map]](current))
                return;
        }
        self iprintln("Restart unavailable for this map");
        return;
    }
    if (action == "vote")
    {
        if (isdefined(level.midnight_start_admin_vote) && [[level.midnight_start_admin_vote]]())
            return;
        self iprintln("Map vote is disabled or unavailable");
        return;
    }
    if (isdefined(level.midnight_request_admin_map) && [[level.midnight_request_admin_map]](action))
        return;
    self iprintln("Map is unavailable");
}

function apply_player_action(target, action)
{
    player = find_selected_player(target);
    if (!isdefined(player))
    {
        self iprintln("Player left. Reopen the player list");
        return;
    }
    trace_menu("player_action", "slot=" + target.slot + " action=" + action);
    if (action == "status")
    {
        state = "connecting";
        if (isdefined(player.sessionstate))
            state = player.sessionstate;
        if (state == "playing" && player laststand::player_is_in_laststand())
            state = "downed";
        score = 0;
        if (isdefined(player.score))
            score = player.score;
        self iprintln("Slot " + (target.slot + 1) + " / " + state + " / " + score + " points");
        return;
    }
    if (action == "revive")
    {
        if (self request_teammate_revive(player))
            self iprintln("Revive requested");
        else
            self iprintln("Player is not a downed teammate");
        return;
    }
    if (action == "resurrect")
    {
        // A player who bled out waits as a spectator for the next round. Bring them back now.
        if (isdefined(player.sessionstate) && player.sessionstate == "spectator" && isdefined(player.spectator_respawn))
        {
            player zm::spectator_respawn_player();
            self iprintln("Player resurrected");
        }
        else
            self iprintln("Player is not dead");
        return;
    }
    if (!player can_use_menu())
    {
        self iprintln("Player must be alive and standing");
        return;
    }

    switch (action)
    {
        case "heal":
            player.health = player.maxhealth;
            break;
        case "resupply":
            player refill_primary_ammo();
            player refill_carried_grenades();
            break;
        case "points_1000":
            player zm_score::add_to_player_score(1000, false);
            break;
        case "points_5000":
            player zm_score::add_to_player_score(5000, false);
            break;
        case "jugg":
            if (!player grant_perk("specialty_armorvest"))
            {
                self iprintln("Juggernog already owned or unavailable");
                return;
            }
            break;
        case "perks":
            player grant_supported_perks();
            break;
    }
    trace_menu("player_action_returned", "slot=" + target.slot + " action=" + action);
    self iprintln("Applied to player " + (target.slot + 1));
}

// The admin menu can be opened while downed or dead (a bled-out player waits as a
// spectator). Actions on your own player still need can_use_menu().
function menu_available()
{
    if (!isdefined(self.sessionstate))
        return false;
    if (self.sessionstate == "spectator")
        return true;
    return self.sessionstate == "playing";
}

function can_use_menu()
{
    return isdefined(self.sessionstate) && self.sessionstate == "playing" &&
        isalive(self) && !self laststand::player_is_in_laststand();
}

function build_pages()
{
    pages = array();
    back = menu_item("Back", "back");
    // The mouse menu folds entries with a group under that header.
    pages["main"] = array(
        group_item("Map settings", "Map Management", "match"),
        group_item("Map settings", "Round Control", "rounds"),
        group_item("Map settings", "HQ Settings", "hq"),
        group_item("Map settings", "Permissions", "permissions"),
        group_item("Cheat Menu", "Points and Recovery", "recovery"),
        group_item("Cheat Menu", "Perk Menu", "perks"),
        group_item("Cheat Menu", "Armory", "armory"),
        group_item("Cheat Menu", "Powerup Spawner", "powerups"),
        group_item("Cheat Menu", "Gameplay Cheats", "practice"),
        group_item("Cheat Menu", "Squad Support", "squad"),
        menu_item("Players", "page", "players"),
        menu_item("Close menu", "close"));
    pages["permissions"] = array(
        menu_item("Open the permissions menu", "open_permissions"), back);
    pages["hq"] = array(
        menu_item("View HQ box list", "hq", "list"),
        menu_item("Place new HQ box here", "hq", "place"),
        menu_item("Rotate nearest HQ box", "hq", "rotate"),
        menu_item("Remove nearest HQ box", "hq", "remove"), back);
    pages["match"] = array(
        menu_item("Change map", "page", "maps"),
        menu_item("Restart current map", "map_action", "restart"),
        menu_item("Start a map vote", "map_action", "vote"),
        menu_item("Show match status", "server_status"), back);
    pages["player_actions"] = array(
        menu_item("Player status", "player_action", "status"),
        menu_item("Revive if downed", "player_action", "revive"),
        menu_item("Resurrect if dead", "player_action", "resurrect"),
        menu_item("Heal player", "player_action", "heal"),
        menu_item("Refill ammo & grenades", "player_action", "resupply"),
        menu_item("Give 1,000 points", "player_action", "points_1000"),
        menu_item("Give 5,000 points", "player_action", "points_5000"),
        menu_item("Give Juggernog", "player_action", "jugg"),
        menu_item("Give all supported perks", "player_action", "perks"),
        menu_item("Kick player", "kick_player"), back);
    pages["recovery"] = array(
        menu_item("Add 500 points", "points", 500),
        menu_item("Add 5,000 points", "points", 5000),
        menu_item("Add 25,000 points", "points", 25000),
        menu_item("Give living players 5,000", "team_points", 5000),
        menu_item("Restore health", "heal"),
        menu_item("Refill primary ammo", "ammo"),
        menu_item("Refill grenades", "grenades"), back);
    pages["practice"] = array(
        menu_item("God Mode", "setting", "god_mode"),
        menu_item("Zombies ignore you", "setting", "ignore_zombies"),
        menu_item("Auto-refill magazine", "setting", "auto_magazine"),
        menu_item("Auto-refill ammo reserve", "setting", "auto_ammo"),
        menu_item("Auto-heal", "setting", "auto_heal"),
        menu_item("Auto-refill grenades", "setting", "auto_grenades"),
        menu_item("Third-person camera", "setting", "camera"),
        menu_item("Show round, score and perks", "match_status"),
        menu_item("Live round HUD", "round_hud"),
        menu_item("Reset practice settings", "reset_practice"), back);
    pages["squad"] = array(
        menu_item("Heal living players", "team_support", "heal"),
        menu_item("Resupply living players", "team_support", "resupply"),
        menu_item("Refill squad primary ammo", "team_support", "ammo"),
        menu_item("Refill squad grenades", "team_support", "grenades"),
        menu_item("Revive downed teammates", "team_revive"),
        menu_item("Give living players 1,000", "team_points", 1000),
        menu_item("Give living players 10,000", "team_points", 10000),
        menu_item("Give living players Juggernog", "team_support", "jugg"), back);
    pages["perks"] = array(
        menu_item("Juggernog", "perk", "specialty_armorvest"),
        menu_item("Speed Cola", "perk", "specialty_fastreload"),
        menu_item("Double Tap II", "perk", "specialty_doubletap2"),
        menu_item("Stamin-Up", "perk", "specialty_staminup"),
        menu_item("Quick Revive", "perk", "specialty_quickrevive"),
        menu_item("Mule Kick", "perk", "specialty_additionalprimaryweapon"),
        menu_item("Deadshot Daiquiri", "perk", "specialty_deadshot"),
        menu_item("Electric Cherry", "perk", "specialty_electriccherry"),
        menu_item("Widow's Wine", "perk", "specialty_widowswine"),
        menu_item("Give all supported perks", "all_perks"), back);
    pages["armory"] = array(
        menu_item("Map-specific weapons", "page", "map_armory"),
        menu_item("Special weapon upgrades", "page", "special_upgrades"),
        menu_item("Pack-a-Punch held gun", "upgrade"),
        menu_item("Ray Gun", "weapon", "ray_gun"),
        menu_item("Ray Gun Mark II", "weapon", "raygun_mark2"),
        menu_item("KN-44", "weapon", "ar_standard"),
        menu_item("ICR-1", "weapon", "ar_accurate"),
        menu_item("Kuda", "weapon", "smg_standard"),
        menu_item("Man-O-War", "weapon", "ar_damage"),
        menu_item("Dingo", "weapon", "lmg_cqb"),
        menu_item("BRM", "weapon", "lmg_light"),
        menu_item("KRM-262", "weapon", "shotgun_pump"),
        menu_item("Haymaker 12", "weapon", "shotgun_fullauto"),
        menu_item("Drakon", "weapon", "sniper_fastsemi"),
        menu_item("Monkey Bombs", "weapon", "cymbal_monkey"), back);
    pages["powerups"] = array(
        menu_item("Max Ammo", "drop", "full_ammo"),
        menu_item("Double Points", "drop", "double_points"),
        menu_item("Insta-Kill", "drop", "insta_kill"),
        menu_item("Nuke", "drop", "nuke"),
        menu_item("Carpenter", "drop", "carpenter"),
        menu_item("Fire Sale", "drop", "fire_sale"),
        menu_item("Free Perk", "drop", "free_perk"),
        menu_item("Death Machine", "drop", "minigun"),
        menu_item("Zombie Blood", "drop", "zombie_blood"), back);
    pages["rounds"] = array(
        menu_item("Advance one round", "round", 0),
        menu_item("Jump to round 5", "round", 5),
        menu_item("Jump to round 10", "round", 10),
        menu_item("Jump to round 15", "round", 15),
        menu_item("Jump to round 20", "round", 20),
        menu_item("Jump to round 25", "round", 25),
        menu_item("Jump to round 30", "round", 30),
        menu_item("Jump to round 50", "round", 50),
        menu_item("Jump to round 75", "round", 75),
        menu_item("Jump to round 100", "round", 100), back);
    pages["confirm"] = array(
        menu_item("Cancel", "back"),
        menu_item("Confirm", "confirm"));
    return pages;
}

function map_armory_catalog()
{
    catalog = array();
    catalog["zm_tomb"] = array(
        menu_item("Staff of Fire", "weapon", "staff_fire"),
        menu_item("Staff of Ice", "weapon", "staff_water"),
        menu_item("Staff of Wind", "weapon", "staff_air"),
        menu_item("Staff of Lightning", "weapon", "staff_lightning"),
        menu_item("STG-44", "weapon", "ar_stg44"),
        menu_item("MG08/15", "weapon", "lmg_mg08"),
        menu_item("Mauser C96", "weapon", "pistol_c96"));
    catalog["zm_zod"] = array(
        menu_item("Apothicon Servant", "weapon", "idgun_0"),
        menu_item("Li'l Arnies", "weapon", "octobomb"),
        menu_item("Bloodhound", "weapon", "pistol_revolver38"));
    catalog["zm_factory"] = array(
        menu_item("Wunderwaffe DG-2", "weapon", "tesla_gun"));
    catalog["zm_castle"] = array(
        menu_item("Wrath of the Ancients", "weapon", "elemental_bow"));
    catalog["zm_island"] = array(
        menu_item("KT-4", "weapon", "hero_mirg2000"),
        menu_item("MX Garand", "weapon", "ar_garand"));
    catalog["zm_stalingrad"] = array(
        menu_item("GKZ-45 Mk3", "weapon", "raygun_mark3"),
        menu_item("PPSh-41", "weapon", "smg_ppsh"));
    catalog["zm_genesis"] = array(
        menu_item("Apothicon Servant", "weapon", "idgun_genesis_0"),
        menu_item("Thundergun", "weapon", "thundergun"),
        menu_item("Li'l Arnies", "weapon", "octobomb"));
    catalog["zm_prototype"] = array(
        menu_item("Thundergun", "weapon", "thundergun"),
        menu_item("AK-74u", "weapon", "smg_ak74u"));
    catalog["zm_asylum"] = array(
        menu_item("Wunderwaffe DG-2", "weapon", "tesla_gun"),
        menu_item("PPSh-41", "weapon", "smg_ppsh"));
    catalog["zm_sumpf"] = catalog["zm_asylum"];
    catalog["zm_theater"] = array(
        menu_item("Thundergun", "weapon", "thundergun"),
        menu_item("MP40", "weapon", "smg_mp40_1940"),
        menu_item("Galil", "weapon", "ar_galil"));
    catalog["zm_cosmodrome"] = array(
        menu_item("Thundergun", "weapon", "thundergun"),
        menu_item("Crossbow", "weapon", "special_crossbow"));
    catalog["zm_temple"] = array(
        menu_item("31-79 JGb215", "weapon", "shrink_ray"),
        menu_item("Crossbow", "weapon", "special_crossbow"));
    catalog["zm_moon"] = array(
        menu_item("Zap Guns", "weapon", "microwavegundw"),
        menu_item("Gersch Device", "weapon", "black_hole_bomb"),
        menu_item("QED", "weapon", "quantum_bomb"));
    return catalog;
}

function special_upgrade_catalog()
{
    catalog = array();
    catalog["zm_tomb"] = array(
        special_upgrade("Kagutsuchi's Blood (Fire)", "staff_fire_upgraded", "staff_fire"),
        special_upgrade("Ull's Arrow (Ice)", "staff_water_upgraded", "staff_water"),
        special_upgrade("Boreas' Fury (Wind)", "staff_air_upgraded", "staff_air"),
        special_upgrade("Kimat's Bite (Lightning)", "staff_lightning_upgraded", "staff_lightning"));
    catalog["zm_castle"] = array(
        special_upgrade("Fire Bow", "elemental_bow_demongate", "elemental_bow"),
        special_upgrade("Storm Bow", "elemental_bow_storm", "elemental_bow"),
        special_upgrade("Void Bow", "elemental_bow_rune_prison", "elemental_bow"),
        special_upgrade("Wolf Bow", "elemental_bow_wolf_howl", "elemental_bow"));
    catalog["zm_island"] = array(
        special_upgrade("Masamune", "hero_mirg2000_upgraded", "hero_mirg2000"));
    catalog["zm_zod"] = array(
        special_upgrade("Upgraded Li'l Arnies", "octobomb_upgraded", "octobomb"));
    catalog["zm_stalingrad"] = array(
        special_upgrade("Upgraded Monkey Bombs", "cymbal_monkey_upgraded", "cymbal_monkey"));
    catalog["zm_genesis"] = array(
        special_upgrade("Estoom-Oth", "idgun_genesis_0_upgraded", "idgun_genesis_0"),
        special_upgrade("Upgraded Li'l Arnies", "octobomb_upgraded", "octobomb"));
    return catalog;
}

function special_upgrade(label, weapon, base)
{
    item = menu_item(label, "weapon", weapon);
    item.base_weapon = base;
    return item;
}

function build_weapon_page(catalog)
{
    candidates = catalog[getdvarstring("mapname", "")];
    items = array();
    if (isdefined(candidates) && isdefined(level.zombie_weapons) && isdefined(level.weaponnone))
    {
        for (index = 0; index < candidates.size; index++)
        {
            item = candidates[index];
            if (isdefined(available_weapon(item.value, isdefined(item.base_weapon))))
                items[items.size] = item;
        }
    }
    items[items.size] = menu_item("Back", "back");
    return items;
}

function menu_item(label, action, value)
{
    item = spawnstruct();
    item.label = label;
    item.action = action;
    item.value = value;
    return item;
}

// A main page entry listed under a collapsible header in the mouse menu.
function group_item(group, label, page)
{
    item = menu_item(label, "page", page);
    item.group = group;
    return item;
}

function build_headings()
{
    headings = array();
    headings["main"] = "ZOMBIES  /  ADMIN MENU";
    headings["recovery"] = "POINTS AND RECOVERY";
    headings["perks"] = "PERK MENU";
    headings["armory"] = "ARMORY  /  EQUIP THE GUN TO SWAP";
    headings["map_armory"] = "MAP WEAPONS  /  EQUIP GUN TO SWAP";
    headings["special_upgrades"] = "SPECIAL WEAPON UPGRADES";
    headings["powerups"] = "POWERUP SPAWNER  /  DROP AT YOUR FEET";
    headings["rounds"] = "ROUND CONTROL  /  WHOLE MATCH";
    headings["practice"] = "GAMEPLAY CHEATS  /  YOUR PLAYER";
    headings["squad"] = "SQUAD SUPPORT";
    headings["match"] = "MAP MANAGEMENT";
    headings["hq"] = "HQ SETTINGS";
    headings["permissions"] = "PERMISSIONS";
    headings["maps"] = "CHANGE MAP";
    headings["players"] = "PLAYERS";
    headings["player_actions"] = "PLAYER ACTIONS";
    return headings;
}

function open_menu()
{
    self set_round_hud_visible(false);
    compact = getdvarint("midnight_menu_compact") == 1 || !isdefined(level.uiparent);
    if (isdefined(self.midnight_hud) && self.midnight_hud.compact != compact)
        self destroy_menu();

    if (!isdefined(self.midnight_hud))
    {
        trace_menu("hud_allocate_begin", "compact=" + compact);
        self.midnight_hud = self create_menu(compact);
        trace_menu("hud_allocate_end", "");
    }

    panel = self.midnight_hud;
    keyboard = getdvarint("midnight_menu_keyboard") == 1;
    mode = "panel";
    if (compact)
    {
        mode = "compact";
        self iprintln("Midnight Gaming | Melee: next | Use: select | Aim + Melee: back");
    }
    else if (!isdefined(panel.keyboard) || panel.keyboard != keyboard)
    {
        if (keyboard)
            panel.footer settext("Up / Down   Enter Select   Aim + Melee Back");
        else
            panel.footer settext("Melee Next  /  Use Select  /  Aim + Melee Back");
    }
    panel.keyboard = keyboard;
    panel.open = true;
    for (index = 0; index < panel.fixed_elements.size; index++)
    {
        elem = panel.fixed_elements[index];
        elem.alpha = elem.midnight_visible_alpha;
    }

    logprint("MIDNIGHT_MENU open map=" + getdvarstring("mapname") + " hud=" + mode + "\n");
}

function create_menu(compact)
{
    panel = spawnstruct();
    panel.compact = compact;
    panel.open = false;
    panel.rows = array();

    if (panel.compact)
    {
        panel.text = self menu_text("right", -231, 62, 1.05, (1, 1, 1));
        panel.fixed_elements = array(panel.text);
    }
    else
    {
        accent = (0.43, 0.80, 1);
        muted = (0.74, 0.82, 0.91);
        trace_menu("hud_build", "stage=shaders");
        panel.background = self menu_bar(-118, 44, 236, 206, (0.035, 0.052, 0.086), 0.94, 10);
        panel.border = self menu_bar(-118, 44, 236, 2, accent, 1, 11);
        panel.highlight = self menu_bar(-112, 96, 224, 19, (0.13, 0.28, 0.43), 0.96, 11);
        trace_menu("hud_build", "stage=heading");
        panel.title = self menu_text("center", -106, 52, 1.35, accent);
        panel.title settext("MIDNIGHT GAMING");
        panel.heading = self menu_text("center", -106, 73, 0.96, muted);
        panel.position = self menu_text("center", 87, 73, 0.96, accent);
        trace_menu("hud_build", "stage=rows");
        panel.labels = array();
        for (row = 0; row < 6; row++)
            panel.rows[row] = self menu_text("center", -103, 98 + row * 21, 1.10, (1, 1, 1));
        panel.footer = self menu_text("center", -106, 234, 0.96, muted);
        panel.fixed_elements = array(panel.background, panel.border, panel.highlight,
            panel.title, panel.heading, panel.position, panel.footer);
    }
    return panel;
}

function menu_heading(nav, items)
{
    page = nav.page;
    heading = level.midnight_headings[page];
    if (page == "confirm")
    {
        heading = nav.pending.label;
        if (nav.pending.action == "kick_player")
            heading = "KICK PLAYER " + (nav.player.slot + 1);
    }
    else if (page == "player_actions")
        heading = nav.player.label;
    else if (page == "players" && items.size == 1)
        heading = "NO OTHER PLAYERS";
    else if (page == "maps" && items.size == 1)
        heading = "NO OTHER MAPS ENABLED";
    else if (page == "map_armory" && items.size == 1)
        heading = "NO MAP WEAPONS AVAILABLE";
    else if (page == "special_upgrades" && items.size == 1)
        heading = "NO SPECIAL UPGRADES AVAILABLE";
    return heading;
}

function draw_menu(nav)
{
    if (self mouse_open())
    {
        self push_mouse(nav);
        return;
    }

    page = nav.page;
    items = self menu_items(nav);
    if (nav.selection >= items.size)
        nav.selection = items.size - 1;
    nav.shown = items;
    nav.signature = self items_signature(items);
    selection = nav.selection;
    trace_menu("draw_begin", "page=" + page + " row=" + (selection + 1));
    heading = self menu_heading(nav, items);

    panel = self.midnight_hud;
    position = (selection + 1) + "/" + items.size;
    if (panel.compact)
    {
        text = heading + "\n" + position + "  " + self menu_label(items[selection]);
        if (!isdefined(panel.last_text) || panel.last_text != text)
        {
            panel.text settext(text);
            panel.last_text = text;
        }
        trace_menu("draw_end", "page=" + page + " row=" + (selection + 1));
        return;
    }

    active_row = selection % panel.rows.size;
    start = selection - active_row;
    if (!isdefined(panel.last_heading) || panel.last_heading != heading)
    {
        panel.heading settext(heading);
        panel.last_heading = heading;
    }
    if (!isdefined(panel.last_position) || panel.last_position != position)
    {
        panel.position settext(position);
        panel.last_position = position;
    }
    panel.highlight.y = 96 + active_row * 21;
    for (row = 0; row < panel.rows.size; row++)
    {
        index = start + row;
        if (index < items.size)
        {
            label = self menu_label(items[index]);
            if (!isdefined(panel.labels[row]) || panel.labels[row] != label)
            {
                panel.rows[row] settext(label);
                panel.labels[row] = label;
            }
            panel.rows[row].alpha = 1;
        }
        else
            panel.rows[row].alpha = 0;
    }
    trace_menu("draw_end", "page=" + page + " row=" + (selection + 1));
}

function menu_label(item)
{
    label = item.label;
    if (item.action == "setting" || item.action == "round_hud")
    {
        enabled = self round_hud_enabled();
        if (item.action == "setting")
            enabled = self practice_enabled(item.value);
        if (enabled)
            label += " [ON]";
        else
            label += " [OFF]";
    }

    return label;
}

function close_menu()
{
    self close_mouse_menu();
    panel = self.midnight_hud;
    if (!isdefined(panel) || !panel.open)
        return;

    trace_menu("close_begin", "");
    panel.open = false;
    for (index = 0; index < panel.fixed_elements.size; index++)
        panel.fixed_elements[index].alpha = 0;
    for (row = 0; row < panel.rows.size; row++)
        panel.rows[row].alpha = 0;
    trace_menu("close_end", "");
}

function destroy_menu()
{
    self close_mouse_menu();
    panel = self.midnight_hud;
    if (!isdefined(panel))
        return;

    trace_menu("hud_destroy_begin", "");
    self.midnight_hud = undefined;
    for (index = 0; index < panel.fixed_elements.size; index++)
        panel.fixed_elements[index] destroy();
    for (row = 0; row < panel.rows.size; row++)
        panel.rows[row] destroy();
    trace_menu("hud_destroy_end", "");
}

// Mouse menu. The client script (client/lp_midnight) draws it; the server
// decides what is listed and runs every click. Turn off: set midnight_menu_mouse 0
// Server to client: "^0MM|" print lines. Client to server: "mm:" menu responses.
function mouse_open()
{
    return isdefined(self.midnight_mouse_open) && self.midnight_mouse_open;
}

function open_mouse_menu(nav, plugin_window)
{
    if (getdvarstring("midnight_menu_mouse", "1") != "1")
        return false;

    self set_round_hud_visible(false);
    self.midnight_mouse_ready = false;
    self.midnight_mouse_queue = array();
    if (!isdefined(self.midnight_mouse_gen))
        self.midnight_mouse_gen = 0;
    self thread mouse_response_watch();
    wait(0.05);
    self mouse_print("OPEN");
    logprint("MIDNIGHT_MOUSE open_sent\n");

    for (tries = 0; tries < 30 && !self.midnight_mouse_ready; tries++)
        wait(0.05);

    if (!self.midnight_mouse_ready || !self menu_available())
    {
        logprint("MIDNIGHT_MOUSE fallback ready=" + self.midnight_mouse_ready + "\n");
        self notify("midnight_mouse_closed");
        self mouse_print("CLOSE");
        return false;
    }

    self.midnight_mouse_open = true;
    self thread mouse_points_watch();
    self mouse_protect();
    self zm_utility::increment_ignoreme();

    // A plugin window draws its own pages.
    if (isdefined(plugin_window))
        return true;

    categories = self mouse_categories();
    if (categories.size > 0)
        self menu_enter(nav, categories[0].value);
    else
        self push_mouse(nav);

    logprint("MIDNIGHT_MENU open map=" + getdvarstring("mapname") + " hud=mouse\n");
    return true;
}

// Shows another plugin's pages in the mouse window. Returns false if this player
// cannot get the mouse menu right now. midnight_window_open is set until closed.
//   tabs: left column entries, each with .id and .label
//   get_page: self [[get_page]](id) returns a struct with .heading and .rows
//   row: .label, plus .page (id of a sub page; .replace swaps the current sub
//   page instead of going deeper) or .select (self [[select]](), given .value if set;
//        .refresh redraws the page afterwards; .close shuts the window)
//        .options: right-click entries, each with .label and .select (and .value)
function open_plugin_window(tabs, get_page)
{
    if (isdefined(self.midnight_window_open) || self mouse_open() || !self can_use_menu() ||
        (isdefined(self.midnight_hud) && self.midnight_hud.open) ||
        (isdefined(self.lp_menu_open) && self.lp_menu_open) ||
        isdefined(level.midnight_map_vote_pending))
        return false;

    self.midnight_window_open = true;
    if (!(self open_mouse_menu(undefined, true)))
    {
        self.midnight_window_open = undefined;
        return false;
    }

    self thread plugin_window_loop(tabs, get_page);
    return true;
}

function plugin_window_loop(tabs, get_page)
{
    self endon("disconnect");

    tab = tabs[0].id;
    stack = array(); // open sub pages, deepest last
    rows = self push_plugin_page(tabs, tab, stack, get_page);
    previous_melee = self meleebuttonpressed();
    while (self mouse_open() && self can_use_menu() && !isdefined(level.midnight_map_vote_pending) &&
        !(isdefined(self.lp_menu_open) && self.lp_menu_open))
    {
        melee = self meleebuttonpressed();
        if (melee && !previous_melee)
            break;
        previous_melee = melee;

        self mouse_protect();
        queue = self.midnight_mouse_queue;
        self.midnight_mouse_queue = array();
        for (index = 0; index < queue.size && self mouse_open(); index++)
        {
            parts = strtok(queue[index], ":");
            redraw = false;
            if (queue[index] == "close")
                self close_mouse_menu();
            else if (queue[index] == "back" && stack.size > 0)
            {
                stack[stack.size - 1] = undefined;
                redraw = true;
            }
            else if (parts.size == 2 && parts[0] == "cat")
            {
                for (entry = 0; entry < tabs.size; entry++)
                {
                    if (tabs[entry].id == parts[1])
                    {
                        tab = parts[1];
                        stack = array();
                        redraw = true;
                    }
                }
            }
            else if (parts.size == 3 && parts[0] == "row" && self mouse_gen_ok(int(parts[1])))
            {
                row = int(parts[2]);
                if (row >= 0 && row < rows.size)
                {
                    if (isdefined(rows[row].page))
                    {
                        if (isdefined(rows[row].replace) && stack.size > 0)
                            stack[stack.size - 1] = rows[row].page;
                        else
                            stack[stack.size] = rows[row].page;
                        redraw = true;
                    }
                    else if (isdefined(rows[row].select))
                    {
                        if (isdefined(rows[row].value))
                            self [[rows[row].select]](rows[row].value);
                        else
                            self [[rows[row].select]]();
                        if (isdefined(rows[row].close))
                            self close_mouse_menu();
                        else if (isdefined(rows[row].refresh))
                            redraw = true;
                    }
                }
            }

            // A right-click option: ctx:gen:row:option
            if (parts.size == 4 && parts[0] == "ctx" && self mouse_gen_ok(int(parts[1])))
            {
                row = int(parts[2]);
                pick = int(parts[3]);
                if (row >= 0 && row < rows.size && isdefined(rows[row].options) &&
                    pick >= 0 && pick < rows[row].options.size)
                {
                    option = rows[row].options[pick];
                    if (isdefined(option.value))
                        self [[option.select]](option.value);
                    else
                        self [[option.select]]();
                    if (isdefined(option.close))
                        self close_mouse_menu();
                    else
                        redraw = true;
                }
            }

            if (redraw)
                rows = self push_plugin_page(tabs, tab, stack, get_page);
        }
        self util::waittill_any_timeout(0.05, "midnight_mouse_input");
    }

    self close_mouse_menu();
    self.midnight_window_open = undefined;
}

// Sends one plugin page and returns its rows.
function push_plugin_page(tabs, tab, stack, get_page)
{
    id = tab;
    back = 0;
    if (stack.size > 0)
    {
        id = stack[stack.size - 1];
        back = 1;
    }
    page = self [[get_page]](id);

    signature = "plugin/" + tab + "/" + id;
    for (index = 0; index < page.rows.size; index++)
        signature += "/" + page.rows[index].label;
    self mouse_note_page(signature, self.midnight_mouse_gen);

    self.midnight_mouse_gen++;
    if (self.midnight_mouse_gen > 9999)
        self.midnight_mouse_gen = 1;

    body = self.midnight_mouse_gen + "~" + tab + "~" + back + "~" + mouse_clean(page.heading);
    for (index = 0; index < tabs.size; index++)
        body += "~C|" + tabs[index].id + "|" + mouse_clean(tabs[index].label) + "|";
    for (index = 0; index < page.rows.size; index++)
        body += "~R|" + index + "|" + mouse_clean(page.rows[index].label);
    // D|row|title|current|next|cost|button|description|stats|upgrade button|second upgrade button describes a row on a card at the right.
    for (index = 0; index < page.rows.size; index++)
    {
        card = page.rows[index].card;
        if (!isdefined(card))
            continue;
        cost = "";
        if (isdefined(card.cost))
            cost = card.cost;
        button = "";
        if (isdefined(card.button))
            button = card.button;
        desc = "";
        if (isdefined(card.desc))
            desc = card.desc;
        stats = "";
        if (isdefined(card.stats))
            stats = card.stats;
        upgrade = "";
        if (isdefined(card.upgrade))
            upgrade = card.upgrade;
        upgrade2 = "";
        if (isdefined(card.upgrade2))
            upgrade2 = card.upgrade2;
        body += "~D|" + index + "|" + mouse_clean(card.title) + "|" + mouse_clean(card.current) + "|" + mouse_clean(card.next) + "|" + mouse_clean(cost) + "|" + mouse_clean(button) + "|" + mouse_clean_long(desc) + "|" + mouse_clean_long(stats) + "|" + mouse_clean(upgrade) + "|" + mouse_clean(upgrade2);
    }
    for (index = 0; index < page.rows.size; index++)
    {
        if (!isdefined(page.rows[index].options))
            continue;
        for (pick = 0; pick < page.rows[index].options.size; pick++)
            body += "~X|" + index + "|" + pick + "|" + mouse_clean(page.rows[index].options[pick].label);
    }

    self mouse_send(body);
    return page.rows;
}

// Controls stay frozen and the player cannot be hurt while the menu is up.
function mouse_protect()
{
    self freezecontrols(true);
    was_invulnerable = self enableinvulnerability();
    if (!isdefined(was_invulnerable) || !was_invulnerable)
        self.midnight_mouse_invulnerable = true;
}

function close_mouse_menu()
{
    if (!self mouse_open())
        return;

    self.midnight_mouse_open = false;
    self notify("midnight_mouse_closed");
    self mouse_print("CLOSE");
    self freezecontrols(false);
    self zm_utility::decrement_ignoreme();
    // Leave practice God Mode alone.
    if (isdefined(self.midnight_mouse_invulnerable) && !self practice_enabled("god_mode"))
        self disableinvulnerability();
    self.midnight_mouse_invulnerable = undefined;
}

function mouse_response_watch()
{
    self endon("disconnect");
    self endon("midnight_mouse_closed");

    for (;;)
    {
        self waittill("menuresponse", menu, response);
        if (isdefined(response) && getdvarstring("midnight_trace", "0") == "1")
            logprint("MIDNIGHT_MOUSE response " + response + "\n");
        if (!isdefined(response) || response.size < 4 || getsubstr(response, 0, 3) != "mm:")
            continue;

        token = getsubstr(response, 3, response.size);
        if (token == "ready")
            self.midnight_mouse_ready = true;
        else
        {
            self.midnight_mouse_queue[self.midnight_mouse_queue.size] = token;
            // Wakes the window loop now instead of at its next check.
            self notify("midnight_mouse_input");
        }
    }
}

function mouse_tick(nav)
{
    self mouse_protect();
    queue = self.midnight_mouse_queue;
    self.midnight_mouse_queue = array();

    for (index = 0; index < queue.size; index++)
    {
        if (!self mouse_open())
            return;
        self mouse_handle(nav, queue[index]);
    }
}

function mouse_handle(nav, token)
{
    if (token == "close")
    {
        self close_menu();
        return;
    }
    if (token == "back")
    {
        if (nav.parents.size > 1)
            self menu_back(nav);
        return;
    }

    parts = strtok(token, ":");
    if (parts.size == 2 && parts[0] == "cat")
    {
        // Only categories this player may see are accepted.
        categories = self mouse_categories();
        for (index = 0; index < categories.size; index++)
        {
            if (categories[index].value == parts[1])
            {
                reset_nav(nav);
                self menu_enter(nav, parts[1]);
                return;
            }
        }
    }
    else if (parts.size == 3 && parts[0] == "row")
    {
        // Ignore clicks on a list that has since been replaced.
        if (!(self mouse_gen_ok(int(parts[1]))))
            return;
        row = int(parts[2]);
        if (row >= 0 && row < nav.shown.size)
            self menu_activate(nav, nav.shown[row]);
    }
}

// The left side: every main page entry this player is allowed to open.
function mouse_categories()
{
    categories = array();
    main = level.midnight_pages["main"];
    for (index = 0; index < main.size; index++)
    {
        if (main[index].action == "page" && self item_allowed(main[index]))
            categories[categories.size] = main[index];
    }
    return categories;
}

function push_mouse(nav)
{
    items = self menu_items(nav);
    nav.shown = items;
    nav.signature = self items_signature(items);
    self mouse_note_page("main/" + nav.page + "/" + nav.signature, self.midnight_mouse_gen);

    self.midnight_mouse_gen++;
    if (self.midnight_mouse_gen > 9999)
        self.midnight_mouse_gen = 1;

    category = nav.page;
    if (nav.parents.size > 1)
        category = nav.parents[1].page;
    back = 0;
    if (nav.parents.size > 1 && nav.page != "confirm")
        back = 1;

    heading = "NO ACCESS";
    if (nav.page != "main")
        heading = self menu_heading(nav, items);

    body = self.midnight_mouse_gen + "~" + category + "~" + back + "~" + mouse_clean(heading);

    categories = self mouse_categories();
    group = "";
    for (index = 0; index < categories.size; index++)
    {
        own = "";
        if (isdefined(categories[index].group))
            own = mouse_clean(categories[index].group);
        // A header goes out only ahead of an entry this player can see.
        if (own != "" && own != group)
            body += "~G|" + own;
        group = own;
        body += "~C|" + categories[index].value + "|" + mouse_clean(categories[index].label) + "|" + own;
    }

    for (index = 0; index < items.size && nav.page != "main"; index++)
    {
        // The window has its own Back button; the confirm page keeps Cancel.
        if (items[index].action == "back" && nav.page != "confirm")
            continue;
        body += "~R|" + index + "|" + mouse_clean(self menu_label(items[index]));
    }

    self mouse_send(body);
}

// Print lines are length limited, so a page is sent in numbered pieces.
// Several pieces go out each server frame (midnight_mouse_burst, default 4, 1 to 8), because the
// client draws a page only once every piece is in. One piece a frame made a full page take
// over half a second. Set it to 1 for the old pace if a client ever misses pieces.
function mouse_send(body)
{
    limit = 160;
    count = int((body.size + limit - 1) / limit);
    gen = self.midnight_mouse_gen;
    burst = getdvarint("midnight_mouse_burst", 4);
    if (burst < 1)
        burst = 1;
    if (burst > 8)
        burst = 8;

    for (index = 0; index < count; index++)
    {
        start = index * limit;
        end = start + limit;
        if (end > body.size)
            end = body.size;
        self mouse_print("PG|" + gen + "|" + (index + 1) + "/" + count + "|" + getsubstr(body, start, end));
        if ((index + 1) % burst == 0 && index + 1 < count)
            wait(0.05);
    }
}

// A click on the page before the newest one still counts when the list is the same
// (a redraw after a purchase), so fast clicks are not thrown away while it is being sent.
function mouse_gen_ok(gen)
{
    if (gen == self.midnight_mouse_gen)
        return true;
    return isdefined(self.midnight_mouse_prev_gen) && gen == self.midnight_mouse_prev_gen;
}

// Called as a new page is about to be sent, with the generation it replaces.
function mouse_note_page(signature, old_gen)
{
    self.midnight_mouse_prev_gen = -1;
    if (isdefined(self.midnight_mouse_sig) && self.midnight_mouse_sig == signature)
        self.midnight_mouse_prev_gen = old_gen;
    self.midnight_mouse_sig = signature;
}

// Keeps the points beside the window title current while the mouse window is open.
function mouse_points_watch()
{
    self endon("disconnect");
    self endon("midnight_mouse_closed");

    // Also sent once a second when the points do not change: the client closes a window the
    // server has stopped talking to, and tells the server to close one it no longer shows.
    last = -1;
    ticks = 0;
    while (self mouse_open())
    {
        ticks++;
        if (isdefined(self.score) && (self.score != last || ticks >= 4))
        {
            last = self.score;
            ticks = 0;
            self mouse_print("PT|" + last);
        }
        wait(0.25);
    }
}

function mouse_print(token)
{
    self iprintln("^0MM|" + token);
}

// Remove the characters the packet format uses, including from player names.
// Like mouse_clean, for longer text.
function mouse_clean_long(text)
{
    text = "" + text;
    out = "";
    for (index = 0; index < text.size && out.size < 200; index++)
    {
        letter = text[index];
        if (letter == "~" || letter == "|" || letter == "^")
            out += " ";
        else if (letter == "&")
            out += "and";
        else
            out += letter;
    }
    return out;
}

function mouse_clean(text)
{
    text = "" + text;
    out = "";
    for (index = 0; index < text.size && out.size < 48; index++)
    {
        letter = text[index];
        if (letter == "~" || letter == "|" || letter == "^")
            out += " ";
        else if (letter == "&")
            out += "and";
        else
            out += letter;
    }
    return out;
}

// Some maps ship their own font, which draws wider than the normal one. Text is made
// smaller there. Change it with: set midnight_ui_scale_supermario 0.8
function ui_scale()
{
    if (tolower(getdvarstring("mapname")) == "zm_supermario64")
    {
        scale = getdvarfloat("midnight_ui_scale_supermario", 0.8);
        if (scale < 0.3)
            scale = 0.3;
        if (scale > 1)
            scale = 1;
        return scale;
    }
    return 1;
}

function menu_text(horizontal, x, y, scale, color)
{
    elem = self menu_element(horizontal, x, y, color, 1, 12);
    elem.font = "default";
    elem.fontscale = scale * ui_scale();
    return elem;
}

function menu_bar(x, y, width, height, color, alpha, sort)
{
    elem = self menu_element("center", x, y, color, alpha, sort);
    elem setshader("white", width, height);
    return elem;
}

function menu_element(horizontal, x, y, color, alpha, sort)
{
    // Leaf HUD elements use screen coordinates and need no shared HUD parent.
    elem = newclienthudelem(self);
    elem.alignx = "left";
    elem.aligny = "top";
    elem.horzalign = horizontal;
    elem.vertalign = "top";
    elem.x = x;
    elem.y = y;
    elem.color = color;
    elem.alpha = 0;
    elem.midnight_visible_alpha = alpha;
    elem.sort = sort;
    elem.archived = false;
    elem.hidewheninmenu = true;
    return elem;
}

function round_hud_enabled()
{
    return isdefined(self.midnight_round_hud) && self.midnight_round_hud.enabled;
}

function set_round_hud_enabled(enabled)
{
    if (enabled && !isdefined(self.midnight_round_hud))
        self.midnight_round_hud = self create_round_hud();
    if (!isdefined(self.midnight_round_hud))
        return;

    self.midnight_round_hud.enabled = enabled;
    if (!enabled)
        self set_round_hud_visible(false);
    trace_menu("round_hud", "enabled=" + enabled);
}

function create_round_hud()
{
    panel = spawnstruct();
    panel.enabled = false;
    panel.visible = false;
    label_color = (0.74, 0.82, 0.91);
    value_color = (0.75, 0.90, 1);
    enemy_label = self menu_text("left", 18, 29, 1, label_color);
    enemy_label settext("Active enemies");
    round_label = self menu_text("left", 18, 43, 1, label_color);
    round_label settext("Round time");
    match_label = self menu_text("left", 18, 57, 1, label_color);
    match_label settext("Match time");
    panel.enemies = self menu_text("left", 98, 29, 1, value_color);
    panel.round_clock = self create_round_hud_clock(43, value_color);
    panel.match_clock = self create_round_hud_clock(57, value_color);
    panel.elements = array(enemy_label, round_label, match_label, panel.enemies,
        panel.round_clock.minutes, panel.round_clock.separator, panel.round_clock.seconds_tens, panel.round_clock.seconds_ones,
        panel.match_clock.minutes, panel.match_clock.separator, panel.match_clock.seconds_tens, panel.match_clock.seconds_ones);
    return panel;
}

function create_round_hud_clock(y, color)
{
    clock = spawnstruct();
    clock.minutes = self menu_text("left", 113, y, 1, color);
    clock.minutes.alignx = "right";
    clock.separator = self menu_text("left", 114, y, 1, color);
    clock.separator settext(":");
    clock.seconds_tens = self menu_text("left", 120, y, 1, color);
    clock.seconds_ones = self menu_text("left", 127, y, 1, color);
    return clock;
}

function set_round_hud_visible(visible)
{
    panel = self.midnight_round_hud;
    if (!isdefined(panel) || panel.visible == visible)
        return;

    panel.visible = visible;
    alpha = 0;
    if (visible)
        alpha = 1;
    for (index = 0; index < panel.elements.size; index++)
        panel.elements[index].alpha = alpha;
}

function destroy_round_hud()
{
    panel = self.midnight_round_hud;
    if (!isdefined(panel))
        return;

    self.midnight_round_hud = undefined;
    for (index = 0; index < panel.elements.size; index++)
        panel.elements[index] destroy();
}

function update_round_hud()
{
    visible = isdefined(self.sessionstate) && self.sessionstate == "playing" &&
        !(isdefined(self.midnight_hud) && self.midnight_hud.open) && !(self mouse_open()) &&
        !isdefined(level.midnight_map_vote_pending) && !isdefined(level.midnight_map_transition_pending) &&
        isdefined(level.n_gameplay_start_time) && isdefined(level.zombie_team);
    if (!visible)
    {
        self set_round_hud_visible(false);
        return;
    }

    panel = self.midnight_round_hud;
    enemies = zombie_utility::get_current_zombie_count();
    if (!isdefined(panel.enemy_count) || panel.enemy_count != enemies)
    {
        panel.enemies setvalue(enemies);
        panel.enemy_count = enemies;
    }
    now = gettime();
    round_end = now;
    if (isdefined(level.midnight_round_clock_end))
        round_end = level.midnight_round_clock_end;
    update_round_hud_clock(panel.round_clock, level.midnight_round_clock_start, round_end);
    update_round_hud_clock(panel.match_clock, level.n_gameplay_start_time, now);
    self set_round_hud_visible(true);
}

function update_round_hud_clock(clock, start, end)
{
    seconds = 0;
    if (isdefined(start) && end > start)
        seconds = int((end - start) / 1000);
    if (isdefined(clock.seconds) && clock.seconds == seconds)
        return;

    clock.seconds = seconds;
    remainder = seconds % 60;
    clock.minutes setvalue(int(seconds / 60));
    clock.seconds_tens setvalue(int(remainder / 10));
    clock.seconds_ones setvalue(remainder % 10);
}

function apply_item(item)
{
    switch (item.action)
    {
        case "hq":
            self apply_hq(item.value);
            break;
        case "points":
            self zm_score::add_to_player_score(item.value, false);
            self iprintln(item.label);
            break;
        case "team_points":
            players = getplayers();
            for (index = 0; index < players.size; index++)
            {
                player = players[index];
                if (player can_use_menu())
                    player zm_score::add_to_player_score(item.value, false);
            }
            self iprintln("Awarded points to living players");
            break;
        case "team_support":
            self apply_squad_support(item);
            break;
        case "team_revive":
            self revive_squad();
            break;
        case "heal":
            self.health = self.maxhealth;
            self iprintln("Health restored");
            break;
        case "ammo":
            self refill_primary_ammo();
            self iprintln("Primary ammo refilled");
            break;
        case "grenades":
            self refill_carried_grenades();
            self iprintln("Carried grenades refilled");
            break;
        case "setting":
            self toggle_practice(item.value);
            break;
        case "round_hud":
            self set_round_hud_enabled(!self round_hud_enabled());
            break;
        case "reset_practice":
            self clear_practice();
            self set_round_hud_enabled(false);
            self iprintln("Practice settings reset");
            break;
        case "match_status":
            if (isdefined(level.round_number) && isdefined(self.score) && isdefined(self.num_perks))
                self iprintln("Round " + level.round_number + "  /  Score " + self.score + "  /  Perks " + self.num_perks);
            break;
        case "server_status":
            players = getplayers();
            round = 0;
            if (isdefined(level.round_number))
                round = level.round_number;
            self iprintln(getdvarstring("mapname", "") + " / Round " + round + " / Players " + players.size);
            break;
        case "perk":
            if (self grant_perk(item.value))
                self iprintln("Granted " + item.label);
            else
                self iprintln("Perk already owned or unavailable");
            break;
        case "all_perks":
            self grant_supported_perks();
            self iprintln("Granted missing supported perks");
            break;
        case "weapon":
            self grant_weapon(item);
            break;
        case "upgrade":
            self upgrade_weapon();
            break;
        case "drop":
            self drop_powerup(item);
            break;
    }
}

function grant_supported_perks()
{
    perks = level.midnight_pages["perks"];
    for (index = 0; index < perks.size; index++)
    {
        item = perks[index];
        if (item.action == "perk")
            self grant_perk(item.value);
    }
}

// The headquarters plugin does the work.
function apply_hq(choice)
{
    if (!isdefined(level.hq_place))
        return;

    switch (choice)
    {
        case "place":
            // The ghost needs the player free to aim.
            self close_menu();
            [[level.hq_place]](self);
            break;
        case "list":
            // The list opens in its own window once this menu has closed.
            self close_menu();
            if (isdefined(level.hq_list))
                [[level.hq_list]](self);
            break;
        case "rotate": [[level.hq_rotate]](self); break;
        case "remove": [[level.hq_remove]](self); break;
    }
}

function apply_squad_support(item)
{
    players = getplayers();
    for (index = 0; index < players.size; index++)
    {
        player = players[index];
        if (!player can_use_menu())
            continue;
        switch (item.value)
        {
            case "heal":
                player.health = player.maxhealth;
                break;
            case "resupply":
                player refill_primary_ammo();
                player refill_carried_grenades();
                break;
            case "ammo":
                player refill_primary_ammo();
                break;
            case "grenades":
                player refill_carried_grenades();
                break;
            case "jugg":
                player grant_perk("specialty_armorvest");
                break;
        }
    }
    self iprintln("Squad support applied to living players");
}

function practice_enabled(setting)
{
    return isdefined(self.midnight_practice) &&
        isdefined(self.midnight_practice[setting]) && self.midnight_practice[setting];
}

function revive_squad()
{
    players = getplayers();
    revived = 0;
    for (index = 0; index < players.size; index++)
    {
        player = players[index];
        if (self request_teammate_revive(player))
            revived++;
    }
    if (revived > 0)
        self iprintln("Sent help to " + revived + " downed teammates");
    else
        self iprintln("No teammates are down");
}

function request_teammate_revive(player)
{
    if (player == self || !isdefined(player.team) || player.team != self.team ||
        !isdefined(player.sessionstate) || player.sessionstate != "playing" ||
        !player laststand::player_is_in_laststand())
        return false;
    player notify("remote_revive", self);
    return true;
}

function toggle_practice(setting)
{
    enabled = !self practice_enabled(setting);
    if (!isdefined(self.midnight_practice))
        self.midnight_practice = array();
    self.midnight_practice[setting] = enabled;

    switch (setting)
    {
        case "camera":
            self setclientthirdperson(enabled);
            break;
        case "god_mode":
            if (enabled)
                self maintain_god_mode();
            else
                self release_god_mode();
            break;
        case "ignore_zombies":
            if (enabled)
                self zm_utility::increment_ignoreme();
            else
                self zm_utility::decrement_ignoreme();
            break;
    }
}

function maintain_practice()
{
    if (self practice_enabled("god_mode"))
        self maintain_god_mode();
    reserve = self practice_enabled("auto_ammo");
    magazine = self practice_enabled("auto_magazine");
    if (reserve || magazine)
        self refill_primary_ammo(reserve, magazine);
    if (self practice_enabled("auto_grenades"))
        self refill_carried_grenades();
    if (self practice_enabled("auto_heal") && self.health < self.maxhealth)
        self.health = self.maxhealth;
}

function clear_practice()
{
    if (!isdefined(self.midnight_practice))
        return;

    self release_god_mode();
    if (self practice_enabled("ignore_zombies"))
        self zm_utility::decrement_ignoreme();
    if (self practice_enabled("camera") && self can_use_menu())
        self setclientthirdperson(0);
    self.midnight_practice = undefined;
}

function maintain_god_mode()
{
    // Don't go by the previous state: the mouse menu's own protection counts
    // as invulnerable, and God Mode still has to be released afterwards.
    self enableinvulnerability();
    self.midnight_owns_invulnerability = true;
}

function release_god_mode()
{
    if (!isdefined(self.midnight_owns_invulnerability))
        return;

    self.midnight_owns_invulnerability = undefined;
    // The open mouse menu keeps you protected; closing it ends the protection.
    if (self mouse_open())
        self.midnight_mouse_invulnerable = true;
    else if (self can_use_menu())
        self disableinvulnerability();
}

function refill_primary_ammo(reserve, magazine)
{
    auto_reserve = isdefined(reserve) && reserve;
    auto_magazine = isdefined(magazine) && magazine;
    primaries = self getweaponslistprimaries();
    for (index = 0; index < primaries.size; index++)
    {
        weapon = primaries[index];
        if (zm_utility::is_hero_weapon(weapon) ||
            (isdefined(level.zombie_weapons_no_max_ammo) &&
             isdefined(level.zombie_weapons_no_max_ammo[weapon.name])))
            continue;

        if (!auto_reserve && !auto_magazine)
        {
            self givemaxammo(weapon);
            continue;
        }
        if (auto_reserve && isdefined(weapon.maxammo) && weapon.maxammo > 0 &&
            (self getweaponammostock(weapon)) < weapon.maxammo)
            self setweaponammostock(weapon, weapon.maxammo);
        if (auto_magazine && isdefined(weapon.clipsize) && weapon.clipsize > 0 &&
            (self getweaponammoclip(weapon)) < weapon.clipsize)
            self setweaponammoclip(weapon, weapon.clipsize);
    }
}

function refill_carried_grenades()
{
    self refill_grenade(self zm_utility::get_player_lethal_grenade());
    self refill_grenade(self zm_utility::get_player_tactical_grenade());
}

function refill_grenade(weapon)
{
    if (isdefined(weapon) && weapon != level.weaponnone && self hasweapon(weapon))
        self givemaxammo(weapon);
}

function grant_perk(perk)
{
    if (!isdefined(self.num_perks) || self hasperk(perk))
        return false;
    if (getdvarstring("mapname") != "zm_tomb" &&
        (!isdefined(level._custom_perks) || !isdefined(level._custom_perks[perk]) ||
         !isdefined(level._custom_perks[perk].clientfield_set)))
        return false;

    self zm_perks::give_perk(perk, false);
    return true;
}

function available_weapon(name, allow_upgrade)
{
    weapon = getweapon(name);
    if (!isdefined(weapon) || weapon == level.weaponnone)
        return undefined;
    if (zm_weapons::is_weapon_included(weapon) ||
        (isdefined(allow_upgrade) && allow_upgrade && isdefined(level.zombie_weapons) &&
         isdefined(level.zombie_weapons_upgraded) &&
         zm_weapons::is_weapon_or_base_included(weapon)))
        return weapon;
    return undefined;
}

function grant_weapon(item)
{
    trace_menu("weapon_begin", "weapon=" + item.value);
    special = isdefined(item.base_weapon);
    weapon = available_weapon(item.value, special);
    if (!isdefined(weapon))
    {
        trace_menu("weapon_rejected", "weapon=" + item.value + " reason=unavailable");
        self iprintln("Weapon unavailable on this map");
        return;
    }
    if ((special && self hasweapon(weapon, true)) || self zm_weapons::has_weapon_or_upgrade(weapon))
    {
        trace_menu("weapon_rejected", "weapon=" + item.value + " reason=already_carried");
        self iprintln("Weapon already carried");
        return;
    }

    base = undefined;
    ignore_player = undefined;
    if (special)
    {
        if (!self zm_weapons::player_can_use_content(weapon))
        {
            trace_menu("weapon_rejected", "weapon=" + item.value + " reason=content");
            self iprintln("Weapon content unavailable");
            return;
        }
        base = available_weapon(item.base_weapon);
        ignore_player = self;
    }
    if (weapon_quota_reached(weapon, ignore_player) ||
        (isdefined(base) && base != weapon && weapon_quota_reached(base, ignore_player)))
    {
        trace_menu("weapon_rejected", "weapon=" + item.value + " reason=map_limit");
        self iprintln("This weapon has reached the map's limit");
        return;
    }

    primaries = self getweaponslistprimaries();
    held = self getcurrentweapon();
    offhand = zm_utility::is_offhand_weapon(weapon);
    replacing = undefined;
    holding_primary = false;
    for (index = 0; index < primaries.size; index++)
    {
        if (isdefined(base) && primaries[index].rootweapon == base.rootweapon)
            replacing = primaries[index];
        if (primaries[index] == held)
            holding_primary = true;
    }
    full = primaries.size >= self zm_utility::get_player_weapon_limit(self);
    if (!offhand && !isdefined(replacing) && !holding_primary &&
        full)
    {
        trace_menu("weapon_rejected", "weapon=" + item.value + " reason=hold_primary");
        self iprintln("Hold the primary gun you want to replace");
        return;
    }

    trace_menu("weapon_give_begin", "weapon=" + item.value);
    if (special && !offhand)
    {
        if (!isdefined(replacing) && full)
            replacing = held;
        self give_exact_upgrade(item, weapon, replacing);
        return;
    }
    if (isdefined(replacing))
        self zm_weapons::weapon_take(replacing);
    self zm_weapons::weapon_give(weapon, isdefined(replacing), false);
    trace_menu("weapon_give_end", "weapon=" + item.value);
    if (special)
        self thread verify_upgrade_grant(item, weapon);
    else
        self iprintln("Granted " + item.label);
}

function give_exact_upgrade(item, weapon, replacing)
{
    trace_menu("special_grant_exact", "weapon=" + weapon.name);
    revive = undefined;
    if (getdvarstring("mapname", "") == "zm_tomb" && issubstr(item.value, "staff_"))
    {
        revive = getweapon("staff_revive");
        if (!isdefined(revive) || revive == level.weaponnone)
        {
            trace_menu("special_grant_failed", "weapon=" + weapon.name + " stage=revive_lookup");
            self iprintln("Staff revive ability is unavailable");
            return;
        }
    }
    if (isdefined(replacing))
    {
        old_clip = self getweaponammoclip(replacing);
        old_stock = self getweaponammostock(replacing);
        self zm_weapons::weapon_take(replacing);
    }

    // Quest pickups give the exact variant without routing it through weapon kits.
    self giveweapon(weapon);
    failure_stage = "";
    if (!self hasweapon(weapon, true))
        failure_stage = "give";
    else if (isdefined(revive) && !self hasweapon(revive))
    {
        // Origins removes an upgraded staff on weapon change if its revive weapon is missing.
        self giveweapon(revive);
        if (self hasweapon(revive))
            self givestartammo(revive);
        else
        {
            self takeweapon(weapon);
            failure_stage = "revive_give";
        }
    }
    if (failure_stage != "")
    {
        if (isdefined(replacing))
        {
            self giveweapon(replacing);
            if (self hasweapon(replacing, true))
            {
                self setweaponammoclip(replacing, old_clip);
                self setweaponammostock(replacing, old_stock);
                self switchtoweapon(replacing);
            }
        }
        trace_menu("special_grant_failed", "weapon=" + weapon.name + " stage=" + failure_stage);
        self iprintln("Could not grant " + item.label);
        return;
    }
    if (isdefined(revive))
        trace_menu("staff_pair_ready", "weapon=" + weapon.name + " companion=" + revive.name);
    self givestartammo(weapon);
    self switchtoweapon(weapon);
    trace_menu("weapon_give_end", "weapon=" + weapon.name);
    self thread verify_upgrade_grant(item, weapon, revive);
}

function verify_upgrade_grant(item, weapon, companion)
{
    self endon("disconnect");
    level endon("end_game");
    level endon("game_ended");
    wait(0.5);
    if (!self can_use_menu())
        return;
    held = self getcurrentweapon();
    current_name = "none";
    if (isdefined(held))
        current_name = held.name;
    if (self hasweapon(weapon, true) && (!isdefined(companion) || self hasweapon(companion)))
    {
        trace_menu("special_grant_retained", "weapon=" + item.value + " current=" + current_name);
        self iprintln("Granted " + item.label);
    }
    else
    {
        trace_menu("special_grant_missing", "weapon=" + item.value + " current=" + current_name);
        self iprintln(item.label + " did not stay in inventory");
    }
}

function weapon_quota_reached(weapon, ignore_player)
{
    return isdefined(level.limited_weapons) && isdefined(level.limited_weapons[weapon]) &&
        !zm_weapons::limited_weapon_below_quota(weapon, ignore_player);
}

function upgrade_weapon()
{
    held = self getcurrentweapon();
    if (!isdefined(held) || held == level.weaponnone || issubstr(held.name, "staff_") ||
        zm_utility::is_offhand_weapon(held) ||
        !zm_weapons::can_upgrade_weapon(held) || zm_weapons::is_weapon_upgraded(held.rootweapon))
    {
        self iprintln("Hold an eligible, unupgraded gun");
        return;
    }
    upgrade = zm_weapons::get_upgrade_weapon(held, false);
    if (!isdefined(upgrade) || upgrade == level.weaponnone)
        return;

    self zm_weapons::weapon_take(held);
    self zm_weapons::weapon_give(upgrade, true, false);
    self iprintln("Held gun upgraded");
}

function drop_powerup(item)
{
    if (item.value == "zombie_blood" && getdvarstring("mapname") != "zm_tomb")
    {
        self iprintln("Zombie Blood is available on Origins");
        return;
    }
    if (!isdefined(level.zombie_powerups) || !isdefined(level.zombie_powerups[item.value]))
    {
        self iprintln("Power-up unavailable on this map");
        return;
    }
    if (item.value == "minigun" && (!isdefined(level.zombie_powerup_weapon) ||
        !isdefined(level.zombie_powerup_weapon["minigun"]) || level.zombie_powerup_weapon["minigun"] == level.weaponnone))
    {
        self iprintln("Death Machine unavailable on this map");
        return;
    }
    now = gettime();
    if (isdefined(level.midnight_next_drop) && now < level.midnight_next_drop)
    {
        self iprintln("Wait 5 seconds between menu drops");
        return;
    }
    drop = zm_powerups::specific_powerup_drop(item.value, self.origin);
    if (isdefined(drop))
    {
        level.midnight_next_drop = now + 5000;
        self iprintln("Dropped " + item.label);
    }
}

function change_round(target)
{
    if (!isdefined(level.round_number) || level.round_number < 1)
    {
        self iprintln("Wait for the first round to start");
        return;
    }
    if (target == 0)
        target = level.round_number + 1;
    if (target <= level.round_number)
    {
        self iprintln("Choose a round ahead of the current round");
        return;
    }
    if (isdefined(level.midnight_round_changing))
    {
        self iprintln("A round change is already in progress");
        return;
    }
    level.midnight_round_changing = true;
    level thread run_round_change(target);
    self iprintln("Advancing to round " + target);
}

function run_round_change(target)
{
    level endon("end_game");
    level endon("game_ended");
    trace_menu("round_change_begin", "target=" + target);
    zm_utility::zombie_goto_round(target);
    trace_menu("round_change_returned", "target=" + target);
    level.midnight_round_changing = undefined;
}
