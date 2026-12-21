#using scripts/shared/aat_shared;
#using scripts/shared/array_shared;
#using scripts/shared/laststand_shared;
#using scripts/shared/util_shared;
#using scripts/zm/_zm;
#using scripts/zm/_zm_blockers;
#using scripts/zm/_zm_laststand;
#using scripts/zm/_zm_perks;
#using scripts/zm/_zm_score;
#using scripts/zm/_zm_spawner;
#using scripts/zm/_zm_utility;
#using scripts/zm/_zm_weapons;
#namespace headquarters;

// Headquarters box. Midnight Menu: Map settings > HQ Settings.
// The spot is saved per map in data/<mapname>.txt and restored at map start.
// Turn the plugin off from a cfg with: set plugin_headquarters 0
// The box model is the dvar hq_model.

function autoexec __init__()
{
    if (getdvarstring("plugin_headquarters") == "0")
        return;

    level thread start();
}

function start()
{
    // Other plugins call these. Check hq.place before calling.
    level.hq_place = &place_box;
    level.hq_rotate = &rotate_box;
    level.hq_remove = &remove_box;
    level.hq_list = &open_box_list;
    // Roguelike mode (pregame plugin's mode vote) asks these for its picks.
    level.hq_rogue_pool = &rogue_pool;
    level.hq_rogue_grant = &rogue_grant;
    // Classes plugin (classes/init.gsc) calls these.
    level.hq_class_health = &class_health;
    level.hq_class_speed = &class_speed;
    level.hq_class_enh = &class_enh;
    level.hq_class_reserves = &class_reserves;
    level.hq_temp_box = &place_temp_box;

    level thread register_permissions();

    wait(1);
    zm::register_player_damage_callback(&block_sentry_damage);
    hook_damage();
    restore_box();
    level thread watch_game_mode();
    level thread track_round();
    level thread load_player_settings();
    level thread watch_wallbuy_ammo();
}

// Wall-buy ammo for a gun with HQ attachments. The stock wall buy refills the gun the player
// would have without them (zm_weapons::get_weapon_with_attachments), not the one in hand, so it
// charged the ammo price and gave nothing. When a player's score drops next to the wall buy of
// the gun in their hands and that gun is such a variant, this refills the gun actually held
// (Max Ammo upgrade included), or gives the points back if it was already full.
function watch_wallbuy_ammo()
{
    level endon("end_game");
    wait(1);
    for (;;)
    {
        wait(0.05);
        if (!isdefined(level._spawned_wallbuys))
            continue;
        players = getplayers();
        for (index = 0; index < players.size; index++)
        {
            player = players[index];
            if (!isdefined(player.score))
                continue;
            if (!isdefined(player.hq_wall_score))
            {
                player.hq_wall_score = player.score;
                continue;
            }
            drop = player.hq_wall_score - player.score;
            player.hq_wall_score = player.score;
            if (drop <= 0 || !isalive(player))
                continue;
            if ((isdefined(player.hq_menu_open) && player.hq_menu_open) || isdefined(player.midnight_window_open))
                continue;
            player wallbuy_ammo_fix(drop);
        }
    }
}

function wallbuy_ammo_fix(drop)
{
    held = self getcurrentweapon();
    if (!isdefined(held) || !is_gun(held))
        return;
    stock = zm_weapons::get_weapon_with_attachments(held);
    if (!isdefined(stock) || stock == held)
        return;

    root = zm_weapons::get_base_weapon(held).rootweapon;
    near = false;
    foreach (wallbuy in level._spawned_wallbuys)
    {
        if (!isdefined(wallbuy.weapon) || !isdefined(wallbuy.origin))
            continue;
        if (wallbuy.weapon.rootweapon != root && wallbuy.weapon.rootweapon != held.rootweapon)
            continue;
        if (distance(self.origin, wallbuy.origin) > getdvarint("hq_wallbuy_range", 140))
            continue;
        // Only the wall-buy ammo prices count, so a door or perk bought next to the wall
        // never refills the gun.
        cost = zm_weapons::get_ammo_cost(wallbuy.weapon);
        prices = array(cost, int(cost / 2), 4500, 2250, self zm_weapons::get_ammo_cost_for_weapon(held));
        foreach (price in prices)
        {
            if (isdefined(price) && price == drop)
                near = true;
        }
        if (near)
            break;
    }
    if (!near)
        return;

    before = self ammo_with_held(held);
    self givemaxammo(held);
    if (isdefined(held.altweapon) && held.altweapon != level.weaponnone)
        self givemaxammo(held.altweapon);
    self refill_reserve(held);
    if (self ammo_with_held(held) > before)
    {
        logprint("HQ wallbuy ammo refilled " + held.name + " for " + self.name + "\n");
        return;
    }
    // Already full: the stock buy should not have charged.
    self.hq_bonus_skip = gettime() + 300;
    self exact_points(drop);
    self.hq_wall_score = self.score;
    self iprintln("Ammo already full: points returned");
}

// ---- Classes plugin ----
// [[level.class_stat]](player, key, fallback) is set by the classes plugin. Without it every
// class number is its fallback, so this plugin works the same on its own.
function class_num(player, key, fallback)
{
    if (!isdefined(level.class_stat) || !isdefined(player))
        return fallback;
    return [[level.class_stat]](player, key, fallback);
}

// Sentry prices scaled by the owner's class (Engineer -20%), to the nearest 10.
function class_price(cost)
{
    return int((cost * class_num(self, "sentry_cost", 1) + 5) / 10) * 10;
}

// Max health is base (perks included) x upgrade x class multiplier, + class bonus.
function class_health(player)
{
    if (!isdefined(player.hq_health_set))
    {
        player apply_health();
        player thread maintain_health();
        return;
    }
    player.hq_health_set = undefined;
    player setmaxhealth(player.hq_health_base);
    player apply_health();
    if (player.health > player.maxhealth)
        player.health = player.maxhealth;
}

function class_speed(player)
{
    player start_speed();
}

// Raises an upgrade to at least this rank, free, and applies it.
function class_enh(player, kind, rank)
{
    if (player enh_rank(kind) >= rank)
    {
        if (kind == "speed")
            player start_speed();
        return;
    }
    if (!isdefined(player.hq_enh))
        player.hq_enh = array();
    player.hq_enh[kind] = rank;
    if (kind == "speed")
        player start_speed();
    else if (kind == "health")
        player start_health();
}

// Starts the raised-reserve system for a player whose class adds reserve ammo.
function class_reserves(player)
{
    if (!isdefined(player.hq_pool))
    {
        player.hq_pool = array();
        player.hq_stock = array();
        player thread maintain_reserves();
        player thread reserves_on_max_ammo();
    }
    weapons = player getweaponslistprimaries();
    for (index = 0; index < weapons.size; index++)
        player refill_reserve(weapons[index]);
}

// Mobile Armory: a box only for this round, not saved. Returns false if it cannot start.
// The player gets "hq_temp_box_done" with true when it is placed.
function place_temp_box(player)
{
    if (isdefined(player.hq_placing) && player.hq_placing)
        return false;
    player thread preview_box(undefined, true);
    return true;
}

function expire_temp_box(box, owner)
{
    level endon("end_game");
    level waittill("end_of_round");
    if (isdefined(find_box(box.id)))
        remove_box_entry(box);
    if (isdefined(owner))
        owner iprintln("Your temporary HQ box is gone");
}

// How many of this player's sentries of one type are out. Deleted guns drop out by themselves.
function live_sentries(explosive)
{
    list = self.hq_sentry_list;
    if (explosive)
        list = self.hq_esentry_list;
    if (!isdefined(list))
        return 0;
    count = 0;
    for (index = 0; index < list.size; index++)
    {
        if (isdefined(list[index]))
            count++;
    }
    return count;
}

function sentry_limit()
{
    return 1 + int(class_num(self, "sentry_extra", 0));
}

function add_live_sentry(gun, explosive)
{
    kept = array();
    list = self.hq_sentry_list;
    if (explosive)
        list = self.hq_esentry_list;
    if (isdefined(list))
    {
        for (index = 0; index < list.size; index++)
        {
            if (isdefined(list[index]))
                kept[kept.size] = list[index];
        }
    }
    kept[kept.size] = gun;
    if (explosive)
        self.hq_esentry_list = kept;
    else
        self.hq_sentry_list = kept;
}

// Shots to kill an ordinary zombie with no upgrades: 6 at the start and 1 more every 2 rounds
// (rounds 1-2: 6, rounds 3-4: 7, ...). Damage is a share of the zombie's health, so its
// health scaling is already covered.
function sentry_hits()
{
    hits = getdvarint("hq_sentry_hits", 6);
    step = getdvarint("hq_sentry_round_step", 2);
    if (step < 1)
        step = 1;
    if (isdefined(level.round_number) && level.round_number > 1)
        hits += int((level.round_number - 1) / step);
    if (hits < 1)
        hits = 1;
    return hits;
}

// Upgrades belong to the player and last the match. 0 is the base gun.
function sentry_mark()
{
    if (isdefined(self.hq_sentry_mk))
        return self.hq_sentry_mk;
    return 0;
}

// Mk I is the base gun, so a mark of 0 reads as I.
function mark_name(mark)
{
    values = array(10, 9, 5, 4, 1);
    numerals = array("X", "IX", "V", "IV", "I");
    left = mark + 1;
    name = "Mk ";
    for (index = 0; index < values.size; index++)
    {
        while (left >= values[index])
        {
            name += numerals[index];
            left -= values[index];
        }
    }
    return name;
}

// Levels go on until one covers round 255, the game's last.
function can_upgrade(mark)
{
    return rated_round(mark) < 255;
}

// Points the owner earns for each shot: 2 at Mk I and one more each level, 16 from Mk XV on.
function shot_points(mark)
{
    if (mark >= 14)
        return 16;
    return mark + 2;
}

// The last round each level performs in full. Past it, it falls behind.
function rated_round(mark)
{
    switch (mark)
    {
        case 1: return 12;
        case 2: return 20;
        case 3: return 30;
    }
    if (mark > 3)
        return 30 + (mark - 3) * 10;
    return 5;
}

// The usual zombie health for a round: +100 up to round 9, then +10% a round.
function usual_health(number)
{
    if (number < 10)
        return 150 + (number - 1) * 100;

    health = 950.0;
    for (index = 9; index < number; index++)
        health *= 1.1;
    return health;
}

// Mk II costs 2500 and each level after it 500 more.
function upgrade_cost(mark)
{
    return 2000 + mark * 500;
}

function upgrade_sentry()
{
    if (self rogue_shop_locked())
        return;
    mark = self sentry_mark() + 1;
    cost = self class_price(upgrade_cost(mark));
    if (!can_upgrade(mark - 1) || !self can_afford(cost))
        return;

    self.hq_sentry_mk = mark;
    self charge(cost, "Sentry gun upgraded to " + mark_name(mark));
}

// Shots to kill at a given upgrade level: each upgrade takes 1 shot off, never below 6.
function hits_for_mark(mark)
{
    hits = sentry_hits() - mark;
    least = getdvarint("hq_sentry_min_hits", 6);
    if (hits < least)
        hits = least;
    return hits;
}

// The round's hit count for this owner's sentry gun.
function owner_hits(owner)
{
    mark = 0;
    if (isdefined(owner))
        mark = owner sentry_mark();
    return hits_for_mark(mark);
}

// Players take nothing from a sentry gun. -1 leaves other damage alone.
function block_sentry_damage(inflictor, attacker, damage, flags, mod, weapon, point, direction, hitloc, time)
{
    if ((isdefined(attacker) && isdefined(attacker.hq_sentry_gun)) ||
        (isdefined(inflictor) && isdefined(inflictor.hq_sentry_gun)))
        return 0;
    return -1;
}

function register_permissions()
{
    while (!isdefined(level.lp_register))
        wait(0.05);

    [[level.lp_register]]("hq.place", "Place, rotate and remove the HQ box");
}

function save_path()
{
    return "headquarters/" + tolower(getdvarstring("mapname")) + ".txt";
}

// A map can have several boxes. They are kept in level.hq_boxes, each with .id (never reused),
// .origin, .yaw and the entities that make it up.
function box_list()
{
    if (!isdefined(level.hq_boxes))
        level.hq_boxes = array();
    return level.hq_boxes;
}

// Set with: set hq_max_boxes 6
function max_boxes()
{
    most = getdvarint("hq_max_boxes", 6);
    if (most < 1)
        most = 1;
    return most;
}

function find_box(id)
{
    boxes = box_list();
    for (index = 0; index < boxes.size; index++)
    {
        if (boxes[index].id == id)
            return boxes[index];
    }
    return undefined;
}

// The box nearest the player. With more than one box it must be close by (hq_edit_range).
function nearest_box(player)
{
    boxes = box_list();
    best = undefined;
    best_gap = 0;
    for (index = 0; index < boxes.size; index++)
    {
        gap = distance(player.origin, boxes[index].origin);
        if (!isdefined(best) || gap < best_gap)
        {
            best = boxes[index];
            best_gap = gap;
        }
    }
    if (isdefined(best) && boxes.size > 1 && best_gap > getdvarint("hq_edit_range", 500))
        return undefined;
    return best;
}

// Saved as x,y,z,yaw for each box, boxes separated by ;. An empty file means no box. A file
// from before there were several boxes (one x,y,z,yaw) loads as one box.
function save_box()
{
    text = "";
    boxes = box_list();
    for (index = 0; index < boxes.size; index++)
    {
        if (isdefined(boxes[index].temp) && boxes[index].temp)
            continue;
        if (text != "")
            text += ";";
        text += boxes[index].origin[0] + "," + boxes[index].origin[1] + "," + boxes[index].origin[2] + "," + boxes[index].yaw;
    }

    writefile(save_path(), text);
    return fileexists(save_path()) && readfile(save_path()) == text;
}

function restore_box()
{
    if (box_list().size > 0 || !fileexists(save_path()))
        return;

    entries = strtok(readfile(save_path()), ";");
    if (!isdefined(entries))
        return;

    for (index = 0; index < entries.size; index++)
    {
        parts = strtok(entries[index], ",");
        if (!isdefined(parts) || parts.size < 4)
            continue;

        spawn_box((float(parts[0]), float(parts[1]), float(parts[2])), float(parts[3]), undefined);
    }
}

// A ghost of the box follows where the player aims, and only they see it. Use places
// it, melee turns it 15 degrees, fire cancels. Aim at the floor within hq_place_range.
function place_box(player)
{
    if (isdefined(player.hq_placing) && player.hq_placing)
        return;
    if (box_list().size >= max_boxes())
    {
        player iprintln("The HQ box limit (" + max_boxes() + ") is reached: move or delete one from the box list");
        return;
    }

    player thread preview_box(undefined);
}

// With box_id, that box is moved. Without it, a new box is placed.
function preview_box(box_id, temp)
{
    self endon("disconnect");

    target = undefined;
    if (isdefined(box_id))
    {
        target = find_box(box_id);
        if (!isdefined(target))
        {
            self iprintln("That HQ box is gone");
            return;
        }
    }

    self.hq_placing = true;
    // The box list window closes first.
    while (isdefined(self.midnight_window_open))
        wait(0.05);
    yaw = self.angles[1];
    lift = 0;
    if (box_roll() != 0)
        lift = getdvarint("hq_flip_height", 24);

    ghost = spawn("script_model", self.origin);
    ghost setmodel(box_model());
    ghost setinvisibletoall();
    ghost setvisibletoplayer(self);
    ghost thread ghost_cleanup(self);
    self disableweapons();
    prompt = self menu_text("Press ^3[{+activate}]^7 to place the box  -  Melee turns it  -  Fire cancels", 90, 1.4);

    // The presses that were already down do not count.
    while (self usebuttonpressed() || self meleebuttonpressed() || self attackbuttonpressed())
        wait(0.05);

    spot = undefined;
    was_melee = false;
    last = undefined;
    while (isalive(self) && !self laststand::player_is_in_laststand() && !self attackbuttonpressed())
    {
        aim = self preview_spot(ghost, last);
        // Only move the ghost when the aim really moved, and glide it there. Small jumps in the
        // trace (stairs, edges, a step in the floor) no longer make it shake.
        if (!isdefined(last))
        {
            last = aim.origin;
            ghost.origin = aim.origin + (0, 0, lift);
        }
        else if (distance(aim.origin, last) > 1.5)
        {
            last = aim.origin;
            ghost moveto(aim.origin + (0, 0, lift), 0.1, 0, 0);
        }
        if (aim.valid)
            prompt.color = (1, 1, 1);
        else
            prompt.color = (1, 0.3, 0.3);

        melee = self meleebuttonpressed();
        if (melee && !was_melee)
            yaw = angleclamp180(yaw + 15);
        was_melee = melee;
        ghost.angles = (0, yaw, box_roll());

        if (self usebuttonpressed())
        {
            if (aim.valid)
            {
                spot = aim.origin;
                break;
            }
            self iprintln("The HQ box cannot go there");
            while (self usebuttonpressed())
                wait(0.05);
        }
        wait(0.05);
    }

    prompt destroy();
    ghost notify("hq_ghost_done");
    ghost delete();
    self enableweapons();

    if (!isdefined(spot))
        self iprintln("HQ box placement cancelled");
    else if (isdefined(target) && isdefined(find_box(target.id)))
    {
        spawn_box(spot, yaw, target);
        report(self, "HQ box moved");
    }
    else if (isdefined(target))
        self iprintln("That HQ box is gone");
    else if (isdefined(temp) && temp)
    {
        box = spawn_box(spot, yaw, undefined);
        box.temp = true;
        level thread expire_temp_box(box, self);
        iprintln(self.name + " placed a temporary ^5HQ box");
    }
    else if (box_list().size >= max_boxes())
        self iprintln("The HQ box limit (" + max_boxes() + ") is reached");
    else
    {
        spawn_box(spot, yaw, undefined);
        report(self, "HQ box placed");
    }

    // Keep the same press from opening the box.
    while (self usebuttonpressed() || self attackbuttonpressed())
        wait(0.05);
    self.hq_placing = false;
    if (isdefined(temp) && temp)
        self notify("hq_temp_box_done", isdefined(spot));
}

// Where the player is aiming: .origin on the floor, .valid if the box can go there.
// The ghost is ignored by every trace, or the trace hits it and pushes it around.
function preview_spot(ghost, previous)
{
    range = getdvarint("hq_place_range", 300);
    eye = self geteye();
    forward = anglestoforward(self getplayerangles());
    aimed = bullettrace(eye, eye + (forward[0] * range, forward[1] * range, forward[2] * range), false, ghost);
    point = aimed["position"];

    result = spawnstruct();
    result.origin = point;
    result.valid = false;

    // Aiming straight at a floor: use that spot as it is. This is the steady case.
    if (aimed["fraction"] < 1 && isdefined(aimed["normal"]) && aimed["normal"][2] > 0.7)
    {
        result.origin = point;
        result.valid = bullettracepassed(eye, point + (0, 0, 40), false, ghost);
        return result;
    }

    // A wall, a ceiling or nothing: step off it, then drop to the floor.
    if (aimed["fraction"] < 1 && isdefined(aimed["normal"]))
        point += (aimed["normal"][0] * 10, aimed["normal"][1] * 10, aimed["normal"][2] * 10);
    down = bullettrace(point + (0, 0, 30), point - (0, 0, 120), false, ghost);

    if (down["fraction"] > 0 && down["fraction"] < 1)
    {
        result.origin = down["position"];
        flat = !isdefined(down["normal"]) || down["normal"][2] > 0.7;
        result.valid = flat && bullettracepassed(eye, down["position"] + (0, 0, 40), false, ghost);
    }
    else if (isdefined(previous))
    {
        // No floor found: stay where the ghost was instead of jumping into the air.
        result.origin = previous;
    }
    return result;
}

function ghost_cleanup(owner)
{
    self endon("hq_ghost_done");
    owner waittill("disconnect");
    self delete();
}

function rotate_box(player)
{
    box = nearest_box(player);
    if (!isdefined(box))
    {
        if (box_list().size == 0)
            player iprintln("There is no HQ box on this map");
        else
            player iprintln("Stand next to the HQ box you want to rotate");
        return;
    }

    box.yaw = angleclamp180(box.yaw + 15);
    box.ent.angles = (0, box.yaw, box_roll());
    show_icon(box);
    report(player, "HQ box rotated");
}

function remove_box(player)
{
    box = nearest_box(player);
    if (!isdefined(box))
    {
        if (box_list().size == 0)
            player iprintln("There is no HQ box on this map");
        else
            player iprintln("Stand next to the HQ box you want to remove");
        return;
    }

    remove_box_entry(box);
    report(player, "HQ box removed");
}

function report(player, message)
{
    if (save_box())
        player iprintln(message);
    else
        player iprintln(message + ", but it could not be saved");
}

function box_model()
{
    model = getdvarstring("hq_model");
    if (model == "")
        model = "p7_zm_der_magic_box";
    return model;
}

// The mystery box is shown upside down so it reads as a different object.
function box_roll()
{
    if (box_model() == "p7_zm_der_magic_box")
        return 180;
    return 0;
}

// Makes a new box, or with existing, moves that box to the new spot.
function spawn_box(origin, yaw, existing)
{
    box = existing;
    if (isdefined(box))
        clear_box_parts(box);
    else
    {
        box = spawnstruct();
        if (!isdefined(level.hq_next_box))
            level.hq_next_box = 1;
        box.id = level.hq_next_box;
        level.hq_next_box++;

        boxes = box_list();
        boxes[boxes.size] = box;
        level.hq_boxes = boxes;
    }

    model = box_model();
    box.origin = origin;
    box.yaw = yaw;
    // Turned over, the model hangs below its origin, so lift it.
    lift = 0;
    if (box_roll() != 0)
        lift = getdvarint("hq_flip_height", 24);
    box.ent = spawn("script_model", origin + (0, 0, lift));
    box.ent.angles = (0, yaw, box_roll());
    box.ent setmodel(model);

    // The use area must take in the whole box (the mystery box model is long), since the
    // player has to be looking into it. Radius hq_use_radius (96), height hq_use_height (96).
    trigger = spawn("trigger_radius_use", origin, 0, getdvarint("hq_use_radius", 96), getdvarint("hq_use_height", 96));
    trigger setcursorhint("HINT_NOICON");
    trigger usetriggerrequirelookat();
    trigger triggerignoreteam();
    trigger sethintstring("Press ^3&&1^7 for Headquarters");
    box.trigger = trigger;
    trigger thread watch_use();
    show_icon(box);
    return box;
}

function remove_box_entry(box)
{
    clear_box_parts(box);

    kept = array();
    boxes = box_list();
    for (index = 0; index < boxes.size; index++)
    {
        if (boxes[index].id != box.id)
            kept[kept.size] = boxes[index];
    }
    level.hq_boxes = kept;
}

// Takes down what a box is made of, but not the box itself.
function clear_box_parts(box)
{
    clear_icon(box);

    if (isdefined(box.trigger))
    {
        box.trigger notify("hq_moved");
        box.trigger delete();
        box.trigger = undefined;
    }

    if (isdefined(box.ent))
    {
        box.ent delete();
        box.ent = undefined;
    }
}

// A crossed pistol and hammer turning over the box. set hq_icon 0 hides it.
function show_icon(box)
{
    clear_icon(box);
    if (getdvarstring("hq_icon") != "0" && isdefined(box.ent))
        box.ent thread build_icon(box);
}

function clear_icon(box)
{
    if (isdefined(box.ent))
        box.ent notify("hq_icon_off");
    if (!isdefined(box.parts))
        return;

    for (index = 0; index < box.parts.size; index++)
    {
        if (isdefined(box.parts[index]))
            box.parts[index] delete();
    }
    box.parts = undefined;
}

// Runs on the box's model, so it ends when the box is taken down.
function build_icon(box)
{
    self endon("hq_icon_off");

    // A restored box can appear before the map has set up its weapons.
    while (!isdefined(level.start_weapon) || level.start_weapon == level.weaponnone)
        wait(0.5);

    yaw = box.yaw;
    center = box.origin + (0, 0, getdvarint("hq_icon_height", 56));
    front = anglestoforward((0, yaw, 0));

    pivot = spawn("script_model", center);
    pivot.angles = (0, yaw, 0);
    pivot setmodel("tag_origin");

    // The gun's origin is at its grip, so it sits back along the barrel.
    pistol_angles = (-45, yaw + 90, 0);
    barrel = anglestoforward(pistol_angles);
    pistol = zm_utility::spawn_weapon_model(icon_pistol(), undefined,
        center + front - (barrel[0] * 4, barrel[1] * 4, barrel[2] * 4), pistol_angles);

    tilt = hammer_angles();
    hammer = spawn("script_model", center - front);
    hammer.angles = (tilt[0], yaw + tilt[1], tilt[2]);
    hammer setmodel("p7_zm_power_up_carpenter");

    pistol linkto(pivot);
    hammer linkto(pivot);
    box.parts = array(pistol, hammer, pivot);

    pivot thread spin_icon();
    pivot thread bob_icon();
}

// The map's starting pistol is always loaded.
function icon_pistol()
{
    if (weapon_category(level.start_weapon) == "pistol")
        return level.start_weapon;

    pistols = map_weapons("pistol");
    if (pistols.size > 0)
        return pistols[0];
    return level.start_weapon;
}

// "pitch yaw roll" for the hammer, so it can be lined up without a script edit.
function hammer_angles()
{
    parts = strtok(getdvarstring("hq_hammer_angles"), " ");
    if (isdefined(parts) && parts.size == 3)
        return (float(parts[0]), float(parts[1]), float(parts[2]));
    return (0, 0, 45);
}

// These run on the pivot, so they end when it is deleted.
function spin_icon()
{
    for (;;)
    {
        self rotateyaw(360, 8);
        wait(8);
    }
}

function bob_icon()
{
    for (;;)
    {
        self movez(4, 1.5, 0.5, 0.5);
        wait(1.5);
        self movez(-4, 1.5, 0.5, 0.5);
        wait(1.5);
    }
}

// The box list in the Midnight Menu window (Map settings > HQ Settings). Each box has its own
// card with Teleport, Move and Delete, and the last row places a new box.
function open_box_list(player)
{
    player thread box_list_window();
}

function box_list_window()
{
    self endon("disconnect");

    if (!isdefined(level.midnight_open_window))
    {
        self iprintln("The box list needs the Midnight Menu mouse window");
        return;
    }

    // The main menu is still closing when this starts.
    tab = spawnstruct();
    tab.id = "boxes";
    tab.label = "HQ Boxes";
    for (tries = 0; tries < 40; tries++)
    {
        if (self [[level.midnight_open_window]](array(tab), &box_list_page))
            return;
        wait(0.05);
    }
    self iprintln("The box list could not open");
}

function box_list_page(id)
{
    page = spawnstruct();
    page.heading = "HQ BOX LIST";
    page.rows = array();

    boxes = box_list();
    for (index = 0; index < boxes.size; index++)
    {
        box = boxes[index];
        label = "Box location " + (index + 1);

        row = buy_row(label, &list_teleport);
        row.value = box.id;
        row.close = true;

        desc = "Position  " + int(box.origin[0]) + " " + int(box.origin[1]) + " " + int(box.origin[2]) + "#Facing  " + int(box.yaw);
        card = hq_card(label, undefined, "Teleport", desc);
        card.upgrade = "Move";
        card.upgrade2 = "Delete";
        row.card = card;

        shift = buy_row("Move", &list_move);
        shift.value = box.id;
        shift.close = true;
        erase = buy_row("Delete", &list_delete);
        erase.value = box.id;
        row.options = array(shift, erase);

        page.rows[page.rows.size] = row;
    }

    add = buy_row("New HQ box location", &list_new);
    add.close = true;
    if (boxes.size < max_boxes())
        add.card = hq_card("New HQ box location", undefined, "Place new box", "Aim at the floor and press Use to place it#Melee turns it, Fire cancels");
    else
        add.card = hq_card("New HQ box location", undefined, undefined, "The limit of " + max_boxes() + " boxes is reached#Move or delete one first");
    page.rows[page.rows.size] = add;
    return page;
}

// In front of the box, or on it if something is in the way.
function list_teleport(id)
{
    box = find_box(id);
    if (!isdefined(box))
    {
        self iprintln("That HQ box is gone");
        return;
    }

    front = anglestoforward((0, box.yaw, 0));
    spot = box.origin + (front[0] * 80, front[1] * 80, 8);
    if (!bullettracepassed(spot + (0, 0, 40), box.origin + (0, 0, 40), false, self))
        spot = box.origin + (0, 0, 8);

    self setorigin(spot);
    self setplayerangles((0, angleclamp180(box.yaw + 180), 0));
    self iprintln("Teleported to the HQ box");
}

function list_move(id)
{
    if (isdefined(self.hq_placing) && self.hq_placing)
        return;

    self thread preview_box(id);
}

function list_delete(id)
{
    box = find_box(id);
    if (!isdefined(box))
        return;

    remove_box_entry(box);
    report(self, "HQ box deleted");
}

function list_new()
{
    place_box(self);
}

function watch_use()
{
    level endon("end_game");
    self endon("hq_moved");

    for (;;)
    {
        self waittill("trigger", player);

        if (!isdefined(player) || !isplayer(player) || player laststand::player_is_in_laststand())
            continue;
        if (isdefined(player.hq_menu_open) && player.hq_menu_open)
            continue;
        if (isdefined(player.hq_placing) && player.hq_placing)
            continue;
        if (isdefined(player.midnight_mouse_open) && player.midnight_mouse_open)
            continue;

        player thread open_menu();
    }
}

// The Headquarters screen in the Midnight Menu window. Players without the
// mouse menu get a plain placeholder.
function open_menu()
{
    self endon("disconnect");

    self.hq_menu_open = true;

    if (isdefined(level.midnight_open_window) &&
        (self [[level.midnight_open_window]](menu_tabs(), &menu_page)))
    {
        while (isdefined(self.midnight_window_open) || self usebuttonpressed())
            wait(0.05);

        self.hq_menu_open = false;
        return;
    }

    self freezecontrols(true);
    self zm_utility::increment_ignoreme();

    title = self menu_text("Headquarters", -60, 1.8);
    hint = self menu_text("Press USE to close", 60, 1.2);

    while (self usebuttonpressed())
        wait(0.05);

    while (isalive(self) && !self laststand::player_is_in_laststand() && !self usebuttonpressed())
        wait(0.05);

    // Wait for the release so the same press does not reopen it.
    while (self usebuttonpressed())
        wait(0.05);

    title destroy();
    hint destroy();
    self freezecontrols(false);
    self zm_utility::decrement_ignoreme();
    self.hq_menu_open = false;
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

function menu_text(text, y, scale)
{
    hud = newclienthudelem(self);
    hud.horzalign = "center";
    hud.vertalign = "middle";
    hud.alignx = "center";
    hud.aligny = "middle";
    hud.y = y;
    hud.font = "default";
    hud.fontscale = scale * ui_scale();
    hud.foreground = true;
    hud.archived = false;
    hud settext(text);
    return hud;
}

// Left column, top to bottom.
function menu_tabs()
{
    armory = spawnstruct();
    armory.id = "armory";
    armory.label = "Armory";
    ordnance = spawnstruct();
    ordnance.id = "ordnance";
    ordnance.label = "Ordnance";
    enhancements = spawnstruct();
    enhancements.id = "enhancements";
    enhancements.label = "Enhancements";
    players = spawnstruct();
    players.id = "players";
    players.label = "Players";
    settings = spawnstruct();
    settings.id = "settings";
    settings.label = "Settings";
    if (is_roguelike())
        return array(armory, players, settings);
    return array(armory, ordnance, enhancements, players, settings);
}

function menu_page(id)
{
    page = spawnstruct();
    page.rows = array();

    // Weapon category pages are "w_<category>_<page number>".
    parts = strtok(id, "_");
    if (parts.size == 3 && parts[0] == "w")
        return weapon_page(parts[1], int(parts[2]));

    // Attachment pages are "at_<page number>".
    if (parts.size == 2 && parts[0] == "at")
        return self attachment_page(int(parts[1]));

    // A player's own page is "pl_<entity number>".
    if (parts.size == 2 && parts[0] == "pl")
        return self player_page(int(parts[1]));

    switch (id)
    {
        case "players":
            return self players_page();
        case "settings":
            return self settings_page();
        case "armory":
            return self armory_page();
        case "weapons":
            return self weapons_page();
        case "attachments":
            return self attachment_page(0);
        case "enhancements":
            return self enhancement_menu_page();
        case "upgrades":
            return self enhancement_page();
        case "perks":
            return self custom_perks_page();
        case "ordnance":
            return self ordnance_page();
    }
    return page;
}

// Settings for this player only. They last until the match ends.
function settings_page()
{
    page = spawnstruct();
    page.heading = "SETTINGS";

    label = "Zombie counter [OFF]";
    if (isdefined(self.hq_counter_wanted) && self.hq_counter_wanted)
        label = "Zombie counter [ON]";
    row = buy_row(label, &toggle_counter);
    row.refresh = true;

    numbers_label = "Damage numbers [ON]";
    if (isdefined(self.hq_numbers_off) && self.hq_numbers_off)
        numbers_label = "Damage numbers [OFF]";
    numbers_row = buy_row(numbers_label, &toggle_damage_numbers);
    numbers_row.refresh = true;

    round_label = "Round duration [OFF]";
    if (isdefined(self.hq_round_wanted) && self.hq_round_wanted)
        round_label = "Round duration [ON]";
    round_row = buy_row(round_label, &toggle_round_timer);
    round_row.refresh = true;

    map_label = "Map duration [OFF]";
    if (isdefined(self.hq_map_wanted) && self.hq_map_wanted)
        map_label = "Map duration [ON]";
    map_row = buy_row(map_label, &toggle_map_timer);
    map_row.refresh = true;

    health_label = "Health bar [OFF]";
    if (isdefined(self.hq_health_wanted) && self.hq_health_wanted)
        health_label = "Health bar [ON]";
    health_row = buy_row(health_label, &toggle_health_bar);
    health_row.refresh = true;

    page.rows = array(row, numbers_row, round_row, map_row, health_row);
    return page;
}

function toggle_health_bar()
{
    turn_on = !isdefined(self.hq_health_wanted) || !self.hq_health_wanted;
    if (turn_on)
    {
        if (!isdefined(self.hq_health_bar))
            self thread show_health_bar();
    }
    else
        self notify("hq_health_bar_off");
    self save_setting("health", turn_on);
}

// The player's own health: a bar with "health / max" beside it, centred near the bottom.
// Green above half, yellow above a quarter, red below. Move it with hq_health_x / hq_health_y.
function show_health_bar()
{
    self endon("disconnect");
    self endon("hq_health_bar_off");

    width = int(160 * ui_scale());
    height = int(8 * ui_scale());
    x = getdvarint("hq_health_x", 0) - int(width / 2);
    y = getdvarint("hq_health_y", -10);

    back = newclienthudelem(self);
    back.horzalign = "center";
    back.vertalign = "bottom";
    back.alignx = "left";
    back.aligny = "middle";
    back.x = x;
    back.y = y;
    back.color = (0, 0, 0);
    back.alpha = 0.5;
    back.foreground = true;
    back.archived = false;
    back.hidewheninmenu = true;
    back setshader("white", width, height);

    fill = newclienthudelem(self);
    fill.horzalign = "center";
    fill.vertalign = "bottom";
    fill.alignx = "left";
    fill.aligny = "middle";
    fill.x = x;
    fill.y = y;
    fill.color = (0.2, 0.85, 0.3);
    fill.alpha = 0.9;
    fill.foreground = true;
    fill.archived = false;
    fill.hidewheninmenu = true;
    fill.sort = 1;
    fill setshader("white", width, height);

    text = newclienthudelem(self);
    text.horzalign = "center";
    text.vertalign = "bottom";
    text.alignx = "left";
    text.aligny = "middle";
    text.x = x + width + int(8 * ui_scale());
    text.y = y;
    text.font = "default";
    text.fontscale = 1.2 * ui_scale();
    text.color = (1, 1, 1);
    text.foreground = true;
    text.archived = false;
    text.hidewheninmenu = true;

    self.hq_health_bar = fill;
    self thread health_bar_cleanup(back, fill, text);

    last_health = -1;
    last_max = -1;
    hidden = false;
    for (;;)
    {
        // hidden while the pre-game lobby is open
        if (in_pregame() != hidden)
        {
            hidden = in_pregame();
            last_health = -1;
            if (hidden)
            {
                back.alpha = 0;
                fill.alpha = 0;
                text.alpha = 0;
            }
            else
            {
                back.alpha = 0.5;
                text.alpha = 1;
            }
        }
        if (hidden)
        {
            wait(0.1);
            continue;
        }

        health = 0;
        if (isalive(self) && isdefined(self.health))
            health = self.health;
        if (health < 0)
            health = 0;
        most = 100;
        if (isdefined(self.maxhealth) && self.maxhealth > 0)
            most = self.maxhealth;

        if (health != last_health || most != last_max)
        {
            last_health = health;
            last_max = most;

            part = float(health) / most;
            if (part > 1)
                part = 1;
            size = int(width * part);
            if (size < 1)
            {
                fill.alpha = 0;
                size = 1;
            }
            else
                fill.alpha = 0.9;
            fill setshader("white", size, height);

            if (part > 0.5)
                fill.color = (0.2, 0.85, 0.3);
            else if (part > 0.25)
                fill.color = (0.95, 0.8, 0.2);
            else
                fill.color = (0.9, 0.2, 0.2);

            // A number field, not new text on every hit: each new HUD text goes to all
            // players as a must-arrive message, and players still loading fell out of sync.
            text setvalue(health);
        }
        wait(0.1);
    }
}

function health_bar_cleanup(back, fill, text)
{
    self util::waittill_any("hq_health_bar_off", "disconnect");
    self.hq_health_bar = undefined;
    if (isdefined(back))
        back destroy();
    if (isdefined(fill))
        fill destroy();
    if (isdefined(text))
        text destroy();
}

function toggle_round_timer()
{
    turn_on = !isdefined(self.hq_round_wanted) || !self.hq_round_wanted;
    if (turn_on)
    {
        if (!isdefined(self.hq_round_clock))
            self thread show_timer("round");
    }
    else
        self notify("hq_round_timer_off");
    self save_setting("round", turn_on);
}

function toggle_map_timer()
{
    turn_on = !isdefined(self.hq_map_wanted) || !self.hq_map_wanted;
    if (turn_on)
    {
        if (!isdefined(self.hq_map_clock))
            self thread show_timer("map");
    }
    else
        self notify("hq_map_timer_off");
    self save_setting("map", turn_on);
}

function toggle_damage_numbers()
{
    turn_off = !isdefined(self.hq_numbers_off) || !self.hq_numbers_off;
    self save_setting("numbers", !turn_off);
}

function toggle_counter()
{
    turn_on = !isdefined(self.hq_counter_wanted) || !self.hq_counter_wanted;
    if (turn_on)
    {
        if (!isdefined(self.hq_counter))
            self thread zombie_counter();
    }
    else
        self notify("hq_counter_off");
    self save_setting("counter", turn_on);
}

// Settings are kept per player in headquarters/settings.txt, one entry each:
// <id>|<counter 0/1>|<damage numbers 0/1>|<round duration 0/1>|<map duration 0/1>|<health bar 0/1>. An entry
// without the damage numbers value (saved before they existed) has them on; missing timer
// values are off. They are applied when a player joins, on every map.
function setting_id()
{
    return "" + self getxuid();
}

function settings_path()
{
    return "headquarters/settings.txt";
}

function settings_lines()
{
    if (!fileexists(settings_path()))
        return array();
    text = readfile(settings_path());
    if (!isdefined(text) || text == "")
        return array();
    return strtok(text, ",");
}

// Position of a setting inside a player's entry (0 is the id).
function setting_slot(name)
{
    if (name == "numbers")
        return 2;
    if (name == "round")
        return 3;
    if (name == "map")
        return 4;
    if (name == "health")
        return 5;
    return 1;
}

function stored_setting(name, fallback)
{
    lines = settings_lines();
    mine = self setting_id();
    slot = setting_slot(name);
    for (index = 0; index < lines.size; index++)
    {
        parts = strtok(lines[index], "|");
        if (parts.size >= 2 && parts[0] == mine)
        {
            if (parts.size > slot)
                return parts[slot] == "1";
            return fallback;
        }
    }
    return fallback;
}

function setting_flag(on)
{
    if (on)
        return "1";
    return "0";
}

function save_setting(name, value)
{
    if (name == "counter")
        self.hq_counter_wanted = value;
    if (name == "numbers")
        self.hq_numbers_off = !value;
    if (name == "round")
        self.hq_round_wanted = value;
    if (name == "map")
        self.hq_map_wanted = value;
    if (name == "health")
        self.hq_health_wanted = value;

    counter = isdefined(self.hq_counter_wanted) && self.hq_counter_wanted;
    numbers = !(isdefined(self.hq_numbers_off) && self.hq_numbers_off);
    show_round = isdefined(self.hq_round_wanted) && self.hq_round_wanted;
    show_map = isdefined(self.hq_map_wanted) && self.hq_map_wanted;
    show_health = isdefined(self.hq_health_wanted) && self.hq_health_wanted;

    lines = settings_lines();
    mine = self setting_id();
    entry = mine + "|" + setting_flag(counter) + "|" + setting_flag(numbers) + "|" + setting_flag(show_round) + "|" + setting_flag(show_map) + "|" + setting_flag(show_health);

    text = "";
    found = false;
    for (index = 0; index < lines.size; index++)
    {
        parts = strtok(lines[index], "|");
        line = lines[index];
        if (parts.size >= 2 && parts[0] == mine)
        {
            line = entry;
            found = true;
        }
        if (text != "")
            text += ",";
        text += line;
    }
    if (!found)
    {
        if (text != "")
            text += ",";
        text += entry;
    }
    writefile(settings_path(), text);
}

// Looks for players who have just arrived and switches on what they had on last time.
function load_player_settings()
{
    level endon("end_game");
    for (;;)
    {
        players = getplayers();
        for (index = 0; index < players.size; index++)
        {
            player = players[index];
            if (!isdefined(player) || isdefined(player.hq_settings_loaded) || !isdefined(player.sessionstate))
                continue;
            // Wait until their game has finished loading before building their HUD.
            if (isdefined(level.midnight_player_loaded) && !(player [[level.midnight_player_loaded]]()))
                continue;
            player.hq_settings_loaded = true;
            player.hq_counter_wanted = player stored_setting("counter", false);
            player.hq_numbers_off = !(player stored_setting("numbers", true));
            if (player.hq_counter_wanted && !isdefined(player.hq_counter))
                player thread zombie_counter();
            player.hq_round_wanted = player stored_setting("round", false);
            player.hq_map_wanted = player stored_setting("map", false);
            if (player.hq_round_wanted && !isdefined(player.hq_round_clock))
                player thread show_timer("round");
            if (player.hq_map_wanted && !isdefined(player.hq_map_clock))
                player thread show_timer("map");
            player.hq_health_wanted = player stored_setting("health", false);
            if (player.hq_health_wanted && !isdefined(player.hq_health_bar))
                player thread show_health_bar();
        }
        wait(1);
    }
}

// When the current round began. The round number changes when a new round starts.
// True while the pregame plugin's lobby has not finished. The clocks hold at zero until then.
function pregame_waiting()
{
    if (getdvarstring("plugin_pregame") == "0" || isdefined(level.pregame_done))
        return false;
    if (isdefined(level.round_number) && level.round_number > 1)
        return false;
    return true;
}

function track_round()
{
    last = -1;
    for (;;)
    {
        if (pregame_waiting())
        {
            level.hq_map_start = gettime();
            level.hq_round_start = gettime();
            level.hq_pregame_held = true;
        }
        else if (isdefined(level.hq_pregame_held))
        {
            level.hq_pregame_held = undefined;
            level.hq_map_start = gettime();
            level.hq_round_start = gettime();
            level notify("hq_round_changed");
        }
        if (isdefined(level.round_number) && level.round_number != last)
        {
            if (last == -1 && !isdefined(level.hq_pregame_held))
                level.hq_map_start = gettime();
            if (!isdefined(level.hq_pregame_held))
                level.hq_round_start = gettime();
            last = level.round_number;
            level notify("hq_round_changed");
        }
        wait(0.25);
    }
}

function round_start_time()
{
    if (isdefined(level.hq_round_start))
        return level.hq_round_start;
    return 0;
}

// The match began when the first round was first seen; before that, from map load.
function map_start_time()
{
    if (isdefined(level.hq_map_start))
        return level.hq_map_start;
    return 0;
}

// Round or map duration under the zombie counter. The game clock counts it on the screen,
// so nothing is sent every second. Kind is "round" or "map".
function show_timer(kind)
{
    self endon("disconnect");
    if (kind == "round")
        self endon("hq_round_timer_off");
    else
        self endon("hq_map_timer_off");

    // Not shown in the pre-game lobby; it starts when the match does.
    while (pregame_waiting())
        wait(0.25);

    y = getdvarint("hq_counter_y", -60) + 44;
    text = "Map time";
    if (kind == "round")
    {
        y = getdvarint("hq_counter_y", -60) + 22;
        text = "Round time";
    }

    label = newclienthudelem(self);
    label.horzalign = "left";
    label.vertalign = "middle";
    label.alignx = "left";
    label.aligny = "middle";
    label.x = getdvarint("hq_counter_x", 12);
    label.y = y;
    label.font = "default";
    label.fontscale = 1.3 * ui_scale();
    label.color = (0.43, 0.8, 1);
    label.foreground = true;
    label.archived = false;
    label settext(text);

    clock = newclienthudelem(self);
    clock.horzalign = "left";
    clock.vertalign = "middle";
    clock.alignx = "left";
    clock.aligny = "middle";
    clock.x = label.x + int(info_column() * ui_scale());
    clock.y = y;
    clock.font = "default";
    clock.fontscale = 1.3 * ui_scale();
    clock.color = (1, 1, 1);
    clock.foreground = true;
    clock.archived = false;

    self sb_track(label);
    self sb_track(clock);
    if (kind == "round")
        self.hq_round_clock = clock;
    else
        self.hq_map_clock = clock;
    self thread timer_cleanup(kind, label, clock);

    // The round clock starts again each round. The map clock is set once and left to run:
    // setting it again made it stop after about 30 seconds.
    for (;;)
    {
        if (kind == "round")
            started = round_start_time();
        else
            started = map_start_time();
        elapsed = (gettime() - started) / 1000;
        if (elapsed < 0)
            elapsed = 0;
        clock settimerup(elapsed);

        if (kind == "round")
            level waittill("hq_round_changed");
        else
            level waittill("hq_map_clock_never");
    }
}

function timer_cleanup(kind, label, clock)
{
    if (kind == "round")
        self util::waittill_any("hq_round_timer_off", "disconnect");
    else
        self util::waittill_any("hq_map_timer_off", "disconnect");

    if (kind == "round")
        self.hq_round_clock = undefined;
    else
        self.hq_map_clock = undefined;
    if (isdefined(label))
        label destroy();
    if (isdefined(clock))
        clock destroy();
}

// Zombies left in the round: the ones alive plus the ones still to spawn.
// The zombie counter and both timers share one value column (hq_info_column), so their
// numbers line up.
function info_column()
{
    return getdvarint("hq_info_column", 80);
}

// The round and map timers only show while the scoreboard is held open. The server
// cannot see the scoreboard, so the client menu script (lp_midnight) reports it with
// "hq:sb:1" / "hq:sb:0". A player without the updated client file never reports, and
// keeps seeing them all the time. Turn it off with: set hq_info_scoreboard_only 0
function sb_track(elem)
{
    if (!isdefined(self.hq_sb_hud))
        self.hq_sb_hud = array();
    self.hq_sb_hud[self.hq_sb_hud.size] = elem;
    elem.alpha = self sb_alpha();

    if (isdefined(self.hq_sb_watch))
        return;
    self.hq_sb_watch = true;
    self thread sb_listen();
    self thread sb_apply();
}

// True while the pre-game lobby window is up: the HQ overlays stay hidden behind it.
function in_pregame()
{
    return isdefined(level.pregame_active) && level.pregame_active;
}

function sb_alpha()
{
    if (in_pregame())
        return 0;
    if (getdvarstring("hq_info_scoreboard_only", "1") != "1")
        return 1;
    if (!isdefined(self.hq_sb_client))
        return 1;
    if (isdefined(self.hq_scoreboard) && self.hq_scoreboard)
        return 1;
    return 0;
}

function sb_listen()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("menuresponse", menu, response);
        if (!isdefined(response))
            continue;
        if (response == "hq:sb:1")
            open = true;
        else if (response == "hq:sb:0")
            open = false;
        else
            continue;

        self.hq_sb_client = true;
        if (!isdefined(self.hq_scoreboard) || self.hq_scoreboard != open)
        {
            self.hq_scoreboard = open;
            self notify("hq_sb_changed");
        }
    }
}

function sb_apply()
{
    self endon("disconnect");
    for (;;)
    {
        self util::waittill_any_timeout(1, "hq_sb_changed");
        alpha = self sb_alpha();
        kept = array();
        for (index = 0; index < self.hq_sb_hud.size; index++)
        {
            elem = self.hq_sb_hud[index];
            if (!isdefined(elem))
                continue;
            elem.alpha = alpha;
            kept[kept.size] = elem;
        }
        self.hq_sb_hud = kept;
    }
}

function zombie_counter()
{
    self endon("disconnect");
    self endon("hq_counter_off");

    label = newclienthudelem(self);
    label.horzalign = "left";
    label.vertalign = "middle";
    label.alignx = "left";
    label.aligny = "middle";
    label.x = getdvarint("hq_counter_x", 12);
    label.y = getdvarint("hq_counter_y", -60);
    label.font = "default";
    label.fontscale = 1.3 * ui_scale();
    label.color = (0.43, 0.8, 1);
    label.foreground = true;
    label.archived = false;
    label settext("Zombies");

    number = newclienthudelem(self);
    number.horzalign = "left";
    number.vertalign = "middle";
    number.alignx = "left";
    number.aligny = "middle";
    number.x = label.x + int(info_column() * ui_scale());
    number.y = label.y;
    number.font = "default";
    number.fontscale = 1.3 * ui_scale();
    number.color = (1, 1, 1);
    number.foreground = true;
    number.archived = false;

    self.hq_counter = number;
    // Always shown (not tied to the scoreboard like the timers), except behind the pre-game lobby.
    self thread counter_cleanup(label, number);

    last = -1;
    for (;;)
    {
        shown = 1;
        if (in_pregame())
            shown = 0;
        label.alpha = shown;
        number.alpha = shown;

        left = getaiteamarray(level.zombie_team).size;
        if (isdefined(level.zombie_total))
            left += level.zombie_total;
        if (left != last)
        {
            number setvalue(left);
            last = left;
        }
        wait(0.25);
    }
}

function counter_cleanup(label, number)
{
    self util::waittill_any("hq_counter_off", "disconnect");
    self.hq_counter = undefined;
    if (isdefined(label))
        label destroy();
    if (isdefined(number))
        number destroy();
}

// Everyone else in the match. Clicking a name opens that player's page.
function players_page()
{
    page = spawnstruct();
    page.heading = "PLAYERS";
    page.rows = array();

    players = getplayers();
    for (index = 0; index < players.size; index++)
    {
        other = players[index];
        if (!isdefined(other) || other == self)
            continue;
        page.rows[page.rows.size] = page_row(other.name, "pl_" + other getentitynumber());
    }

    if (page.rows.size == 0)
        page.rows[0] = buy_row("No other players are here", &no_other_players);
    return page;
}

function no_other_players()
{
    self iprintln("There is nobody else in the match");
}

function player_by_number(number)
{
    players = getplayers();
    for (index = 0; index < players.size; index++)
    {
        if (isdefined(players[index]) && (players[index] getentitynumber()) == number)
            return players[index];
    }
    return undefined;
}

// What you can do to one player. The value of a row is "<entity number>:<amount>".
function player_page(number)
{
    page = spawnstruct();
    page.rows = array();

    other = player_by_number(number);
    if (!isdefined(other))
    {
        page.heading = "PLAYER";
        page.rows[0] = buy_row("This player has left", &no_other_players);
        return page;
    }

    page.heading = other.name;
    amounts = array(250, 500, 750, 1000);
    for (index = 0; index < amounts.size; index++)
    {
        row = buy_row("Give " + amounts[index] + " points", &give_points);
        row.value = number + ":" + amounts[index];
        page.rows[page.rows.size] = row;
    }
    return page;
}

// Takes the points from the giver. Nothing moves unless they can pay all of it.
function give_points(value)
{
    parts = strtok(value, ":");
    if (parts.size != 2)
        return;

    other = player_by_number(int(parts[0]));
    amount = int(parts[1]);
    if (!isdefined(other) || other == self)
    {
        self iprintln("That player is no longer here");
        return;
    }
    if (amount != 250 && amount != 500 && amount != 750 && amount != 1000)
        return;
    if (!self can_afford(amount))
        return;

    self zm_score::minus_to_player_score(amount);
    // Points handed over are not earned points, so the multiplier leaves them alone.
    other.hq_bonus_skip = gettime() + 300;
    other zm_score::add_to_player_score(amount, false);
    self playlocalsound("zmb_cha_ching");
    other playlocalsound("zmb_cha_ching");
    self iprintln("Gave " + amount + " points to " + other.name);
    other iprintln(self.name + " gave you " + amount + " points");
}

// A card for the right side of the window. In desc, # starts a new line and [PCT] is a
// percent sign. The Current > Next line is left out when there is nothing to compare.
function hq_card(title, cost, button, desc)
{
    card = spawnstruct();
    card.title = title;
    card.current = "";
    card.next = "";
    card.cost = cost;
    card.button = button;
    card.desc = desc;
    return card;
}

// Guns the ammo purchase can refill: the gun in hand first, then the others.
function refillable_guns()
{
    found = array();
    held = self getcurrentweapon();
    primaries = self getweaponslistprimaries();
    for (index = 0; index < primaries.size; index++)
    {
        if (primaries[index] == held && self ammo_refillable(held))
            found[found.size] = held;
    }
    for (index = 0; index < primaries.size; index++)
    {
        if (primaries[index] != held && self ammo_refillable(primaries[index]))
            found[found.size] = primaries[index];
    }
    return found;
}

function gun_short(weapon)
{
    name = weapon_label(base_name(weapon));
    if (ammo_is_pap(weapon))
        name += " PaP";
    return name;
}

// Names for grenades, tactical items and mines. Anything else is tidied up from its name.
function item_label(weapon)
{
    if (!isdefined(weapon) || weapon == level.weaponnone)
        return undefined;

    switch (weapon.name)
    {
        case "frag_grenade": return "Frag Grenade";
        case "sticky_grenade": return "Semtex";
        case "cymbal_monkey": return "Monkey Bomb";
        case "octobomb": return "Octobomb";
        case "black_hole_bomb": return "Gersh Device";
        case "quantum_bomb": return "Quantum Bomb";
        case "emp_grenade": return "EMP Grenade";
        case "claymore": return "Claymore";
        case "bouncingbetty": return "Bouncing Betty";
    }

    words = strtok(weapon.name, "_");
    label = "";
    for (index = 0; index < words.size; index++)
    {
        if (words[index] == "zm" || words[index] == "extra")
            continue;
        if (label != "")
            label += " ";
        label += words[index];
    }
    return label;
}

function perk_label(perk)
{
    switch (perk)
    {
        case "specialty_armorvest": return "Juggernog";
        case "specialty_quickrevive": return "Quick Revive";
        case "specialty_fastreload": return "Speed Cola";
        case "specialty_doubletap2": return "Double Tap";
        case "specialty_staminup": return "Stamin-Up";
        case "specialty_additionalprimaryweapon": return "Mule Kick";
        case "specialty_deadshot": return "Deadshot";
        case "specialty_widowswine": return "Widow's Wine";
        case "specialty_electriccherry": return "Electric Cherry";
        case "specialty_phdflopper": return "PHD Flopper";
        case "specialty_vultureaid": return "Vulture Aid";
        case "specialty_whoswho": return "Who's Who";
    }

    words = strtok(perk, "_");
    label = "";
    for (index = 0; index < words.size; index++)
    {
        if (words[index] == "specialty")
            continue;
        if (label != "")
            label += " ";
        label += words[index];
    }
    return label;
}

function armory_page()
{
    page = spawnstruct();
    page.heading = "ARMORY";

    // Ammo: a button for each gun carried, the gun in hand first.
    guns = self refillable_guns();
    ammo_row = buy_row("Purchase ammo", &buy_ammo);
    ammo_row.refresh = true;
    desc = "Refills magazines and reserves#Prices increase per purchase";
    card = hq_card("Ammo", undefined, undefined, desc);
    ammo_row.options = array();
    for (index = 0; index < guns.size && index < 3; index++)
    {
        name = gun_short(guns[index]);
        now = self ammo_cost(guns[index]);
        after = self ammo_cost(guns[index], 1);
        if (name.size > 15)
            name = getsubstr(name, 0, 14) + ".";
        label = "Ammo: " + name + " - " + now + " > " + after;
        if (index == 0)
        {
            ammo_row.value = guns[index];
            card.button = label;
        }
        else
        {
            option = buy_row(label, &buy_ammo);
            option.value = guns[index];
            ammo_row.options[ammo_row.options.size] = option;
            if (index == 1)
                card.upgrade = label;
            else
                card.upgrade2 = label;
        }
    }
    if (guns.size == 0)
        card.desc += "#No gun to refill";
    ammo_row.card = card;

    // Grenades
    lethal = item_label(self zm_utility::get_player_lethal_grenade());
    grenade_desc = "Refills your lethal grenades#";
    if (isdefined(lethal))
        grenade_desc += "Refills: " + lethal;
    else
        grenade_desc += "You have none to refill";
    grenade_row = buy_row("Purchase grenades", &buy_grenades);
    grenade_row.refresh = true;
    grenade_row.card = hq_card("Grenades", "350", "Purchase", grenade_desc);

    // Equipment
    tactical = item_label(self zm_utility::get_player_tactical_grenade());
    mine = item_label(self.current_placeable_mine);
    equipment_desc = "Refills tactical and mines";
    if (isdefined(tactical))
        equipment_desc += "#Tactical: " + tactical;
    if (isdefined(mine))
        equipment_desc += "#Mine: " + mine;
    if (!isdefined(tactical) && !isdefined(mine))
        equipment_desc += "#You have none to refill";
    equipment_row = buy_row("Purchase equipment", &buy_equipment);
    equipment_row.refresh = true;
    equipment_row.card = hq_card("Equipment", "500", "Purchase", equipment_desc);

    // Perks: the ones this player is missing
    missing = self missing_map_perks();
    perks_row = buy_row("Purchase all map perks", &buy_all_perks);
    perks_row.refresh = true;
    if (missing.size > 0)
    {
        perk_desc = "Missing perks (" + missing.size + "):";
        // Two columns: @ splits a line in the card.
        for (index = 0; index < missing.size; index++)
        {
            if (index % 2 == 0)
                perk_desc += "#" + perk_label(missing[index].perk);
            else
                perk_desc += "@" + perk_label(missing[index].perk);
        }
        perks_row.card = hq_card("Map Perks", "" + self perks_total(missing), "Purchase all", perk_desc);
    }
    else
        perks_row.card = hq_card("Map Perks", undefined, undefined, "You have every perk on this map");

    // Weapons and attachments have no card: clicking them opens the submenu.
    weapons_row = page_row("Purchase weapon", "weapons");
    attachments_row = page_row("Purchase attachments", "attachments");

    if (is_roguelike())
        page.rows = array(ammo_row, grenade_row, equipment_row, weapons_row, attachments_row);
    else
        page.rows = array(ammo_row, grenade_row, equipment_row, perks_row, weapons_row, attachments_row);
    return page;
}

// One row per tier. The card says what the tier can roll.
function weapons_page()
{
    page = spawnstruct();
    page.rows = array();
    page.heading = "PURCHASE WEAPON";

    categories = weapon_categories();
    for (index = 0; index < categories.size; index++)
    {
        category = categories[index];
        pool = map_weapons(category);
        if (pool.size == 0)
            continue;

        open = self rollable_weapons(category);
        desc = "Roll a random weapon from this tier";
        if (open.size == 0)
            desc += "#Nothing left to roll";

        row = buy_row(category_label(category), &buy_random_weapon);
        row.value = category;
        row.refresh = true;
        if (open.size > 0)
            row.card = hq_card(category_label(category), "" + category_price(category), "Purchase random", desc);
        else
            row.card = hq_card(category_label(category), "" + category_price(category), undefined, desc);
        page.rows[page.rows.size] = row;
    }
    return page;
}

function buy_row(label, select)
{
    row = spawnstruct();
    row.label = label;
    row.select = select;
    return row;
}

function page_row(label, page)
{
    row = spawnstruct();
    row.label = label;
    row.page = page;
    return row;
}

// Points are taken only when something was actually refilled.
function can_afford(cost)
{
    // Roguelike picks go through the normal purchase code for free.
    if (isdefined(self.hq_free) && self.hq_free)
        return true;
    if (self zm_score::can_player_purchase(cost))
        return true;

    self iprintln("Not enough points");
    return false;
}

function charge(cost, message)
{
    if (isdefined(self.hq_free) && self.hq_free)
    {
        self playlocalsound("zmb_cha_ching");
        self iprintln(message);
        return;
    }
    self zm_score::minus_to_player_score(cost);
    self playlocalsound("zmb_cha_ching");
    self iprintln(message);
}

// Every perk with a machine on this map that the player does not have yet, with its price.
function missing_map_perks()
{
    missing = array();
    seen = array();
    if (!isdefined(level._custom_perks))
        return missing;

    machines = getentarray("zombie_vending", "targetname");
    for (index = 0; index < machines.size; index++)
    {
        if (!isdefined(machines[index].script_noteworthy))
            continue;
        perk = machines[index].script_noteworthy;
        if (isdefined(seen[perk]))
            continue;
        seen[perk] = true;
        if (!isdefined(level._custom_perks[perk]) || self hasperk(perk))
            continue;

        cost = perk_price(perk);
        if (!isdefined(cost))
            continue;
        entry = spawnstruct();
        entry.perk = perk;
        entry.cost = cost;
        missing[missing.size] = entry;
    }
    return missing;
}

// The price on the machine. Some perks (Quick Revive) store a function that works it out.
function perk_price(perk)
{
    cost = level._custom_perks[perk].cost;
    if (!isdefined(cost))
        return undefined;
    if (!isint(cost) && !isfloat(cost))
        cost = [[cost]]();
    if (!isdefined(cost))
        return undefined;
    return int(cost);
}

function perks_total(list)
{
    total = 0;
    for (index = 0; index < list.size; index++)
        total += list[index].cost;
    return total;
}

function buy_all_perks()
{
    if (self rogue_shop_locked())
        return;
    if (!isdefined(self.num_perks))
        return;

    missing = self missing_map_perks();
    if (missing.size == 0)
    {
        self iprintln("You already have every perk on this map");
        return;
    }

    total = self perks_total(missing);
    if (!self can_afford(total))
        return;

    for (index = 0; index < missing.size; index++)
        self zm_perks::give_perk(missing[index].perk, false);
    self charge(total, "Bought " + missing.size + " perks");
}

function ammo_is_pap(weapon)
{
    return isdefined(weapon) && weapon != level.weaponnone && zm_weapons::is_weapon_upgraded(weapon);
}

function ammo_buys(pap)
{
    if (pap)
    {
        if (!isdefined(self.hq_ammo_buys_pap))
            self.hq_ammo_buys_pap = 0;
        return self.hq_ammo_buys_pap;
    }
    if (!isdefined(self.hq_ammo_buys_normal))
        self.hq_ammo_buys_normal = 0;
    return self.hq_ammo_buys_normal;
}

// Normal guns 750 (+5% per ammo purchase), Pack-a-Punched guns 4500 (+3% per purchase),
// counted per player, to the nearest 10.
function ammo_cost(weapon, extra)
{
    pap = ammo_is_pap(weapon);
    cost = 750.0;
    rise = 1.05;
    if (pap)
    {
        cost = 4500.0;
        rise = 1.03;
    }
    buys = self ammo_buys(pap);
    if (isdefined(extra))
        buys += extra;
    for (index = 0; index < buys; index++)
        cost *= rise;
    // The rising price stops at 5500 (hq_ammo_cost_cap), normal and Pack-a-Punched alike.
    cap = getdvarint("hq_ammo_cost_cap", 5500);
    if (cap > 0 && cost > cap)
        cost = cap;
    return int((cost + 5) / 10) * 10;
}

// A gun the ammo purchase can refill.
function ammo_refillable(weapon)
{
    return isdefined(weapon) && weapon != level.weaponnone && !zm_utility::is_hero_weapon(weapon) &&
        !(isdefined(level.zombie_weapons_no_max_ammo) && isdefined(level.zombie_weapons_no_max_ammo[weapon.name]));
}

// Refills the given gun, or the one in hand when none is given.
function buy_ammo(weapon)
{
    if (!isdefined(weapon))
        weapon = self getcurrentweapon();
    if (!self ammo_refillable(weapon))
    {
        self iprintln("This weapon cannot be refilled");
        return;
    }
    if (!(self hasweapon(weapon)))
    {
        self iprintln("You no longer carry that weapon");
        return;
    }
    cost = self ammo_cost(weapon);
    if (!self can_afford(cost))
        return;

    before = self ammo_with_held(weapon);
    self givemaxammo(weapon);
    self setweaponammoclip(weapon, weapon.clipsize);
    if (isdefined(weapon.dualwieldweapon) && weapon.dualwieldweapon != level.weaponnone)
        self setweaponammoclip(weapon.dualwieldweapon, weapon.dualwieldweapon.clipsize);

    self refill_reserve(weapon);
    if ((self ammo_with_held(weapon)) > before)
    {
        self charge(cost, "Ammo refilled");
        // Each purchase makes the next one dearer: 5% for normal guns, 3% for Pack-a-Punched ones.
        if (ammo_is_pap(weapon))
            self.hq_ammo_buys_pap = (self ammo_buys(true)) + 1;
        else
            self.hq_ammo_buys_normal = (self ammo_buys(false)) + 1;
    }
    else
        self iprintln("Ammo is already full");
}

function ammo_total(weapon)
{
    total = (self getweaponammoclip(weapon)) + (self getweaponammostock(weapon));
    if (isdefined(weapon.dualwieldweapon) && weapon.dualwieldweapon != level.weaponnone)
        total += self getweaponammoclip(weapon.dualwieldweapon);
    return total;
}

function ammo_with_held(weapon)
{
    total = self ammo_total(weapon);
    if (isdefined(self.hq_pool) && is_gun(weapon) && isdefined(self.hq_pool[base_name(weapon)]))
        total += self.hq_pool[base_name(weapon)];
    return total;
}

// Returns 1 if refilled, 0 if already full, -1 if not carried.
function refill_item(weapon)
{
    if (!isdefined(weapon) || weapon == level.weaponnone || !(self hasweapon(weapon)))
        return -1;

    before = self ammo_total(weapon);
    self givemaxammo(weapon);
    if (self ammo_total(weapon) > before)
        return 1;
    return 0;
}

function buy_grenades()
{
    if (!self can_afford(350))
        return;

    result = self refill_item(self zm_utility::get_player_lethal_grenade());
    // the extra grenades from the Grenade Reserve upgrade are refilled too
    if (result >= 0 && self fill_nade_pool())
        result = 1;
    if (result == 1)
        self charge(350, "Grenades refilled");
    else if (result == 0)
        self iprintln("Grenades are already full");
    else
        self iprintln("You have no grenades to refill");
}

// Tactical grenades (monkey bombs and the like) and placeable mines.
function buy_equipment()
{
    if (!self can_afford(500))
        return;

    tactical = self refill_item(self zm_utility::get_player_tactical_grenade());
    mine = self refill_item(self.current_placeable_mine);
    if (tactical == 1 || mine == 1)
        self charge(500, "Equipment refilled");
    else if (tactical == 0 || mine == 0)
        self iprintln("Equipment is already full");
    else
        self iprintln("You have no equipment to refill");
}

// Weapons come from the loaded map's own list, level.zombie_weapons.
function weapon_categories()
{
    return array("pistol", "smg", "ar", "shotgun", "lmg", "sniper", "launcher", "other", "wonder");
}

function category_label(category)
{
    switch (category)
    {
        case "pistol": return "Pistols";
        case "smg": return "SMGs";
        case "ar": return "Rifles";
        case "shotgun": return "Shotguns";
        case "lmg": return "LMGs";
        case "sniper": return "Snipers";
        case "launcher": return "Launchers";
        case "wonder": return "Wonder weapons";
    }
    return "Other";
}

// Placeholder prices, one per category.
function category_price(category)
{
    switch (category)
    {
        case "pistol": return 500;
        case "smg": return 1200;
        case "shotgun": return 1500;
        case "ar": return 1800;
        case "sniper": return 2000;
        case "lmg": return 2500;
        case "launcher": return 3000;
        case "wonder": return 10000;
    }
    return 1500;
}

// Custom guns whose names do not say what they are (the RUST map's set).
function listed_category(name)
{
    switch (name)
    {
        case "iw8_357":
        case "iw8_beretta93r":
        case "iw8_m19":
        case "iw8_stechkin_apb":
        case "iw8_x16":
            return "pistol";
        case "iw8_ak74u":
        case "iw8_aug_smg":
        case "iw8_bizon":
        case "iw8_cx9":
        case "iw8_fennec":
        case "iw8_iso":
        case "iw8_m4a1_smg":
        case "iw8_mini_uzi":
        case "iw8_mp5":
        case "iw8_mp7":
        case "iw8_p90":
        case "iw8_striker45":
        case "iw8_uzi":
        case "t9_tec9":
        case "t9_ppsh41_drum":
            return "smg";
        case "iw8_725":
        case "iw8_jak12":
        case "iw8_model680":
        case "iw8_origin12":
        case "iw8_r90":
        case "iw8_vlkrogue":
        case "t9_streetsweeper":
            return "shotgun";
        case "iw8_ak47":
        case "iw8_an94":
        case "iw8_asval":
        case "iw8_aug_ar":
        case "iw8_cr56":
        case "iw8_fal":
        case "iw8_fr556":
        case "iw8_g36k":
        case "iw8_grau556":
        case "iw8_kilo141":
        case "iw8_m13":
        case "iw8_m4a1":
        case "iw8_oden":
        case "iw8_ram7":
        case "iw8_scar17s":
            return "ar";
        case "iw8_ax50":
        case "iw8_dragunov":
        case "iw8_ebr14":
        case "iw8_hdr":
        case "iw8_kar98k_irons":
        case "iw8_mk2carbine":
        case "iw8_rytecamr":
        case "iw8_sks":
        case "iw8_spr208_irons":
            return "sniper";
        case "iw8_aug_lmg":
        case "iw8_bruenmk9":
        case "iw8_finn":
        case "iw8_holger26":
        case "iw8_m91":
        case "iw8_mg34":
        case "iw8_pkm":
        case "iw8_raalmg":
        case "iw8_rpk":
        case "iw8_sa87":
        case "t9_m60":
        case "t9_rpd":
            return "lmg";
        case "iw8_rpg7":
        case "spike_launcher":
            return "launcher";
        case "iw8_chainsaw":
        case "iw8_minigun":
        case "t9_nail_gun":
            return "other";
    }
    return undefined;
}

// By name first, then by the game's weapon class.
function weapon_category(weapon)
{
    name = weapon.name;
    wonder = array("ray_gun", "raygun", "thundergun", "tesla_gun", "idgun", "shrink_ray",
        "microwavegun", "staff_", "elemental_bow", "hero_mirg2000", "slipgun", "lz52_limbo");
    for (index = 0; index < wonder.size; index++)
    {
        if (issubstr(name, wonder[index]))
            return "wonder";
    }

    listed = listed_category(name);
    if (isdefined(listed))
        return listed;

    parts = strtok(name, "_");
    switch (parts[0])
    {
        case "pistol":
        case "smg":
        case "ar":
        case "shotgun":
        case "lmg":
        case "sniper":
        case "launcher":
            return parts[0];
    }

    // Snipers and rifles share a class, so unlisted ones go under Rifles.
    switch (weapon.weapclass)
    {
        case "pistol": return "pistol";
        case "smg": return "smg";
        case "spread": return "shotgun";
        case "rifle": return "ar";
        case "mg": return "lmg";
        case "rocketlauncher": return "launcher";
    }
    return "other";
}

// Grenades, equipment, melee and special weapons are not sold here.
function is_gun(weapon)
{
    if (weapon == level.weaponnone || zm_utility::is_hero_weapon(weapon))
        return false;

    lists = array(level.zombie_lethal_grenade_list, level.zombie_tactical_grenade_list,
        level.zombie_placeable_mine_list, level.zombie_melee_weapon_list, level.zombie_equipment_list);
    for (index = 0; index < lists.size; index++)
    {
        if (isdefined(lists[index]) && isdefined(lists[index][weapon]))
            return false;
    }

    // Guns a powerup hands out for a short time (the Death Machine on Verruckt) are not for sale.
    if (isdefined(level.zombie_powerup_weapon))
    {
        powerup_keys = getarraykeys(level.zombie_powerup_weapon);
        for (index = 0; index < powerup_keys.size; index++)
        {
            if (level.zombie_powerup_weapon[powerup_keys[index]] == weapon)
                return false;
        }
    }
    if (weapon.name == "minigun" || weapon.name == "death_machine" || weapon.name == "deathmachine" || weapon.name == "zombie_minigun")
        return false;

    skip = array("grenade", "knife", "bowie", "claymore", "bouncingbetty", "cymbal", "octobomb",
        "black_hole", "quantum", "shield", "frag_", "sticky", "melee", "bare_hands", "defaultweapon");
    for (index = 0; index < skip.size; index++)
    {
        if (issubstr(weapon.name, skip[index]))
            return false;
    }
    return true;
}

function map_weapons(category)
{
    found = array();
    if (!isdefined(level.zombie_weapons))
        return found;

    keys = getarraykeys(level.zombie_weapons);
    for (index = 0; index < keys.size; index++)
    {
        weapon = keys[index];
        if (isdefined(weapon) && is_gun(weapon) && weapon_category(weapon) == category &&
            zm_weapons::is_weapon_included(weapon))
            found[found.size] = weapon;
    }
    return found;
}

// Names for stock guns. Anything else shows its internal name.
function weapon_label(name)
{
    switch (name)
    {
        case "pistol_standard": return "MR6";
        case "pistol_burst": return "RK5";
        case "pistol_fullauto": return "L-CAR 9";
        case "pistol_m1911": return "M1911";
        case "pistol_c96": return "Mauser C96";
        case "pistol_revolver38": return "Bloodhound";
        case "smg_standard": return "Kuda";
        case "smg_versatile": return "VMP";
        case "smg_capacity": return "Weevil";
        case "smg_fastfire": return "Vesper";
        case "smg_burst": return "Pharo";
        case "smg_longrange": return "Razorback";
        case "smg_ak74u": return "AK-74u";
        case "smg_mp40_1940": return "MP40";
        case "smg_ppsh": return "PPSh-41";
        case "ar_standard": return "KN-44";
        case "ar_accurate": return "ICR-1";
        case "ar_cqb": return "HVK-30";
        case "ar_damage": return "Man-O-War";
        case "ar_longburst": return "M8A7";
        case "ar_marksman": return "Sheiva";
        case "ar_galil": return "Galil";
        case "ar_garand": return "MX Garand";
        case "ar_stg44": return "STG-44";
        case "shotgun_pump": return "KRM-262";
        case "shotgun_semiauto": return "205 Brecci";
        case "shotgun_fullauto": return "Haymaker 12";
        case "shotgun_precision": return "Argus";
        case "lmg_light": return "BRM";
        case "lmg_heavy": return "48 Dredge";
        case "lmg_slowfire": return "Gorgon";
        case "lmg_cqb": return "Dingo";
        case "lmg_mg08": return "MG08/15";
        case "sniper_fastbolt": return "Locus";
        case "sniper_fastsemi": return "Drakon";
        case "sniper_powerbolt": return "SVG-100";
        case "launcher_standard": return "XM-53";
        case "ray_gun": return "Ray Gun";
        case "raygun_mark2": return "Ray Gun Mark II";
        case "raygun_mark3": return "GKZ-45 Mk3";
        case "thundergun": return "Thundergun";
        case "tesla_gun": return "Wunderwaffe DG-2";
        case "idgun_0":
        case "idgun_genesis_0": return "Apothicon Servant";
        case "shrink_ray": return "31-79 JGb215";
        case "microwavegundw": return "Zap Guns";
        case "elemental_bow": return "Wrath of the Ancients";
        case "hero_mirg2000": return "KT-4";
        case "staff_air": return "Staff of Wind";
        case "staff_fire": return "Staff of Fire";
        case "staff_lightning": return "Staff of Lightning";
        case "staff_water": return "Staff of Ice";
        case "special_crossbow": return "Crossbow";
        case "iw8_357": return ".357";
        case "iw8_725": return "725";
        case "iw8_ak47": return "AK-47";
        case "iw8_ak74u": return "AKS-74U";
        case "iw8_an94": return "AN-94";
        case "iw8_asval": return "AS VAL";
        case "iw8_aug_ar": return "AUG";
        case "iw8_aug_lmg": return "AUG LMG";
        case "iw8_aug_smg": return "AUG SMG";
        case "iw8_ax50": return "AX-50";
        case "iw8_beretta93r": return "Renetti";
        case "iw8_bizon": return "PP19 Bizon";
        case "iw8_bruenmk9": return "Bruen Mk9";
        case "iw8_chainsaw": return "Chainsaw";
        case "iw8_cr56": return "CR-56 AMAX";
        case "iw8_cx9": return "CX-9";
        case "iw8_dragunov": return "Dragunov";
        case "iw8_ebr14": return "EBR-14";
        case "iw8_fal": return "FAL";
        case "iw8_fennec": return "Fennec";
        case "iw8_finn": return "FiNN LMG";
        case "iw8_fr556": return "FR 5.56";
        case "iw8_g36k": return "G36K";
        case "iw8_grau556": return "Grau 5.56";
        case "iw8_hdr": return "HDR";
        case "iw8_holger26": return "Holger-26";
        case "iw8_iso": return "ISO";
        case "iw8_jak12": return "JAK-12";
        case "iw8_kar98k_irons": return "Kar98k";
        case "iw8_kilo141": return "Kilo 141";
        case "iw8_m13": return "M13";
        case "iw8_m19": return "M19";
        case "iw8_m4a1": return "M4A1";
        case "iw8_m4a1_smg": return "M4A1 SMG";
        case "iw8_m91": return "M91";
        case "iw8_mg34": return "MG34";
        case "iw8_mini_uzi": return "Mini Uzi";
        case "iw8_minigun": return "Minigun";
        case "iw8_mk2carbine": return "MK2 Carbine";
        case "iw8_model680": return "Model 680";
        case "iw8_mp5": return "MP5";
        case "iw8_mp7": return "MP7";
        case "iw8_oden": return "Oden";
        case "iw8_origin12": return "Origin 12";
        case "iw8_p90": return "P90";
        case "iw8_pkm": return "PKM";
        case "iw8_r90": return "R9-0";
        case "iw8_raalmg": return "RAAL MG";
        case "iw8_ram7": return "RAM-7";
        case "iw8_rpg7": return "RPG-7";
        case "iw8_rpk": return "RPK";
        case "iw8_rytecamr": return "Rytec AMR";
        case "iw8_sa87": return "SA87";
        case "iw8_scar17s": return "SCAR-17";
        case "iw8_sks": return "SKS";
        case "iw8_spr208_irons": return "SP-R 208";
        case "iw8_stechkin_apb": return "Sykov";
        case "iw8_striker45": return "Striker 45";
        case "iw8_uzi": return "Uzi";
        case "iw8_vlkrogue": return "VLK Rogue";
        case "iw8_x16": return "X16";
        case "t9_m60": return "M60";
        case "t9_nail_gun": return "Nail Gun";
        case "t9_ppsh41_drum": return "PPSh-41 Drum";
        case "t9_rpd": return "RPD";
        case "t9_streetsweeper": return "Streetsweeper";
        case "t9_tec9": return "TEC-9";
        case "lz52_limbo": return "LZ-52 Limbo";
        case "spike_launcher": return "Spike Launcher";
        case "t7_raygun_mark2": return "Ray Gun Mark II";
        case "t6_slipgun": return "Sliquifier";
    }

    words = strtok(name, "_");
    label = words[0];
    for (index = 1; index < words.size; index++)
        label += " " + words[index];
    return label;
}

// The window holds 22 rows: 20 guns plus Previous and Next.
function weapon_page(category, number)
{
    weapons = map_weapons(category);
    per_page = 20;
    pages = int((weapons.size + per_page - 1) / per_page);

    page = spawnstruct();
    page.rows = array();
    page.heading = category_label(category) + "  /  " + category_price(category) + " POINTS";
    if (pages > 1)
        page.heading += "  /  PAGE " + (number + 1) + " OF " + pages;

    for (index = number * per_page; index < weapons.size && index < (number + 1) * per_page; index++)
    {
        row = buy_row(weapon_label(weapons[index].name), &buy_weapon);
        row.value = weapons[index];
        page.rows[page.rows.size] = row;
    }

    if (number > 0)
        page.rows[page.rows.size] = turn_row("Previous page", category, number - 1);
    if (number + 1 < pages)
        page.rows[page.rows.size] = turn_row("Next page", category, number + 1);
    return page;
}

function turn_row(label, category, number)
{
    row = page_row(label, "w_" + category + "_" + number);
    row.replace = true;
    return row;
}

// Rolls a random gun from the category, skipping anything already carried
// (or whose map limit is used up). Nothing is charged unless a gun is given.
function rollable_weapons(category)
{
    weapons = map_weapons(category);
    options = array();
    for (index = 0; index < weapons.size; index++)
    {
        weapon = weapons[index];
        if (self zm_weapons::has_weapon_or_upgrade(weapon))
            continue;
        if (isdefined(level.limited_weapons) && isdefined(level.limited_weapons[weapon]) &&
            !zm_weapons::limited_weapon_below_quota(weapon, undefined))
            continue;
        options[options.size] = weapon;
    }
    return options;
}

function buy_random_weapon(category)
{
    options = self rollable_weapons(category);
    if (options.size == 0)
    {
        self iprintln("No new " + category_label(category) + " left to roll");
        return;
    }

    self buy_weapon(array::random(options));
}

function buy_weapon(weapon)
{
    cost = category_price(weapon_category(weapon));
    if (self zm_weapons::has_weapon_or_upgrade(weapon))
    {
        self iprintln("You already carry that weapon");
        return;
    }
    if (isdefined(level.limited_weapons) && isdefined(level.limited_weapons[weapon]) &&
        !zm_weapons::limited_weapon_below_quota(weapon, undefined))
    {
        self iprintln("This weapon has reached the map's limit");
        return;
    }

    // With a full loadout the gun in hand is replaced, so it must be a primary.
    primaries = self getweaponslistprimaries();
    held = self getcurrentweapon();
    holding_primary = false;
    for (index = 0; index < primaries.size; index++)
    {
        if (primaries[index] == held)
            holding_primary = true;
    }
    if (!holding_primary && primaries.size >= self zm_utility::get_player_weapon_limit(self))
    {
        self iprintln("Hold the gun you want to replace");
        return;
    }

    if (!self can_afford(cost))
        return;

    self zm_weapons::weapon_give(weapon, false, false);
    self charge(cost, "Bought " + weapon_label(weapon.name));
}

// Only what the gun itself reports is offered.
function supported_attachments(weapon)
{
    if (!isdefined(weapon) || !is_gun(weapon) || !isdefined(weapon.supportedattachments))
        return array();

    found = array();
    for (index = 0; index < weapon.supportedattachments.size; index++)
    {
        name = weapon.supportedattachments[index];
        if (name != "" && name != "none" && attachment_known(name))
            found[found.size] = name;
    }
    return found;
}

// Only attachments with a known name and effect are offered. Odd ones some custom guns
// report (gmod6, gmod7) did nothing in testing, so they are hidden.
function attachment_known(name)
{
    known = array("reflex", "holo", "acog", "ir", "dualoptic", "fmj", "extclip", "fastreload",
        "quickdraw", "grip", "stalker", "suppressed", "extbarrel", "steadyaim", "rf", "damage", "dw");
    return has_name(known, name);
}

function has_name(list, name)
{
    for (index = 0; index < list.size; index++)
    {
        if (list[index] == name)
            return true;
    }
    return false;
}

function attachment_label(name)
{
    switch (name)
    {
        case "reflex": return "Reflex sight";
        case "holo": return "Holographic sight";
        case "acog": return "ACOG sight";
        case "ir": return "Thermal sight";
        case "dualoptic": return "Dual optic";
        case "fmj": return "FMJ";
        case "extclip": return "Extended mag";
        case "fastreload": return "Fast mags";
        case "quickdraw": return "Quickdraw";
        case "grip": return "Grip";
        case "stalker": return "Stock";
        case "suppressed": return "Suppressor";
        case "extbarrel": return "Long barrel";
        case "steadyaim": return "Laser sight";
        case "rf": return "Rapid fire";
        case "damage": return "High caliber";
        case "dw": return "Dual wield";
    }
    return name;
}

// A gun holds only one of each of these groups.
function attachment_group(name)
{
    switch (name)
    {
        case "reflex":
        case "holo":
        case "acog":
        case "ir":
        case "dualoptic": return "sight";
        case "suppressed":
        case "extbarrel": return "barrel";
    }
    return name;
}

// Placeholder prices. Removing an attachment is free.
function attachment_price(name)
{
    if (attachment_group(name) == "sight")
        return 500;
    return 750;
}

// What each attachment does: description, then the stat it moves. # starts a new line.
function attachment_info(name)
{
    switch (name)
    {
        case "reflex": return "Red dot sight#Clean sight picture, no zoom";
        case "holo": return "Holographic sight#Wide, clear sight picture";
        case "acog": return "Zoomed sight for long range#Zoom: up";
        case "ir": return "Thermal scope#Outlines targets in the dark";
        case "dualoptic": return "Two zoom levels in one sight#Zoom: switchable";
        case "fmj": return "Bullets punch through cover#Penetration: up";
        case "extclip": return "Bigger magazine, fewer reloads#Magazine size: up";
        case "fastreload": return "Faster reloads#Reload time: down";
        case "quickdraw": return "Faster aim down sights#Aim speed: up";
        case "grip": return "Steadier gun while firing#Recoil: down";
        case "stalker": return "Move faster while aiming#ADS movement: up";
        case "suppressed": return "Quieter shots#Damage range: down";
        case "extbarrel": return "Longer effective range#Damage range: up";
        case "steadyaim": return "Laser for firing from the hip#Hip spread: down";
        case "rf": return "Faster fire rate#Fire rate: up";
        case "damage": return "More damage per shot#Damage: up";
        case "dw": return "A second gun in the other hand#Fire rate and ammo use: up";
    }
    return "Weapon attachment";
}

// The gun's set of attachments after fitting or removing this one: the same rule as
// toggle_attachment (one attachment per group).
function attachment_set(weapon, name)
{
    removing = has_name(weapon.attachments, name);
    wanted = array();
    for (index = 0; index < weapon.attachments.size; index++)
    {
        other = weapon.attachments[index];
        if (other != "" && other != "none" && attachment_group(other) != attachment_group(name))
            wanted[wanted.size] = other;
    }
    if (!removing)
        wanted[wanted.size] = name;
    return wanted;
}

// Real numbers the game reports for the gun with and without the attachment.
function attachment_card(weapon, name)
{
    removing = has_name(weapon.attachments, name);
    desc = attachment_info(name);

    if (!removing)
    {
        for (index = 0; index < weapon.attachments.size; index++)
        {
            other = weapon.attachments[index];
            if (other != name && other != "" && other != "none" && attachment_group(other) == attachment_group(name))
                desc += "#Replaces " + attachment_label(other);
        }
    }

    wanted = attachment_set(weapon, name);
    if (wanted.size > 0)
        replacement = getweapon(weapon.rootweapon.name, wanted);
    else
        replacement = getweapon(weapon.rootweapon.name);

    available = isdefined(replacement) && replacement != level.weaponnone &&
        (removing || has_name(replacement.attachments, name));
    if (available)
    {
        if (replacement.clipsize != weapon.clipsize)
            desc += "#Magazine  " + weapon.clipsize + " > " + replacement.clipsize;
        if (replacement.maxammo != weapon.maxammo)
            desc += "#Reserve  " + weapon.maxammo + " > " + replacement.maxammo;
    }
    else
        desc += "#Not available on this gun";

    if (removing)
        card = hq_card(attachment_label(name), "Free", "Remove", desc);
    else
        card = hq_card(attachment_label(name), "" + attachment_price(name), "Fit", desc);
    if (!available)
        card.button = undefined;
    return card;
}

// One short line per attachment; the description and price are on the card.
function attachment_page(number)
{
    page = spawnstruct();
    page.rows = array();

    weapon = self attachment_target();
    list = supported_attachments(weapon);
    if (list.size == 0)
    {
        page.heading = "NO ATTACHMENTS FOR THIS WEAPON";
        return page;
    }

    per_page = 10;
    pages = int((list.size + per_page - 1) / per_page);
    if (number >= pages)
        number = pages - 1;

    page.heading = weapon_label(zm_weapons::get_base_weapon(weapon).name);
    if (pages > 1)
        page.heading += "  /  PAGE " + (number + 1) + " OF " + pages;

    for (index = number * per_page; index < list.size && index < (number + 1) * per_page; index++)
    {
        label = attachment_label(list[index]);
        if (has_name(weapon.attachments, list[index]))
            label += " [ON]";

        row = buy_row(label, &toggle_attachment);
        row.value = list[index];
        row.refresh = true;
        row.card = self attachment_card(weapon, list[index]);
        page.rows[page.rows.size] = row;
    }

    if (number > 0)
        page.rows[page.rows.size] = attachment_turn("Previous page", number - 1);
    if (number + 1 < pages)
        page.rows[page.rows.size] = attachment_turn("Next page", number + 1);
    return page;
}

function attachment_turn(label, number)
{
    row = page_row(label, "at_" + number);
    row.replace = true;
    return row;
}

// The gun the attachment page works on. Right after a swap getcurrentweapon can still
// report the gun that was just taken, which gave blank ammo and duplicate guns on the
// next purchase, so the gun we last fitted is trusted while the player still holds it.
function attachment_target()
{
    current = self getcurrentweapon();
    kept = self.hq_attached;
    if (isdefined(kept) && self hasweapon(kept))
    {
        if (current == kept || !is_gun(current) || base_name(current) == base_name(kept))
            return kept;
    }
    return current;
}

// Waits for the game to finish switching, then drops any other copy of the same gun.
function settle_attachment(replacement)
{
    for (tries = 0; tries < 20 && self getcurrentweapon() != replacement; tries++)
    {
        self switchtoweaponimmediate(replacement);
        wait(0.05);
    }

    root = base_name(replacement);
    upgraded = zm_weapons::is_weapon_upgraded(replacement);
    primaries = self getweaponslistprimaries();
    for (index = 0; index < primaries.size; index++)
    {
        other = primaries[index];
        if (other != replacement && is_gun(other) && base_name(other) == root &&
            zm_weapons::is_weapon_upgraded(other) == upgraded)
            self takeweapon(other);
    }
    self.hq_attached = replacement;
}

// Swaps the gun in hand for the same gun with the new set, keeping its ammo.
function toggle_attachment(name)
{
    weapon = self attachment_target();
    if (!has_name(supported_attachments(weapon), name))
    {
        self iprintln("This weapon cannot take that attachment");
        return;
    }

    removing = has_name(weapon.attachments, name);
    wanted = array();
    for (index = 0; index < weapon.attachments.size; index++)
    {
        other = weapon.attachments[index];
        if (other != "" && other != "none" && attachment_group(other) != attachment_group(name))
            wanted[wanted.size] = other;
    }
    if (!removing)
        wanted[wanted.size] = name;
    if (wanted.size > 6)
    {
        self iprintln("No room for more attachments");
        return;
    }

    if (wanted.size > 0)
        replacement = getweapon(weapon.rootweapon.name, wanted);
    else
        replacement = getweapon(weapon.rootweapon.name);

    if (!isdefined(replacement) || replacement == level.weaponnone ||
        (!removing && !has_name(replacement.attachments, name)))
    {
        self iprintln("That combination is not available");
        return;
    }

    cost = 0;
    if (!removing)
        cost = attachment_price(name);
    if (cost > 0 && !self can_afford(cost))
        return;

    clip = self getweaponammoclip(weapon);
    stock = self getweaponammostock(weapon);
    left = 0;
    if (isdefined(weapon.dualwieldweapon) && weapon.dualwieldweapon != level.weaponnone)
        left = self getweaponammoclip(weapon.dualwieldweapon);
    // Alternate ammo from Pack-a-Punch is stored against the exact weapon.
    effect = undefined;
    if (isdefined(self.aat) && isdefined(self.aat[weapon]))
        effect = self.aat[weapon];
    upgraded = zm_weapons::is_weapon_upgraded(weapon);

    self takeweapon(weapon);
    if (upgraded)
        self giveweapon(replacement, self zm_weapons::get_pack_a_punch_weapon_options(replacement));
    else
        self giveweapon(replacement);

    if (clip > replacement.clipsize)
        clip = replacement.clipsize;
    self setweaponammoclip(replacement, clip);
    self setweaponammostock(replacement, stock);
    if (isdefined(replacement.dualwieldweapon) && replacement.dualwieldweapon != level.weaponnone)
        self setweaponammoclip(replacement.dualwieldweapon, left);
    if (isdefined(effect))
        self.aat[replacement] = effect;
    self switchtoweaponimmediate(replacement);
    self settle_attachment(replacement);

    if (removing)
        self iprintln(attachment_label(name) + " removed");
    else
        self charge(cost, attachment_label(name) + " fitted");
    wait(0.25);
}

// Ordnance: a floating LMG that fires on its own until the round ends.
// 2000, and 5% more for each upgrade the buyer has, to the nearest 10.
function sentry_cost()
{
    cost = 2000.0;
    mark = self sentry_mark();
    for (index = 0; index < mark; index++)
        cost *= 1.05;
    return self class_price(cost);
}

function buy_sentry()
{
    if (self rogue_shop_locked())
        return;
    if (self live_sentries(false) >= self sentry_limit())
    {
        if (self sentry_limit() > 1)
            self iprintln("You already have " + self sentry_limit() + " sentry guns out");
        else
            self iprintln("You already have a sentry gun out");
        return;
    }
    if (isdefined(self.hq_placing) && self.hq_placing)
        return;

    weapons = map_weapons("lmg");
    if (weapons.size == 0)
    {
        self iprintln("This map has no LMG for a sentry gun");
        return;
    }
    if (!self can_afford(self sentry_cost()))
        return;

    self.hq_placing = true;
    self thread place_sentry(weapons[randomint(weapons.size)], false);
}

// The gun is carried in front of the player. Use places it, melee cancels.
// Points are only taken once it is placed.
function place_sentry(weapon, explosive)
{
    self endon("disconnect");
    level endon("end_game");

    while (isdefined(self.midnight_window_open))
        wait(0.05);

    // A free (roguelike) sentry cannot be cancelled, only placed.
    free = isdefined(self.hq_free_place) && self.hq_free_place;
    ghost = zm_utility::spawn_weapon_model(weapon, undefined, self.origin + (0, 0, 48), (0, self.angles[1], 0));
    ghost thread delete_on_leave(self);
    self disableweapons();
    name = "sentry gun";
    if (explosive)
        name = "explosive sentry";
    if (free)
        prompt = self menu_text("Press ^3[{+activate}]^7 to place your " + name, 90, 1.4);
    else
        prompt = self menu_text("Press ^3[{+activate}]^7 to place the " + name + "  -  melee to cancel", 90, 1.4);

    // The presses that were already down do not count.
    while (self usebuttonpressed() || self meleebuttonpressed())
        wait(0.05);

    spot = undefined;
    while (isalive(self) && !self laststand::player_is_in_laststand() && !(self meleebuttonpressed() && !free))
    {
        forward = anglestoforward((0, self.angles[1], 0));
        ahead = self.origin + (forward[0] * 56, forward[1] * 56, 0);
        trace = bullettrace(ahead + (0, 0, 60), ahead - (0, 0, 80), false, ghost);
        ground = trace["position"];
        valid = trace["fraction"] > 0 && trace["fraction"] < 1 &&
            bullettracepassed(self geteye(), ground + (0, 0, 48), false, ghost);

        if (valid)
        {
            ghost.origin = ground + (0, 0, 48);
            prompt.color = (1, 1, 1);
        }
        else
        {
            ghost.origin = ahead + (0, 0, 48);
            prompt.color = (1, 0.3, 0.3);
        }
        ghost.angles = (0, self.angles[1], 0);

        if (self usebuttonpressed())
        {
            if (valid)
            {
                spot = ghost.origin;
                break;
            }
            self iprintln("The " + name + " cannot go there");
            while (self usebuttonpressed())
                wait(0.05);
        }
        wait(0.05);
    }

    yaw = self.angles[1];
    prompt destroy();
    ghost notify("sentry_done");
    ghost delete();
    self enableweapons();

    if (explosive)
        cost = self esentry_cost();
    else
        cost = self sentry_cost();

    if (!isdefined(spot))
    {
        if (!free)
            self iprintln(name + " cancelled");
    }
    else if (free)
    {
        if (explosive)
            self deploy_esentry(weapon, spot, yaw);
        else
            self deploy_sentry(weapon, spot, yaw);
        self playlocalsound("zmb_cha_ching");
        self iprintln(weapon_label(weapon.name) + " " + name + " deployed");
    }
    else if (self can_afford(cost))
    {
        if (explosive)
        {
            self deploy_esentry(weapon, spot, yaw);
            self charge(cost, weapon_label(weapon.name) + " explosive sentry deployed for this round");
        }
        else
        {
            self deploy_sentry(weapon, spot, yaw);
            self charge(cost, weapon_label(weapon.name) + " sentry deployed for this round");
        }
    }

    // Keep the same press from opening the box.
    while (self usebuttonpressed())
        wait(0.05);
    self.hq_placing = false;
}

function delete_on_leave(owner)
{
    self endon("sentry_done");
    owner waittill("disconnect");
    self delete();
}

function deploy_sentry(weapon, origin, yaw)
{
    gun = zm_utility::spawn_weapon_model(weapon, undefined, origin, (0, yaw, 0));
    self.hq_sentry = gun;
    self add_live_sentry(gun, false);
    gun.hq_sentry_gun = true;
    gun.hq_owner = self;

    gun thread sentry_fire(weapon, yaw);
    gun thread end_sentry_on_round(false);
    gun thread end_sentry_on_leave(self);
}

// A sentry goes when the round ends. From Mk V (hq_sentry_long_mark, 4 = Mk V) it lasts
// hq_sentry_long_rounds (2) rounds instead. The owner's mark is read at each round end, so
// upgrading a sentry that is already out to Mk V also keeps it longer.
function end_sentry_on_round(explosive)
{
    self endon("sentry_done");
    ends = 0;
    for (;;)
    {
        level waittill("end_of_round");
        ends++;

        owner = self.hq_owner;
        rounds = 1;
        if (isdefined(owner))
        {
            if (explosive)
                mark = owner esentry_mark();
            else
                mark = owner sentry_mark();
            if (mark >= getdvarint("hq_sentry_long_mark", 4))
                rounds = getdvarint("hq_sentry_long_rounds", 2);
            rounds += int(class_num(owner, "sentry_rounds", 0));
        }

        if (ends >= rounds)
            break;

        if (isdefined(owner))
        {
            name = "Sentry gun";
            if (explosive)
                name = "Explosive sentry";
            owner iprintln("^5" + name + " ^7stays for " + (rounds - ends) + " more round(s)");
        }
    }
    self thread remove_sentry();
}

function end_sentry_on_leave(owner)
{
    self endon("sentry_done");
    owner waittill("disconnect");
    self thread remove_sentry();
}

function remove_sentry()
{
    self notify("sentry_done");
    self delete();
}

function sentry_fire(weapon, yaw)
{
    self endon("sentry_done");
    level endon("end_game");

    // Turn speed in degrees per second, applied every server frame.
    speed = getdvarint("hq_sentry_turn", 120);
    if (speed < 20)
        speed = 20;
    step = speed * 0.05;

    target = undefined;
    cooldown = 0;
    for (;;)
    {
        wait(0.05);
        if (cooldown > 0)
            cooldown--;

        // Stay on one zombie until it dies or cannot be seen.
        if (!(self sentry_can_hit(target)))
            target = self sentry_target();

        if (!isdefined(target))
        {
            self sentry_turn((0, yaw, 0), step);
            continue;
        }

        aim = target getcentroid();
        off = self sentry_turn(vectortoangles(aim - self.origin), step);

        // No shot until the gun has come round to it.
        if (off > 3 || cooldown > 0)
            continue;
        cooldown = 2;

        muzzle = self gettagorigin("tag_flash");
        if (!isdefined(muzzle))
            muzzle = self.origin;

        self sentry_shot(weapon, muzzle, aim);

        if (isdefined(target) && isalive(target) && sentry_ordinary(target))
        {
            // Insta kill (the power-up, or the owner's own) drops ordinary zombies in one shot.
            if (sentry_insta_kill(self.hq_owner))
                dealt = target.health + 1;
            else
                dealt = int(target.maxhealth / owner_hits(self.hq_owner) * class_num(self.hq_owner, "sentry_damage", 1)) + 1;
            target dodamage(dealt, aim, self);
            if (isdefined(self.hq_owner))
                self.hq_owner queue_damage_number(dealt, false);
        }

        if (isdefined(self.hq_owner))
        {
            // Exact points per shot (the stock add_to_player_score rounds up to tens).
            points = shot_points(self.hq_owner sentry_mark());
            if (points > 0)
            {
                self.hq_owner exact_points(points);
            }
        }

        // The kill still counts for the owner.
        if (!isdefined(target) || !isalive(target))
        {
            if (isdefined(self.hq_owner) && isdefined(self.hq_owner.kills))
                self.hq_owner.kills++;
            target = undefined;
        }
    }
}

// True while the owner's team has Insta Kill running.
function sentry_insta_kill(owner)
{
    if (!isdefined(owner))
        return false;
    if (isdefined(owner.personal_instakill) && owner.personal_instakill)
        return true;
    if (isdefined(owner.team) && isdefined(level.zombie_vars) && isdefined(level.zombie_vars[owner.team]) &&
        isdefined(level.zombie_vars[owner.team]["zombie_insta_kill"]) && level.zombie_vars[owner.team]["zombie_insta_kill"])
        return true;
    return false;
}

// Bosses and special enemies are left to the bullet itself.
function sentry_ordinary(zombie)
{
    return isdefined(zombie.maxhealth) && isdefined(zombie.archetype) &&
        (zombie.archetype == "zombie" || zombie.archetype == "zombie_dog" || zombie.archetype == "zombie_quad");
}

// The bullet's full damage lands at once and skips damage rules, so ordinary
// zombies get a buffer for the shot and their health back straight after. This
// also covers any the bullet passes through.
function sentry_shot(weapon, muzzle, aim)
{
    zombies = getaiteamarray(level.zombie_team);
    held = array();
    saved = array();
    for (index = 0; index < zombies.size; index++)
    {
        zombie = zombies[index];
        if (!isalive(zombie) || !sentry_ordinary(zombie))
            continue;

        saved[held.size] = zombie.health;
        held[held.size] = zombie;
        zombie.health += 1000000;
    }

    // The gun is the attacker, not the owner, so the game pays no points of its own.
    magicbullet(weapon, muzzle, aim, self);

    for (index = 0; index < held.size; index++)
    {
        if (isdefined(held[index]) && isalive(held[index]))
            held[index].health = saved[index];
    }
}

// Moves one step toward the wanted angles. Returns the degrees still to go.
function sentry_turn(wanted, step)
{
    pitch = angleclamp180(wanted[0] - self.angles[0]);
    turn = angleclamp180(wanted[1] - self.angles[1]);
    pitch_step = limit_step(pitch, step);
    turn_step = limit_step(turn, step);
    self.angles = (self.angles[0] + pitch_step, self.angles[1] + turn_step, 0);

    pitch_left = abs(pitch - pitch_step);
    turn_left = abs(turn - turn_step);
    if (pitch_left > turn_left)
        return pitch_left;
    return turn_left;
}

function limit_step(amount, step)
{
    if (amount > step)
        return step;
    if (amount < 0 - step)
        return 0 - step;
    return amount;
}

// In range, alive, inside the map and in plain sight.
function sentry_can_hit(zombie)
{
    if (!isdefined(zombie) || !isalive(zombie))
        return false;

    // Zombies waiting or tearing boards at a window are fair targets: the bullet check below
    // still keeps the gun from shooting through walls.
    return distancesquared(self.origin, zombie.origin) < 640000 &&
        bullettracepassed(self.origin, zombie getcentroid(), false, self);
}

// Nearest zombie the gun can hit.
function sentry_target()
{
    zombies = getaiteamarray(level.zombie_team);
    best = undefined;
    best_gap = 640000;
    for (index = 0; index < zombies.size; index++)
    {
        gap = distancesquared(self.origin, zombies[index].origin);
        if (gap < best_gap && self sentry_can_hit(zombies[index]))
        {
            best = zombies[index];
            best_gap = gap;
        }
    }
    return best;
}

// The ordnance list: the sentry gun and the explosive sentry, each with its own upgrades.
function ordnance_page()
{
    page = spawnstruct();
    page.heading = "ORDNANCE";

    mark = self sentry_mark();
    sentry = buy_row("Sentry Gun", &buy_sentry);
    sentry.close = true;

    card = spawnstruct();
    card.title = "Sentry Gun " + mark_name(mark);
    card.current = mark_name(mark);
    card.cost = "" + self sentry_cost();
    card.button = "Purchase";
    if (can_upgrade(mark))
    {
        card.next = mark_name(mark + 1);
        card.stats = "Shots to kill  " + hits_for_mark(mark) + "  >  " + hits_for_mark(mark + 1) +
            "#Points per shot  " + shot_points(mark) + "  >  " + shot_points(mark + 1);
        card.upgrade = "Upgrade to " + mark_name(mark + 1) + " - " + (self class_price(upgrade_cost(mark + 1)));
        upgrade = buy_row("Upgrade", &upgrade_sentry);
        sentry.options = array(upgrade);
    }
    else
    {
        card.next = "Max level";
        card.stats = "Shots to kill  " + hits_for_mark(mark) + "#Points per shot  " + shot_points(mark);
    }
    sentry.card = card;

    emark = self esentry_mark();
    blast = buy_row("Explosive Sentry", &buy_esentry);
    blast.close = true;

    ecard = spawnstruct();
    ecard.title = "Explosive Sentry " + mark_name(emark);
    ecard.current = mark_name(emark);
    ecard.cost = "" + self esentry_cost();
    ecard.button = "Purchase";
    ecard.desc = "Fires rockets that blast every zombie near the target#Out for this round, like the sentry gun#One of each can be out at once";
    if (can_upgrade(emark))
    {
        ecard.next = mark_name(emark + 1);
        ecard.stats = "Rockets to kill  " + (self esentry_hits_for(emark)) + "  >  " + (self esentry_hits_for(emark + 1)) +
            "#Points per zombie hit  " + esentry_points(emark) + "  >  " + esentry_points(emark + 1);
        ecard.upgrade = "Upgrade to " + mark_name(emark + 1) + " - " + (self class_price(esentry_upgrade_cost(emark + 1)));
        eupgrade = buy_row("Upgrade", &upgrade_esentry);
        blast.options = array(eupgrade);
    }
    else
    {
        ecard.next = "Max level";
        ecard.stats = "Rockets to kill  " + (self esentry_hits_for(emark)) + "#Points per zombie hit  " + esentry_points(emark);
    }
    blast.card = ecard;

    page.rows = array(sentry, blast);
    return page;
}

// Explosive sentry: the same idea as the sentry gun, but it fires an RPG. Each rocket blasts every
// ordinary zombie near its target. It is slower, so the rocket does more: ordinary zombies
// take a share of their health from the blast (3 rockets at first, 1 more every 3 rounds), on
// top of whatever the rocket does itself. Players take nothing from it.
function esentry_mark()
{
    if (isdefined(self.hq_esentry_mk))
        return self.hq_esentry_mk;
    return 0;
}

// 4000, and 5% more for each upgrade the buyer has, to the nearest 10.
function esentry_cost()
{
    cost = float(getdvarint("hq_esentry_cost", 4000));
    mark = self esentry_mark();
    for (index = 0; index < mark; index++)
        cost *= 1.05;
    return self class_price(cost);
}

// Mk II costs 3750 and each level after it 750 more.
function esentry_upgrade_cost(mark)
{
    return 3000 + mark * 750;
}

function esentry_points(mark)
{
    return shot_points(mark) * 3;
}

// Rockets to kill an ordinary zombie at a given upgrade level: each upgrade takes 1 off, never
// below the least (3).
function esentry_hits_for(mark)
{
    hits = getdvarint("hq_esentry_hits", 3);
    step = getdvarint("hq_esentry_round_step", 3);
    if (step < 1)
        step = 1;
    if (isdefined(level.round_number) && level.round_number > 1)
        hits += int((level.round_number - 1) / step);
    hits -= mark;
    least = getdvarint("hq_esentry_min_hits", 3);
    if (least < 1)
        least = 1;
    if (hits < least)
        hits = least;
    return hits;
}

function upgrade_esentry()
{
    if (self rogue_shop_locked())
        return;
    mark = self esentry_mark() + 1;
    cost = self class_price(esentry_upgrade_cost(mark));
    if (!can_upgrade(mark - 1) || !self can_afford(cost))
        return;

    self.hq_esentry_mk = mark;
    self charge(cost, "Explosive sentry upgraded to " + mark_name(mark));
}

// The RPG-7 where the map has it, then the XM-53, then any rocket launcher the map sells.
function esentry_weapon()
{
    launchers = map_weapons("launcher");
    wanted = array("iw8_rpg7", "launcher_standard");
    for (pick = 0; pick < wanted.size; pick++)
    {
        for (index = 0; index < launchers.size; index++)
        {
            if (launchers[index].name == wanted[pick])
                return launchers[index];
        }
    }
    for (index = 0; index < launchers.size; index++)
    {
        if (launchers[index].weapclass == "rocketlauncher")
            return launchers[index];
    }
    return undefined;
}

function buy_esentry()
{
    if (self rogue_shop_locked())
        return;
    if (self live_sentries(true) >= self sentry_limit())
    {
        if (self sentry_limit() > 1)
            self iprintln("You already have " + self sentry_limit() + " explosive sentries out");
        else
            self iprintln("You already have an explosive sentry out");
        return;
    }
    if (isdefined(self.hq_placing) && self.hq_placing)
        return;

    weapon = esentry_weapon();
    if (!isdefined(weapon))
    {
        self iprintln("This map has no rocket launcher for an explosive sentry");
        return;
    }
    if (!self can_afford(self esentry_cost()))
        return;

    self.hq_placing = true;
    self thread place_sentry(weapon, true);
}

function deploy_esentry(weapon, origin, yaw)
{
    gun = zm_utility::spawn_weapon_model(weapon, undefined, origin, (0, yaw, 0));
    self.hq_esentry = gun;
    self add_live_sentry(gun, true);
    // Same flag as the sentry gun: players take nothing from its rockets.
    gun.hq_sentry_gun = true;
    gun.hq_owner = self;

    gun thread esentry_fire(weapon, yaw);
    gun thread end_sentry_on_round(true);
    gun thread end_sentry_on_leave(self);
}

function esentry_fire(weapon, yaw)
{
    self endon("sentry_done");
    level endon("end_game");

    speed = getdvarint("hq_sentry_turn", 120);
    if (speed < 20)
        speed = 20;
    step = speed * 0.05;

    // Seconds between rockets (hq_esentry_delay, default 3).
    wait_frames = int(getdvarfloat("hq_esentry_delay", 3) / 0.05);
    if (wait_frames < 10)
        wait_frames = 10;

    target = undefined;
    cooldown = 0;
    for (;;)
    {
        wait(0.05);
        if (cooldown > 0)
            cooldown--;

        if (!(self sentry_can_hit(target)))
            target = self sentry_target();

        if (!isdefined(target))
        {
            self sentry_turn((0, yaw, 0), step);
            continue;
        }

        aim = target getcentroid();
        off = self sentry_turn(vectortoangles(aim - self.origin), step);

        // No rocket until the launcher has come round to it.
        if (off > 3 || cooldown > 0)
            continue;
        cooldown = wait_frames;

        muzzle = self gettagorigin("tag_flash");
        if (!isdefined(muzzle))
            muzzle = self.origin;

        // The launcher is the attacker, not the owner, so the game pays no points of its own.
        magicbullet(weapon, muzzle, aim, self);
        level thread esentry_blast(self, self.hq_owner, aim, distance(muzzle, aim));
    }
}

// The rocket needs a moment to arrive; the blast lands about when it does.
function esentry_blast(gun, owner, aim, travel)
{
    level endon("end_game");

    wait(travel / getdvarint("hq_esentry_speed", 1500));
    if (!isdefined(gun) || !isdefined(owner))
        return;

    radius = getdvarint("hq_esentry_radius", 200);
    insta = sentry_insta_kill(owner);
    hits = owner esentry_hits_for(owner esentry_mark());
    points = esentry_points(owner esentry_mark());

    zombies = getaiteamarray(level.zombie_team);
    for (index = 0; index < zombies.size; index++)
    {
        zombie = zombies[index];
        if (!isdefined(zombie) || !isalive(zombie) || !sentry_ordinary(zombie))
            continue;
        if (distance(zombie getcentroid(), aim) > radius)
            continue;

        if (insta)
            dealt = zombie.health + 1;
        else
            dealt = int(zombie.maxhealth / hits * class_num(owner, "sentry_damage", 1)) + 1;
        zombie dodamage(dealt, aim, gun);
        owner queue_damage_number(dealt, false);
        owner exact_points(points);

        // The kill still counts for the owner.
        if (!isalive(zombie) && isdefined(owner.kills))
            owner.kills++;
    }
}

// The Enhancements tab only holds submenus: Upgrades (the stat upgrades) and Custom Perks.
function enhancement_menu_page()
{
    page = spawnstruct();
    page.heading = "ENHANCEMENTS";
    page.rows = array(page_row("Upgrades", "upgrades"), page_row("Custom Perks", "perks"));
    return page;
}

// Custom perks: bought per player and kept for the match, like the upgrades.
function custom_perks_page()
{
    page = spawnstruct();
    page.heading = "CUSTOM PERKS";

    share = self enh_rank("pointshare");
    title = "Point Share";
    if (share > 0)
        title = "Point Share (Upgraded)";
    share_row = self enh_row("Point Share", "pointshare", title, share, "pointshare", "", share * 10, (share + 1) * 10, "[PCT]");

    revive = self enh_rank("runrevive");
    revive_row = self enh_row("Run-n-Revive", "runrevive", "Run-n-Revive", revive, "runrevive", "", 0, 0, "");
    if (revive > 0)
        revive_row.card.current = "Owned";
    else
    {
        revive_row.card.current = "Not owned";
        revive_row.card.next = "Owned";
    }

    bandit = self enh_rank("bandoleer");
    bandit_row = self enh_row("Bandoleer Bandit", "bandoleer", "Bandoleer Bandit", bandit, "bandoleer", "", 0, 0, "");
    if (bandit > 0)
        bandit_row.card.current = "Owned";
    else
    {
        bandit_row.card.current = "Not owned";
        bandit_row.card.next = "Owned";
    }

    double = self enh_rank("doubleshot");
    double_title = "Double Shot";
    if (double > 1)
        double_title = "Double Shot (Upgraded)";
    double_row = self enh_row("Double Shot", "doubleshot", double_title, double, "doubleshot", "+", double * 50, (double + 1) * 50, "[PCT] bullet damage");

    popper = self enh_rank("popper");
    popper_title = "Pack a Popper";
    if (popper > 1)
        popper_title = "Pack a Popper (Upgraded)";
    popper_row = self enh_row("Pack a Popper", "popper", popper_title, popper, "popper", "+", popper_bonus(popper), popper_bonus(popper + 1), "[PCT] of proc chance");

    page.rows = array(share_row, revive_row, bandit_row, double_row, popper_row);
    return page;
}

// Enhancements: bought per player and kept for the match.
function enhancement_page()
{
    page = spawnstruct();
    page.heading = "UPGRADES";

    health = self enh_rank("health");
    step = self health_step();
    health_row = self enh_row("Upgrade Max Health", "health", "Max Health", health, "health", "+", health * step, (health + 1) * step, "[PCT] Health");

    ammo = self enh_rank("ammo");
    ammo_row = self enh_row("Upgrade Max Ammo", "ammo", "Max Ammo", ammo, "ammo", "+", ammo * ammo_percent(), (ammo + 1) * ammo_percent(), "[PCT]");

    nades = self enh_rank("grenades");
    nade_row = self enh_row("Upgrade Grenade Reserve", "grenades", "Max Grenades", nades, "grenades", "", nade_base() + nades * nade_step(), nade_base() + (nades + 1) * nade_step(), " grenades");

    weapon = self getcurrentweapon();
    if (isdefined(weapon) && is_gun(weapon))
    {
        name = base_name(weapon);
        rank = self enh_rank("gun_" + name);
        weapon_row = self enh_row("Upgrade Weapon Damage", "weapon", weapon_label(name) + " Damage", rank, "weapon", "+", rank * 5, (rank + 1) * 5, "[PCT]");
    }
    else
    {
        weapon_row = self enh_row("Upgrade Weapon Damage", "weapon", "Weapon Damage", 0, "weapon", "+", 0, 0, " DMG");
        weapon_row.card.current = "No gun in hand";
        weapon_row.card.next = "Hold the gun you want to upgrade";
        weapon_row.card.button = undefined;
        weapon_row.card.cost = undefined;
    }

    blast = self enh_rank("explosive");
    blast_row = self enh_row("Upgrade Explosive Damage", "explosive", "Explosive Damage", blast, "explosive", "+", blast * 25, (blast + 1) * 25, "[PCT]");

    melee = self enh_rank("melee");
    melee_row = self enh_row("Upgrade Melee Damage", "melee", "Melee Damage", melee, "melee", "+", melee * 25, (melee + 1) * 25, "[PCT]");

    speed = self enh_rank("speed");
    speed_row = self enh_row("Upgrade Movement Speed", "speed", "Movement Speed", speed, "speed", "+", speed * 5, (speed + 1) * 5, "[PCT]");

    repair = self enh_rank("repair");
    repair_row = self enh_row("Upgrade Repair Speed", "repair", "Repair Speed", repair, "repair", "+", repair * 25, (repair + 1) * 25, "[PCT]");

    bonus = self enh_rank("points");
    bonus_row = self enh_row("Upgrade Point Multiplier", "points", "Point Multiplier", bonus, "points", "+", bonus * 10, (bonus + 1) * 10, "[PCT]");

    gum = self enh_rank("gumtime");
    gum_row = self enh_row("Upgrade GobbleGum Duration", "gumtime", "GobbleGum Duration", gum, "gumtime", "+", gum * gum_percent(), (gum + 1) * gum_percent(), "[PCT]");

    page.rows = array(health_row, ammo_row, nade_row, weapon_row, blast_row, melee_row, speed_row, repair_row, bonus_row, gum_row);
    return page;
}

// The row is the button on the left; its card is what the right side shows
// when the row is selected. rank is the level now; the limit comes from kind.
function enh_row(label, kind, title, rank, cost_kind, sign, now_value, next_value, unit)
{
    row = buy_row(label, &buy_enhancement);
    row.value = kind;
    row.refresh = true;

    card = spawnstruct();
    card.title = title;
    card.current = sign + now_value + unit;
    if (enh_limit(kind) > 0 && rank >= enh_limit(kind))
    {
        card.next = "Max level";
        card.cost = undefined;
        card.button = undefined;
    }
    else
    {
        card.next = sign + next_value + unit;
        card.cost = "" + enh_cost(cost_kind, rank + 1);
        card.button = "Purchase";
    }
    card.desc = enh_desc(kind);
    row.card = card;
    return row;
}

// Three short lines under the card title. # starts a new line; [PCT] is a percent sign.
function enh_desc(kind)
{
    switch (kind)
    {
        case "health":
            return "Upgrades the player's maximum health by " + (self health_step()) + "[PCT] a level#Maximum upgraded health +" + (enh_limit("health") * (self health_step())) + "[PCT]#Stacks with Juggernog";
        case "ammo":
            return "Upgrades the player's reserve ammo by " + ammo_percent() + "[PCT] a level#Maximum upgraded ammo +" + (enh_limit("ammo") * ammo_percent()) + "[PCT]#Of each gun's own reserve, works with all weapons";
        case "weapon":
            return "Upgrades damage of the gun in hand#Each level adds +5[PCT] (no cap)#Each gun is upgraded separately";
        case "gumtime":
            return "Timed and round-based GobbleGums last longer#Each level adds +" + gum_percent() + "[PCT] (maximum +" + (enh_limit("gumtime") * gum_percent()) + "[PCT])#Activated gums keep their number of uses";
        case "grenades":
            return "Carry extra lethal grenades#+" + nade_step() + " grenades a level, up to " + (nade_base() + enh_limit("grenades") * nade_step()) + " in total#Extras refill from Max Ammo and the HQ grenade refill";
        case "explosive":
            return "Upgrades the player's explosive damage#Each level adds +25[PCT]#Grenades, RPG's, Any explosive Damage";
        case "melee":
            return "Upgrades the player's melee damage#Each level adds +25[PCT] melee damage#Scales Bowie Knife and every other melee weapon";
        case "points":
            return "Upgrades the points the player earns#Each level adds +10[PCT] of every award (maximum +" + (enh_limit("points") * 10) + "[PCT])#Includes double points and headshot bonuses";
        case "repair":
            return "Upgrades the player's window repair speed#Maximum upgraded repair speed +" + (enh_limit("repair") * 25) + "[PCT]#Additive to Speed Cola";
        case "pointshare":
            return "Teammates get 10[PCT] of all points you earn#Upgrade to give them 20[PCT] (10000)#Not subtractive: your own points stay the same";
        case "popper":
            return "Pack-a-Punch effects trigger more often#Level 1: chance x" + (1 + popper_bonus(1) / 100.0) + ", level 2: x" + (1 + popper_bonus(2) / 100.0) + "#e.g. 15[PCT] becomes " + (15 + 15 * popper_bonus(1) / 100.0) + "[PCT] or " + (15 + 15 * popper_bonus(2) / 100.0) + "[PCT]; cooldowns still apply";
        case "doubleshot":
            return "Every bullet hits a second time#Level 1 (10000): the second hit does half damage#Level 2 (20000): the second hit does full damage";
        case "bandoleer":
            return "Zombies you kill have a " + bandoleer_chance() + "[PCT] chance to drop an ammo box#Each box refills every gun's reserve by " + bandoleer_percent() + "[PCT]#Walk over it to pick it up (lasts " + getdvarint("hq_bandoleer_life", 30) + " seconds)";
        case "runrevive":
            return "Stand within " + runrevive_meters() + "m of a downed teammate to revive them#Takes twice as long as a normal revive#Normal revive speed with Quick Revive";
        case "speed":
            return "Upgrades the player's movement speed#Maximum upgraded speed +" + (enh_limit("speed") * 5) + "[PCT]#Additive to Stamin-up";
    }
    return "";
}

function enh_rank(key)
{
    if (isdefined(self.hq_enh) && isdefined(self.hq_enh[key]))
        return self.hq_enh[key];
    return 0;
}

// 0 means no limit.
function enh_limit(kind)
{
    if (kind == "health")
        return 5;
    // GobbleGum duration: +20% a level, +100% at level 5
    if (kind == "gumtime")
        return getdvarint("hq_gum_max_level", 5);
    // +2 lethal grenades a level, 12 in total at level 4
    if (kind == "grenades")
        return getdvarint("hq_grenade_max_level", 4);
    // +20% of each gun's reserve a level, 100% at level 5
    if (kind == "ammo")
        return 5;
    // +5% a level. Change the cap with: set hq_speed_max_level 10
    if (kind == "speed")
        return getdvarint("hq_speed_max_level", 10);
    if (kind == "repair")
        return 8;
    if (kind == "points")
        return 10;
    if (kind == "pointshare")
        return 2;
    if (kind == "runrevive")
        return 1;
    if (kind == "bandoleer")
        return 1;
    if (kind == "doubleshot")
        return 2;
    if (kind == "popper")
        return 2;
    return 0;
}

// Placeholder prices: each level costs one step more than the last.
function enh_cost(kind, rank)
{
    switch (kind)
    {
        case "health": return 2500 * rank;
        case "ammo": return 3000 * rank;
        case "melee": return 1500 * rank;
        case "pointshare": return 5000 * rank;
        case "runrevive": return getdvarint("hq_runrevive_cost", 3500);
        case "bandoleer": return getdvarint("hq_bandoleer_cost", 3000);
        case "doubleshot": return 10000 * rank;
        case "popper": return getdvarint("hq_popper_cost", 10000) * rank;
        // a quarter off the usual 2000 a level
        case "weapon": return 1500 * rank;
    }
    return 2000 * rank;
}

// The same gun before and after Pack-a-Punch, with or without attachments.
function base_name(weapon)
{
    return zm_weapons::get_base_weapon(weapon).rootweapon.name;
}

function buy_enhancement(kind)
{
    if (self rogue_shop_locked())
        return;
    key = kind;
    what = "Upgraded";
    if (kind == "weapon")
    {
        weapon = self getcurrentweapon();
        if (!isdefined(weapon) || !is_gun(weapon))
        {
            self iprintln("Hold the gun you want to upgrade");
            return;
        }
        key = "gun_" + base_name(weapon);
        what = weapon_label(base_name(weapon)) + " damage upgraded";
    }
    else if (kind == "health")
        what = "Max health upgraded";
    else if (kind == "ammo")
        what = "Max ammo upgraded";
    else if (kind == "grenades")
        what = "Grenade reserve upgraded";
    else if (kind == "gumtime")
        what = "GobbleGum duration upgraded";
    else if (kind == "explosive")
        what = "Explosive damage upgraded";
    else if (kind == "melee")
        what = "Melee damage upgraded";
    else if (kind == "speed")
        what = "Move speed upgraded";
    else if (kind == "repair")
        what = "Repair speed upgraded";
    else if (kind == "points")
        what = "Point multiplier upgraded";
    else if (kind == "pointshare")
        what = "Point Share upgraded";
    else if (kind == "runrevive")
        what = "Run-n-Revive bought";
    else if (kind == "bandoleer")
        what = "Bandoleer Bandit bought";
    else if (kind == "doubleshot")
        what = "Double Shot upgraded";
    else if (kind == "popper")
        what = "Pack a Popper upgraded";

    rank = (self enh_rank(key)) + 1;
    if (enh_limit(kind) > 0 && rank > enh_limit(kind))
    {
        self iprintln("Already at the maximum");
        return;
    }
    cost = enh_cost(kind, rank);
    if (!self can_afford(cost))
        return;

    if (!isdefined(self.hq_enh))
        self.hq_enh = array();
    self.hq_enh[key] = rank;

    if (kind == "health")
        self start_health();
    else if (kind == "ammo")
        self start_reserves();
    else if (kind == "grenades")
        self start_grenades();
    else if (kind == "gumtime")
        self start_gumtime();
    else if (kind == "speed")
        self start_speed();
    else if (kind == "repair")
        self start_repair();
    else if (kind == "points")
        self start_points();
    else if (kind == "pointshare")
        self start_pointshare();
    else if (kind == "runrevive")
        start_runrevive();
    else if (kind == "popper")
        start_popper();
    else if (kind == "bandoleer")
        start_bandoleer();

    self charge(cost, what);
}

// Point multiplier: +10% a level of every award (100% at level 10), so kills, hits and bonuses all
// pay more. The watched change is what the game actually paid, so double points is already in
// it and counts too. The game has no per-player hook for this, so the score is watched and the
// bonus added when an ordinary award (up to 1000) lands; points given by a teammate or an
// admin are not boosted. Fractions are carried over so small awards still add up.
function start_points()
{
    if (isdefined(self.hq_points_watch))
        return;
    self.hq_points_watch = true;
    self thread watch_points();
}

function watch_points()
{
    self endon("disconnect");

    last = self.score;
    for (;;)
    {
        wait(0.05);
        now = self.score;
        delta = now - last;
        last = now;

        rank = self enh_rank("points");
        if (delta <= 0 || delta > 1000 || rank <= 0)
            continue;
        if (isdefined(self.hq_bonus_skip) && gettime() < self.hq_bonus_skip)
            continue;

        if (!isdefined(self.hq_points_frac))
            self.hq_points_frac = 0;
        owed = delta * rank / 10.0 + self.hq_points_frac;
        whole = int(owed);
        self.hq_points_frac = owed - whole;
        if (whole > 0)
            self exact_points(whole);
        last = self.score;
    }
}

// Point Share: every award this player earns also pays each living teammate 10% a level
// (20% at level 2). The player keeps the full award. It watches the score like the point
// multiplier does, so the bonus paid by the multiplier is shared too. Points handed over by
// a teammate or an admin, or paid by someone else's share, are skipped (hq_bonus_skip), so
// two sharers never feed each other. Fractions are carried over.
// The game's score display animates every change, and paying on every hit flooded teammates
// with "+points" pop-ups, so shares are saved up and paid in one lump every 5 seconds
// (hq_share_interval) and at the end of each round.
function start_pointshare()
{
    if (!isdefined(level.hq_share_flusher))
    {
        level.hq_share_flusher = true;
        level thread flush_point_shares();
    }
    if (isdefined(self.hq_share_watch))
        return;
    self.hq_share_watch = true;
    self thread watch_pointshare();
}

function flush_point_shares()
{
    level endon("end_game");
    for (;;)
    {
        interval = getdvarfloat("hq_share_interval", 5);
        if (interval < 0.5)
            interval = 0.5;
        level util::waittill_any_timeout(interval, "end_of_round");

        for (index = 0; index < level.players.size; index++)
        {
            mate = level.players[index];
            if (!isdefined(mate) || !isdefined(mate.hq_share_pending) || mate.hq_share_pending <= 0)
                continue;
            if (!isalive(mate))
                continue;
            amount = mate.hq_share_pending;
            mate.hq_share_pending = 0;
            mate.hq_bonus_skip = gettime() + 300;
            mate exact_points(amount);
        }
    }
}

function watch_pointshare()
{
    self endon("disconnect");

    last = self.score;
    for (;;)
    {
        wait(0.05);
        now = self.score;
        delta = now - last;
        last = now;

        rank = self enh_rank("pointshare");
        if (delta <= 0 || delta > 1000 || rank <= 0)
            continue;
        if (isdefined(self.hq_bonus_skip) && gettime() < self.hq_bonus_skip)
            continue;

        if (!isdefined(self.hq_share_frac))
            self.hq_share_frac = 0;
        owed = delta * rank / 10.0 + self.hq_share_frac;
        whole = int(owed);
        self.hq_share_frac = owed - whole;
        if (whole <= 0)
            continue;

        for (index = 0; index < level.players.size; index++)
        {
            mate = level.players[index];
            if (!isdefined(mate) || mate == self || !isalive(mate))
                continue;
            if (!isdefined(mate.hq_share_pending))
                mate.hq_share_pending = 0;
            mate.hq_share_pending += whole;
        }
    }
}

// Pack a Popper: raises the chance of the Pack-a-Punch effect (Blast Furnace, Dead Wire,
// Fireworks, Thunder Wall, Turned) by 10% of itself at level 1 and 25% at level 2
// (hq_popper_bonus1 / hq_popper_bonus2): Blast Furnace's 15% becomes 16.5% or 18.75%. The stock effect script rolls once and, on a miss, gives any
// registered "reroll" more tries at the same chance. This adds a reroll whose tries are
// switched on with just the right probability, so the overall chance comes out at the
// effect's own chance plus the bonus. The effect cooldowns are unchanged.
function popper_bonus(rank)
{
    if (rank <= 0)
        return 0;
    if (rank == 1)
        return getdvarint("hq_popper_bonus1", 10);
    return getdvarint("hq_popper_bonus2", 25);
}

function start_popper()
{
    if (!isdefined(level.aat_reroll) || isdefined(level.aat_reroll["hq_popper"]))
        return;
    entry = spawnstruct();
    entry.name = "hq_popper";
    entry.count = 10;
    entry.active_func = &popper_active;
    level.aat_reroll["hq_popper"] = entry;
}

// self is the attacker. Called only after the effect's own roll missed.
function popper_active()
{
    rank = self enh_rank("popper");
    if (rank <= 0 || !isdefined(self.aat) || !isdefined(level.aat))
        return false;

    weapon = aat::get_nonalternate_weapon(self getcurrentweapon());
    name = self.aat[weapon];
    if (!isdefined(name) || !isdefined(level.aat[name]))
        return false;

    p = level.aat[name].percentage;
    if (p <= 0 || p >= 1)
        return false;

    // a share of the effect's own chance
    bonus = p * popper_bonus(rank) / 100.0;
    // chance that 10 tries at p land at least one hit
    miss = 1.0;
    for (index = 0; index < 10; index++)
        miss = miss * (1 - p);
    hit = 1 - miss;

    // overall = p + (1 - p) * on * hit, so this "on" gives p + bonus
    on = bonus / ((1 - p) * hit);
    if (on >= 1)
        return true;
    return randomfloat(1) < on;
}

// Bandoleer Bandit: each zombie its owner kills has a 5% chance (hq_bandoleer_chance) to drop
// an ammo box where it died. Walking over it (hq_bandoleer_radius, 64 units) refills every
// gun the player carries by 15% of that gun's full reserve (hq_bandoleer_percent), never past
// the limit, Max Ammo upgrade included. Boxes are for the owner only (set
// hq_bandoleer_shared 1 to let anyone take them) and vanish after 30 seconds
// (hq_bandoleer_life), blinking for the last 5. The model is hq_bandoleer_model.
function start_bandoleer()
{
    if (isdefined(level.hq_bandoleer_hooked))
        return;
    level.hq_bandoleer_hooked = true;
    zm_spawner::register_zombie_death_event_callback(&bandoleer_kill);
}

function bandoleer_chance()
{
    return getdvarint("hq_bandoleer_chance", 5);
}

function bandoleer_percent()
{
    return getdvarint("hq_bandoleer_percent", 15);
}

function bandoleer_kill(attacker)
{
    if (!isdefined(attacker) && isdefined(self.attacker))
        attacker = self.attacker;
    if (!isdefined(attacker) || !isplayer(attacker) || (attacker enh_rank("bandoleer")) <= 0)
        return;
    if (randomint(100) >= bandoleer_chance())
        return;

    origin = self.origin;
    level thread bandoleer_box(attacker, origin);
}

function bandoleer_box(owner, origin)
{
    level endon("end_game");

    // drop onto the floor under where the zombie died
    trace = bullettrace(origin + (0, 0, 40), origin - (0, 0, 200), false, undefined);
    spot = origin;
    if (isdefined(trace["position"]))
        spot = trace["position"];

    model = getdvarstring("hq_bandoleer_model");
    if (model == "")
        model = "p7_zm_power_up_max_ammo";

    // The Max Ammo model is big, so it is shrunk (hq_bandoleer_scale, 0.5 = half size).
    scale = getdvarfloat("hq_bandoleer_scale", 0.5);
    if (scale <= 0)
        scale = 0.5;
    box = spawn("script_model", spot + (0, 0, 20 * scale));
    box setmodel(model);
    if (scale != 1)
        box setscale(scale);
    box.angles = (0, randomint(360), 0);
    box thread bandoleer_spin();

    shared = getdvarint("hq_bandoleer_shared", 0) == 1;
    radius = getdvarint("hq_bandoleer_radius", 64);
    life = getdvarint("hq_bandoleer_life", 30) * 10;

    for (tick = 0; tick < life; tick++)
    {
        wait(0.1);

        // blink for the last 5 seconds
        if (tick >= life - 50 && tick % 5 == 0)
        {
            if (tick % 10 == 0)
                box hide();
            else
                box show();
        }

        players = getplayers();
        for (index = 0; index < players.size; index++)
        {
            player = players[index];
            if (!isdefined(player) || !isalive(player) || player.sessionstate != "playing")
                continue;
            if (!shared && player != owner)
                continue;
            if (player laststand::player_is_in_laststand())
                continue;
            if (distance(player.origin, box.origin) > radius)
                continue;

            player bandoleer_refill();
            box delete();
            return;
        }
    }

    box delete();
}

function bandoleer_spin()
{
    self endon("death");
    for (;;)
    {
        self rotateyaw(360, 3);
        wait(3);
    }
}

function bandoleer_refill()
{
    percent = bandoleer_percent();
    weapons = self getweaponslistprimaries();
    for (index = 0; index < weapons.size; index++)
    {
        weapon = weapons[index];
        if (!is_gun(weapon) || weapon.maxammo <= 0)
            continue;

        limit = weapon.maxammo + (self reserve_size(weapon));
        add = int(limit * percent / 100.0 + 0.5);
        if (add < 1)
            add = 1;

        if (isdefined(self.hq_pool))
        {
            total = self reserve_total(weapon) + add;
            if (total > limit)
                total = limit;
            self set_reserve(weapon, total);
        }
        else
        {
            total = self getweaponammostock(weapon) + add;
            if (total > weapon.maxammo)
                total = weapon.maxammo;
            self setweaponammostock(weapon, total);
        }
    }

    self playlocalsound("zmb_cha_ching");
    self iprintln("^5Bandoleer Bandit: ^7+" + percent + "% ammo");
}

// Run-n-Revive: a player who owns it revives any downed teammate within 5 m
// (hq_runrevive_radius, in units: 197 = 5 m) just by staying near them, while still free to
// move and shoot. A full revive takes twice the normal 3 seconds (hq_runrevive_time, 6), or the
// normal 3 seconds with Quick Revive. Several owners nearby do not stack: the fastest one
// counts. Progress starts over when no owner is near, the same as letting go of a normal
// revive, and it waits while someone is doing a normal revive on that player.
function start_runrevive()
{
    if (isdefined(level.hq_runrevive_watch))
        return;
    level.hq_runrevive_watch = true;
    level thread watch_runrevive();
}

function runrevive_meters()
{
    return int(getdvarint("hq_runrevive_radius", 197) / 39.37 + 0.5);
}

function watch_runrevive()
{
    level endon("end_game");

    step = 0.1;
    for (;;)
    {
        wait(step);
        radius = getdvarint("hq_runrevive_radius", 197);
        base = getdvarfloat("hq_runrevive_time", 6);
        if (base <= 0)
            base = 6;

        players = getplayers();
        for (index = 0; index < players.size; index++)
        {
            downed = players[index];
            if (!isdefined(downed))
                continue;

            if (!isalive(downed) || !(downed laststand::player_is_in_laststand()) || !isdefined(downed.revivetrigger))
            {
                downed.hq_rr_progress = undefined;
                downed rr_hud_clear();
                continue;
            }

            // a normal revive is going on: leave it to that
            if (isdefined(downed.revivetrigger.beingrevived) && downed.revivetrigger.beingrevived)
            {
                if (isdefined(downed.hq_rr_reviver))
                    downed.hq_rr_reviver rr_hud_clear();
                downed rr_hud_clear();
                continue;
            }

            reviver = undefined;
            best = 0;
            for (other = 0; other < players.size; other++)
            {
                mate = players[other];
                if (!isdefined(mate) || mate == downed || !isalive(mate) || mate.sessionstate != "playing")
                    continue;
                if (mate enh_rank("runrevive") <= 0 || mate laststand::player_is_in_laststand())
                    continue;
                if (distance(mate.origin, downed.origin) > radius)
                    continue;

                need = base;
                if (mate hasperk("specialty_quickrevive"))
                    need = base / 2;
                if (!isdefined(reviver) || need < best)
                {
                    reviver = mate;
                    best = need;
                }
            }

            if (!isdefined(reviver))
            {
                if (isdefined(downed.hq_rr_progress) && isdefined(downed.hq_rr_reviver))
                    downed.hq_rr_reviver rr_hud_clear();
                downed.hq_rr_progress = undefined;
                downed.hq_rr_reviver = undefined;
                downed rr_hud_clear();
                continue;
            }

            if (isdefined(downed.hq_rr_reviver) && downed.hq_rr_reviver != reviver)
                downed.hq_rr_reviver rr_hud_clear();
            downed.hq_rr_reviver = reviver;

            if (!isdefined(downed.hq_rr_progress))
                downed.hq_rr_progress = 0;
            downed.hq_rr_progress += step / best;

            if (downed.hq_rr_progress >= 1)
            {
                downed.hq_rr_progress = undefined;
                downed.hq_rr_reviver = undefined;
                downed rr_hud_clear();
                reviver rr_hud_clear();
                downed zm_laststand::revive_success(reviver);
                reviver iprintln("^5Run-n-Revive: ^7revived " + downed.name);
                continue;
            }

            pct = int(downed.hq_rr_progress * 100);
            reviver rr_hud("Reviving " + downed.name, pct);
            downed rr_hud("Being revived by " + reviver.name, pct);
        }
    }
}

// The text only changes with the names; the percent is a number field below it (new text
// every step was sent to all players as must-arrive messages).
function rr_hud(text, pct)
{
    if (!isdefined(self.hq_rr_hud))
    {
        hud = newclienthudelem(self);
        hud.horzalign = "center";
        hud.vertalign = "middle";
        hud.alignx = "center";
        hud.aligny = "middle";
        hud.y = 70;
        hud.font = "default";
        hud.fontscale = 1.4 * ui_scale();
        hud.color = (0.43, 0.8, 1);
        hud.foreground = true;
        hud.archived = false;
        self.hq_rr_hud = hud;

        value = newclienthudelem(self);
        value.horzalign = "center";
        value.vertalign = "middle";
        value.alignx = "center";
        value.aligny = "middle";
        value.y = 88;
        value.font = "default";
        value.fontscale = 1.4 * ui_scale();
        value.color = (1, 1, 1);
        value.foreground = true;
        value.archived = false;
        self.hq_rr_value = value;
    }
    if (!isdefined(self.hq_rr_text) || self.hq_rr_text != text)
    {
        self.hq_rr_text = text;
        self.hq_rr_hud settext(text);
    }
    if (isdefined(pct))
        self.hq_rr_value setvalue(pct);
}

function rr_hud_clear()
{
    if (isdefined(self) && isdefined(self.hq_rr_hud))
    {
        self.hq_rr_hud destroy();
        self.hq_rr_hud = undefined;
        self.hq_rr_text = undefined;
        if (isdefined(self.hq_rr_value))
            self.hq_rr_value destroy();
        self.hq_rr_value = undefined;
    }
}

// Adds points exactly, skipping the stock rounding up to tens in add_to_player_score.
function exact_points(points)
{
    if (!isdefined(points) || points <= 0 || level.intermission)
        return;

    self.score += points;
    self.pers["score"] = self.score;
    self incrementplayerstat("scoreEarned", points);
    self.score_total += points;
    level.score_total += points;
    level notify("hq_earned_points", self, points);
}

// Repair speed. The stock repair loop always waits a second after each plank and only Speed
// Cola changes the plank's own speed, so each level instead puts back extra planks during
// the same repair step: +25% a level is one extra plank in every four steps.
function start_repair()
{
    if (isdefined(self.hq_repair_watch))
        return;
    self.hq_repair_watch = true;
    self thread watch_repair();
}

function watch_repair()
{
    self endon("disconnect");

    for (;;)
    {
        self waittill("boarding_window", barrier);
        self thread extra_planks(barrier);
    }
}

function extra_planks(barrier)
{
    self endon("disconnect");

    rank = self enh_rank("repair");
    if (rank <= 0 || !isdefined(barrier) || !isdefined(barrier.zbarrier) || !isdefined(barrier.barrier_chunks))
        return;

    extra = rank * 0.25;
    count = int(extra);
    if (randomfloat(1) < extra - count)
        count++;

    upgraded = isdefined(self.pers_upgrades_awarded) && isdefined(self.pers_upgrades_awarded["board"]) &&
        self.pers_upgrades_awarded["board"];

    for (index = 0; index < count; index++)
    {
        // The plank the game is putting back right now needs a moment to leave the list.
        wait(0.15);
        if (zm_utility::all_chunks_intact(barrier, barrier.barrier_chunks))
            return;
        chunk = zm_utility::get_random_destroyed_chunk(barrier, barrier.barrier_chunks);
        if (!isdefined(chunk))
            return;
        barrier thread zm_blockers::replace_chunk(barrier, chunk, undefined, upgraded);
    }
}

// +5% a level, up to hq_speed_max_level levels. Set once per purchase.
function start_speed()
{
    self setmovespeedscale(1 + 0.05 * (self enh_rank("speed")) + class_num(self, "speed_bonus", 0));
}

// Perks and respawns set max health afresh, so the bonus is put back on top.
function start_health()
{
    if (!isdefined(self.hq_health_set))
    {
        self apply_health();
        self thread maintain_health();
    }
    else
    {
        self.hq_health_set = undefined;
        self setmaxhealth(self.hq_health_base);
        self apply_health();
    }
    self.health = self.maxhealth;
}

// Percent of max health each Max Health level adds: 10, or 20 for the Brawler class
// (classes plugin, "health_upgrade").
function health_step()
{
    return class_num(self, "health_upgrade", 10);
}

function apply_health()
{
    self.hq_health_base = self.maxhealth;
    self.hq_health_set = int(self.maxhealth * (100 + (self health_step()) * (self enh_rank("health"))) / 100.0 * class_num(self, "health_mult", 1)) +
        int(class_num(self, "health_add", 0));
    self setmaxhealth(self.hq_health_set);
}

function maintain_health()
{
    self endon("disconnect");

    for (;;)
    {
        wait(0.25);
        if (isalive(self) && self.maxhealth != self.hq_health_set)
            self apply_health();
    }
}

// Raises each gun's reserve limit. Whatever the game will not hold in the reserve
// itself is kept aside and fed back in as the reserve is used.
function start_reserves()
{
    first = !isdefined(self.hq_pool);
    if (first)
    {
        self.hq_pool = array();
        self.hq_stock = array();
    }

    weapons = self getweaponslistprimaries();
    for (index = 0; index < weapons.size; index++)
    {
        weapon = weapons[index];
        if (!is_gun(weapon) || weapon.maxammo <= 0)
            continue;

        name = base_name(weapon);
        if (!isdefined(self.hq_pool[name]))
            self.hq_pool[name] = 0;

        stock = self getweaponammostock(weapon);
        extra = ammo_step(weapon);
        self set_reserve(weapon, stock + self.hq_pool[name] + extra);
    }

    if (first)
    {
        self thread maintain_reserves();
        self thread reserves_on_max_ammo();
    }
}

// Gives a gun this much reserve in total. What does not fit is held aside.
function set_reserve(weapon, total)
{
    name = base_name(weapon);
    self setweaponammostock(weapon, total);
    stock = self getweaponammostock(weapon);
    held = total - stock;
    if (held < 0)
        held = 0;
    self.hq_pool[name] = held;
    self.hq_stock[name] = stock;
}

// GobbleGum duration. The stock gum script reads a gum's length (level.bgb[name].limit) once,
// right when the gum is given, and gives the "bgb_update" notify just before. That notify
// wakes this thread at once, so the length is stretched for this player's gum and put back
// at the end of the frame. Timed gums (seconds) and round gums (rounds, rounded to the
// nearest whole round) are stretched; activated and event gums are left alone.
function gum_percent()
{
    return getdvarint("hq_gum_percent", 20);
}

function start_gumtime()
{
    if (isdefined(self.hq_gum_watch))
        return;
    self.hq_gum_watch = true;
    self thread watch_gum_give();
}

function watch_gum_give()
{
    self endon("disconnect");

    for (;;)
    {
        self waittill("bgb_update", name);

        if (!isdefined(name) || name == "none" || !isdefined(level.bgb) || !isdefined(level.bgb[name]))
            continue;
        rank = self enh_rank("gumtime");
        if (rank <= 0)
            continue;

        kind = level.bgb[name].limit_type;
        if (kind != "time" && kind != "rounds")
            continue;

        // keep the real length, in case two gums are given in the same frame
        if (!isdefined(level.hq_gum_base))
            level.hq_gum_base = array();
        if (!isdefined(level.hq_gum_base[name]))
            level.hq_gum_base[name] = level.bgb[name].limit;
        base = level.hq_gum_base[name];

        scale = (100 + gum_percent() * rank) / 100.0;
        if (kind == "rounds")
        {
            longer = int(base * scale + 0.5);
            if (longer < base)
                longer = base;
        }
        else
            longer = base * scale;

        level.bgb[name].limit = longer;
        self thread restore_gum_length(name);
    }
}

function restore_gum_length(name)
{
    waittillframeend;
    if (isdefined(level.hq_gum_base) && isdefined(level.hq_gum_base[name]))
        level.bgb[name].limit = level.hq_gum_base[name];
}

// Grenade reserve: BO3 will not hold more than a grenade's normal count (4), so, like the extra
// ammo, the extra grenades are held aside and handed over one at a time as grenades are
// thrown. Each level adds 2 (hq_grenade_step); 4 levels (hq_grenade_max_level) make 12 in
// total. Buying a level adds its grenades; Max Ammo and the HQ grenade refill fill the rest.
function nade_base()
{
    return getdvarint("hq_grenade_base", 4);
}

function nade_step()
{
    return getdvarint("hq_grenade_step", 2);
}

function nade_extra_limit()
{
    return nade_step() * (self enh_rank("grenades"));
}

// The grenade's own normal count.
function nade_normal(lethal)
{
    if (isdefined(lethal.clipsize) && lethal.clipsize > 0)
        return lethal.clipsize;
    return nade_base();
}

function start_grenades()
{
    if (!isdefined(self.hq_nade_pool))
        self.hq_nade_pool = 0;
    self.hq_nade_pool += nade_step();
    if (self.hq_nade_pool > self nade_extra_limit())
        self.hq_nade_pool = self nade_extra_limit();

    if (isdefined(self.hq_nade_watch))
        return;
    self.hq_nade_watch = true;
    self thread maintain_grenades();
    self thread grenades_on_max_ammo();
}

// True if any were added.
function fill_nade_pool()
{
    limit = self nade_extra_limit();
    if (limit <= 0)
        return false;
    if (!isdefined(self.hq_nade_pool))
        self.hq_nade_pool = 0;
    if (self.hq_nade_pool >= limit)
        return false;
    self.hq_nade_pool = limit;
    return true;
}

function grenades_on_max_ammo()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("zmb_max_ammo");
        self fill_nade_pool();
    }
}

function maintain_grenades()
{
    self endon("disconnect");

    for (;;)
    {
        wait(0.2);
        held = 0;
        if (isalive(self) && !(self laststand::player_is_in_laststand()))
        {
            lethal = self zm_utility::get_player_lethal_grenade();
            if (isdefined(lethal) && lethal != level.weaponnone && self hasweapon(lethal) && self.hq_nade_pool > 0)
            {
                count = self getweaponammoclip(lethal);
                normal = self nade_normal(lethal);
                if (count < normal)
                {
                    give = normal - count;
                    if (give > self.hq_nade_pool)
                        give = self.hq_nade_pool;
                    self setweaponammoclip(lethal, count + give);
                    self.hq_nade_pool -= (self getweaponammoclip(lethal)) - count;
                    if (self.hq_nade_pool < 0)
                        self.hq_nade_pool = 0;
                }
            }
            held = self.hq_nade_pool;
        }
        self show_nade_pool(held);
    }
}

function show_nade_pool(held)
{
    if (!isdefined(self.hq_nade_value))
    {
        self.hq_nade_label = self reserve_hud(-54);
        self.hq_nade_label.y = -100;
        self.hq_nade_label settext("Extra grenades");
        self.hq_nade_value = self reserve_hud(-14);
        self.hq_nade_value.y = -100;
    }

    shown = 0;
    if (held > 0)
        shown = 1;
    self.hq_nade_label.alpha = shown;
    self.hq_nade_value.alpha = shown;
    self.hq_nade_value setvalue(held);
}

// Percent of a gun's own reserve that each level of Max ammo adds. Change with: set hq_ammo_percent 20
function ammo_percent()
{
    return getdvarint("hq_ammo_percent", 20);
}

// Rounds one level adds to this gun (its normal reserve times the percent, at least 1).
function ammo_step(weapon)
{
    step = int(weapon.maxammo * ammo_percent() / 100.0 + 0.5);
    if (step < 1)
        step = 1;
    return step;
}

function reserve_size(weapon)
{
    rank = self enh_rank("ammo");
    extra = int(weapon.maxammo * class_num(self, "reserve_bonus", 0) + 0.5);
    if (rank <= 0)
        return extra;
    return int(weapon.maxammo * ammo_percent() * rank / 100.0 + 0.5) + extra;
}

// Fills a gun to its raised limit. True if it was not already there.
function refill_reserve(weapon)
{
    if (!isdefined(self.hq_pool) || !is_gun(weapon) || weapon.maxammo <= 0)
        return false;

    limit = weapon.maxammo + (self reserve_size(weapon));
    if ((self reserve_total(weapon)) >= limit)
        return false;

    self set_reserve(weapon, limit);
    return true;
}

// Reserve plus anything held aside for the gun.
function reserve_total(weapon)
{
    total = self getweaponammostock(weapon);
    if (isdefined(self.hq_pool) && isdefined(self.hq_pool[base_name(weapon)]))
        total += self.hq_pool[base_name(weapon)];
    return total;
}

function reserves_on_max_ammo()
{
    self endon("disconnect");

    for (;;)
    {
        self waittill("zmb_max_ammo");
        // Let the game's own refill land first.
        wait(0.1);
        weapons = self getweaponslistprimaries();
        for (index = 0; index < weapons.size; index++)
            self refill_reserve(weapons[index]);
    }
}

function maintain_reserves()
{
    self endon("disconnect");

    for (;;)
    {
        wait(0.2);
        if (!isalive(self) || self laststand::player_is_in_laststand())
            continue;

        weapons = self getweaponslistprimaries();
        for (index = 0; index < weapons.size; index++)
            self feed_reserve(weapons[index]);
        self show_reserve();
    }
}

// The game's own counter stops at normal, so the held-aside rounds are shown
// separately, above it.
function show_reserve()
{
    held = 0;
    weapon = self getcurrentweapon();
    if (isdefined(weapon) && is_gun(weapon))
    {
        name = base_name(weapon);
        if (isdefined(self.hq_pool[name]))
            held = self.hq_pool[name];
    }

    if (!isdefined(self.hq_ammo_value))
    {
        self.hq_ammo_label = self reserve_hud(-54);
        self.hq_ammo_label settext("Extra ammo");
        self.hq_ammo_value = self reserve_hud(-14);
    }

    shown = 0;
    if (held > 0)
        shown = 1;
    self.hq_ammo_label.alpha = shown;
    self.hq_ammo_value.alpha = shown;
    self.hq_ammo_value setvalue(held);
}

function reserve_hud(x)
{
    hud = newclienthudelem(self);
    hud.horzalign = "right";
    hud.vertalign = "bottom";
    hud.alignx = "right";
    hud.aligny = "bottom";
    hud.x = x;
    hud.y = -80;
    hud.font = "default";
    hud.fontscale = 1.4 * ui_scale();
    hud.foreground = true;
    hud.archived = false;
    hud.hidewheninmenu = true;
    return hud;
}

function feed_reserve(weapon)
{
    if (!is_gun(weapon) || weapon.maxammo <= 0)
        return;

    name = base_name(weapon);
    full = self reserve_size(weapon);
    stock = self getweaponammostock(weapon);

    // A gun first seen with a full reserve, or topped up by the game, gets it all.
    if (!isdefined(self.hq_pool[name]))
    {
        self.hq_pool[name] = 0;
        if (stock >= weapon.maxammo)
        {
            self refill_reserve(weapon);
            return;
        }
    }
    else if (isdefined(self.hq_stock[name]) && stock > self.hq_stock[name] && stock >= weapon.maxammo)
    {
        self.hq_stock[name] = stock;
        self refill_reserve(weapon);
        return;
    }

    pool = self.hq_pool[name];
    if (pool > full)
        pool = full;

    if (pool > 0 && stock < weapon.maxammo)
    {
        amount = weapon.maxammo - stock;
        if (amount > pool)
            amount = pool;
        self setweaponammostock(weapon, stock + amount);
        pool -= amount;
        stock = self getweaponammostock(weapon);
    }

    self.hq_pool[name] = pool;
    self.hq_stock[name] = stock;
}

// Every hit on an enemy passes through level.callbackActorDamage. Scale it there
// and hand it on to the game unchanged otherwise.
function hook_damage()
{
    if (!isdefined(level.callbackactordamage))
        return;

    level.hq_actor_damage = level.callbackactordamage;
    level.callbackactordamage = &enhanced_actor_damage;
}

function enhanced_actor_damage(inflictor, attacker, damage, flags, mod, weapon, point, direction, hitloc, origin, time, boneindex, modelindex, surfacetype, normal)
{
    // A hit that already kills is left alone. Scripted kills (the Apothicon Servant's black hole
    // and other "kill it now" damage) pass huge values; multiplying those overflowed and the
    // zombie lived on the server while the client had already removed it (invisible zombies).
    if (isdefined(attacker) && isplayer(attacker) && isdefined(attacker.hq_enh) && isdefined(mod) &&
        isdefined(self.health) && damage < self.health)
    {
        boosted = attacker enhanced_damage(damage, mod, weapon);

        // TEMP trace: remove once enhancement damage is confirmed.
        if (boosted != damage)
        {
            if (!isdefined(level.hq_enh_traced))
                level.hq_enh_traced = array();
            if (!isdefined(level.hq_enh_traced[mod]))
                level.hq_enh_traced[mod] = 0;
            if (level.hq_enh_traced[mod] < 8)
            {
                level.hq_enh_traced[mod]++;
                logprint("HQ_ENH mod=" + mod + " in=" + damage + " out=" + boosted + " health=" + self.health + "\n");
            }
        }
        damage = boosted;
    }

    if (isdefined(attacker) && isplayer(attacker) && damage > 0)
        attacker queue_damage_number(damage, is_head_hit(hitloc));

    self [[level.hq_actor_damage]](inflictor, attacker, damage, flags, mod, weapon, point, direction, hitloc, origin, time, boneindex, modelindex, surfacetype, normal);
}

// ---- Damage numbers ----
// Small numbers to the right of and above the crosshair, one per hit. They float up and fade.
// Hits landing in the same moment (shotgun pellets) are added into one number.
// Each player can switch them off in HQ Settings; the whole server can with: set hq_damage_numbers 0
function is_head_hit(hitloc)
{
    return isdefined(hitloc) && (hitloc == "head" || hitloc == "helmet" || hitloc == "neck");
}

// self is the player who did the damage.
function queue_damage_number(amount, head)
{
    if (getdvarint("hq_damage_numbers", 1) != 1 || (isdefined(self.hq_numbers_off) && self.hq_numbers_off))
        return;
    if (!isdefined(self.hq_dmg_acc))
        self.hq_dmg_acc = 0;
    self.hq_dmg_acc += amount;
    if (head)
        self.hq_dmg_head = true;
    if (isdefined(self.hq_dmg_flush))
        return;
    self.hq_dmg_flush = true;
    self thread flush_damage_number();
}

function flush_damage_number()
{
    self endon("disconnect");
    wait(0.05);
    amount = self.hq_dmg_acc;
    head = isdefined(self.hq_dmg_head);
    self.hq_dmg_acc = 0;
    self.hq_dmg_head = undefined;
    self.hq_dmg_flush = undefined;
    if (amount > 0)
        self show_damage_number(int(amount), head);
}

function show_damage_number(amount, head)
{
    // A few at a time: the oldest is cleared when all slots are in use.
    if (!isdefined(self.hq_dmg_nums))
    {
        self.hq_dmg_nums = array();
        self.hq_dmg_slot = 0;
    }
    slot = self.hq_dmg_slot;
    self.hq_dmg_slot = (slot + 1) % 8;
    if (isdefined(self.hq_dmg_nums[slot]))
        self.hq_dmg_nums[slot] destroy();

    elem = newclienthudelem(self);
    elem.horzalign = "center";
    elem.vertalign = "middle";
    elem.alignx = "left";
    elem.aligny = "middle";
    elem.x = 36 + randomint(16);
    elem.y = -16 - randomint(10);
    elem.fontscale = 1.1;
    elem.color = (1, 1, 1);
    if (head)
        elem.color = (1, 0.82, 0.2);
    elem.alpha = 1;
    elem.sort = 6;
    elem.hidewheninmenu = true;
    elem setvalue(amount);
    self.hq_dmg_nums[slot] = elem;
    elem thread float_damage_number();
}

function float_damage_number()
{
    wait(0.05);
    if (!isdefined(self))
        return;
    self moveovertime(0.6);
    self.y -= 24;
    self fadeovertime(0.6);
    self.alpha = 0;
    wait(0.6);
    if (isdefined(self))
        self destroy();
}

// self is the attacking player.
function enhanced_damage(damage, mod, weapon)
{
    // Worked in floats and capped, so a large hit can never wrap around to a small or negative one.
    if (issubstr(mod, "MOD_MELEE"))
        return damage_cap(float(damage) * (100 + 25 * (self enh_rank("melee"))) / 100.0);

    total = float(damage);
    if (mod == "MOD_GRENADE" || mod == "MOD_GRENADE_SPLASH" || mod == "MOD_PROJECTILE" ||
        mod == "MOD_PROJECTILE_SPLASH" || mod == "MOD_EXPLOSIVE")
        total = total * (100 + 25 * (self enh_rank("explosive"))) / 100.0;

    if (isdefined(weapon) && weapon != level.weaponnone)
        total = total * (20 + (self enh_rank("gun_" + base_name(weapon)))) / 20.0;

    // Double Shot: bullets hit again for half (level 1) or full (level 2) of the damage above,
    // so it stacks on top of the weapon damage upgrade.
    double = self enh_rank("doubleshot");
    if (double > 0 && (mod == "MOD_PISTOL_BULLET" || mod == "MOD_RIFLE_BULLET" || mod == "MOD_HEAD_SHOT"))
        total = total * (1 + 0.5 * double);

    return damage_cap(total);
}

function damage_cap(value)
{
    if (value > 2000000000)
        return 2000000000;
    return int(value);
}


// ---------------------------------------------------------------- Roguelike mode
// The pregame plugin's mode vote sets level.midnight_game_mode. In Roguelike the HQ box only
// sells Armory items; the roguelike script offers three of the items below after every round,
// for free. Normal mode keeps the HQ box as it is.

function is_roguelike()
{
    return isdefined(level.midnight_game_mode) && level.midnight_game_mode == "roguelike";
}

function watch_game_mode()
{
    level endon("end_game");
    if (!isdefined(level.midnight_game_mode))
        level waittill("midnight_game_mode");
    if (!is_roguelike())
        return;

    // The HQ boxes stay up in Roguelike, but only for the Armory, Players and Settings:
    // enhancements, perks and ordnance come from the free picks instead (rogue_shop_locked).
    logprint("HQ roguelike: box open, enhancements / perks / ordnance not for sale\n");
}

// In Roguelike the box sells no enhancements, custom perks, map perks or ordnance; those
// come from the round picks. Free grants (the picks themselves, hq_free) still go through.
function rogue_shop_locked()
{
    if (!is_roguelike() || (isdefined(self.hq_free) && self.hq_free) ||
        (isdefined(self.hq_free_place) && self.hq_free_place))
        return false;
    self iprintln("Not for sale in Roguelike mode: pick it at the end of a round");
    return true;
}

function rogue_offer(kind, value, group, title, desc)
{
    offer = spawnstruct();
    offer.kind = kind;
    offer.value = value;
    offer.group = group;
    offer.title = title;
    offer.desc = desc;
    return offer;
}

// Everything this player can still be given: upgrades, perks (custom and the map's own)
// and ordnance, all in one pool.
function rogue_pool()
{
    pool = array();

    kinds = array("health", "ammo", "grenades", "gumtime", "explosive", "melee", "speed", "repair", "points");
    titles = array("Max Health +10%", "Max Ammo +" + ammo_percent() + "%", "Grenade Reserve +" + nade_step(),
        "GobbleGum Duration +" + gum_percent() + "%", "Explosive Damage +25%", "Melee Damage +25%",
        "Move Speed +5%", "Repair Speed +25%", "Point Multiplier +10%");
    for (index = 0; index < kinds.size; index++)
    {
        kind = kinds[index];
        rank = self enh_rank(kind);
        if (enh_limit(kind) > 0 && rank >= enh_limit(kind))
            continue;
        pool[pool.size] = rogue_offer("enh", kind, "UPGRADE", titles[index], rogue_desc(kind, rank));
    }

    weapon = self getcurrentweapon();
    if (isdefined(weapon) && is_gun(weapon))
    {
        name = base_name(weapon);
        pool[pool.size] = rogue_offer("enh", "weapon", "UPGRADE", weapon_label(name) + " Damage +5%",
            "For the gun in your hands  /  level " + (self enh_rank("gun_" + name) + 1));
    }

    share = self enh_rank("pointshare");
    if (share == 0)
        pool[pool.size] = rogue_offer("enh", "pointshare", "PERK", "Point Share", "Teammates get 10% of the points you earn");
    else if (share == 1)
        pool[pool.size] = rogue_offer("enh", "pointshare", "PERK", "Point Share (Upgraded)", "Teammates get 20% of the points you earn");
    if (self enh_rank("runrevive") == 0)
        pool[pool.size] = rogue_offer("enh", "runrevive", "PERK", "Run-n-Revive", "Stand near a downed teammate to revive them");
    if (self enh_rank("bandoleer") == 0)
        pool[pool.size] = rogue_offer("enh", "bandoleer", "PERK", "Bandoleer Bandit", bandoleer_chance() + "% of kills drop an ammo box");

    if (isdefined(self.num_perks))
    {
        missing = self missing_map_perks();
        for (index = 0; index < missing.size; index++)
            pool[pool.size] = rogue_offer("perk", missing[index].perk, "PERK", perk_label(missing[index].perk), "The map's perk, free");
    }

    // Sentries (turrets) are only in the pool for the Engineer class (classes plugin gives
    // Engineers an extra sentry, "sentry_extra"); everyone else never sees them.
    if (class_num(self, "sentry_extra", 0) > 0)
    {
        if (self live_sentries(false) < self sentry_limit() && map_weapons("lmg").size > 0)
            pool[pool.size] = rogue_offer("sentry", false, "ORDNANCE", "Sentry Gun", "Place it now, it fights until the round ends");
        if (can_upgrade(self sentry_mark()) && map_weapons("lmg").size > 0)
            pool[pool.size] = rogue_offer("sentry_up", false, "ORDNANCE", "Sentry Upgrade " + mark_name(self sentry_mark() + 1), "Fewer shots to kill, more points per shot");
        if (isdefined(esentry_weapon()))
        {
            if (self live_sentries(true) < self sentry_limit())
                pool[pool.size] = rogue_offer("sentry", true, "ORDNANCE", "Explosive Sentry", "Place it now, rockets until the round ends");
            if (can_upgrade(self esentry_mark()))
                pool[pool.size] = rogue_offer("esentry_up", true, "ORDNANCE", "Explosive Sentry Upgrade " + mark_name(self esentry_mark() + 1), "Fewer rockets to kill, more points");
        }
    }
    return pool;
}

function rogue_desc(kind, rank)
{
    level_text = "level " + (rank + 1);
    if (enh_limit(kind) > 0)
        level_text += " of " + enh_limit(kind);
    switch (kind)
    {
        case "health": return "Stacks with Juggernog  /  " + level_text;
        case "ammo": return "Every gun's reserve  /  " + level_text;
        case "grenades": return "Extra lethal grenades  /  " + level_text;
        case "gumtime": return "Timed and round gums last longer  /  " + level_text;
        case "explosive": return "Grenades, launchers, any blast  /  " + level_text;
        case "melee": return "Knife and melee weapons  /  " + level_text;
        case "speed": return "Adds to Stamin-Up  /  " + level_text;
        case "repair": return "Window rebuild speed  /  " + level_text;
        case "points": return "Of every award, double points too  /  " + level_text;
    }
    return level_text;
}

function rogue_grant(offer)
{
    switch (offer.kind)
    {
        case "enh":
            self.hq_free = true;
            self buy_enhancement(offer.value);
            self.hq_free = undefined;
            break;
        case "perk":
            if (!self hasperk(offer.value))
                self zm_perks::give_perk(offer.value, false);
            self playlocalsound("zmb_cha_ching");
            self iprintln("Got " + perk_label(offer.value));
            break;
        case "sentry_up":
            self.hq_free = true;
            self upgrade_sentry();
            self.hq_free = undefined;
            break;
        case "esentry_up":
            self.hq_free = true;
            self upgrade_esentry();
            self.hq_free = undefined;
            break;
        case "sentry":
            self thread rogue_place_sentry(offer.value);
            break;
    }
}

// Placement waits until the player is free to place, and starts over if they go down.
function rogue_place_sentry(explosive)
{
    self endon("disconnect");
    level endon("end_game");

    for (;;)
    {
        while (!isalive(self) || self laststand::player_is_in_laststand() ||
            (isdefined(self.hq_placing) && self.hq_placing) || isdefined(self.rogue_picking))
            wait(0.25);

        if (explosive)
        {
            if (isdefined(self.hq_esentry))
                return;
            weapon = esentry_weapon();
        }
        else
        {
            if (isdefined(self.hq_sentry))
                return;
            guns = map_weapons("lmg");
            weapon = undefined;
            if (guns.size > 0)
                weapon = guns[randomint(guns.size)];
        }
        if (!isdefined(weapon))
            return;

        self.hq_placing = true;
        self.hq_free_place = true;
        self place_sentry(weapon, explosive);
        self.hq_free_place = undefined;

        if ((explosive && isdefined(self.hq_esentry)) || (!explosive && isdefined(self.hq_sentry)))
            return;
        wait(1);
    }
}
