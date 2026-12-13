#using scripts/shared/laststand_shared;
#using scripts/shared/util_shared;
#using scripts/zm/_zm_laststand;
#using scripts/zm/_zm_powerups;
#using scripts/zm/_zm_score;
#using scripts/zm/_zm_utility;
#namespace mclass;

// Class system. Players pick a class in the pre-game lobby (melee cycles, or !class <name>).
// Every class can be taken by one player only; any number of players can stay on No class.
// Classes switch on when the match starts. A player who joins later (or a server without
// the pregame plugin) can pick once with !class <name>.
//
// Abilities (Medic, Mobile Armory): tap the ability key to use the selected ability, hold it
// to switch to the next one. The key is "+actionslot <class_ability_slot>" (default 1), e.g.
//   bind G "+actionslot 1"
// Chat works too: !ability, !medkit, !hqbox, !maxammo, !protector
//
// Several bonuses live in the headquarters plugin (sentries, health, move speed, reserves,
// the temporary HQ box). It asks this plugin through level.class_stat.
//
// Settings (server cfg):
//   set plugin_classes 0             turn the plugin off
//   set class_ability_slot 1         actionslot used for abilities (1-4)
//   set class_late_pick 1            late joiners may pick a class once (0 = off)
//   set class_brawler_bosses 0       1 = Brawler melee kills also count against bosses
//   set class_brawler_hits 2         Brawler melee hits to kill after round 1 (round 1 is always 1)
//   set class_medkit_model ""        model for the Medic's med-kit
//   set class_protector_cooldown 300 Civil Protector cooldown (summon is a stub for now)
//
// Other plugins can add the Civil Protector later with:
//   level.mc_civil_protector = &my_summon;   // function(player) returns true if summoned

function autoexec __init__()
{
    if (getdvarstring("plugin_classes") == "0")
        return;

    build_classes();
    level.class_stat = &class_stat;
    level.mc_class_tag = &class_tag;
    level.mc_class_name = &class_name;
    level thread watch_connect();
    level thread start();
}

function start()
{
    level thread lobby_loop();
    level thread watch_lock();
    level thread hook_damage_late();
    level thread spent_listener();
    level thread income_listener();
    level thread support_loop();
    level thread revive_loop();
    level thread hook_doors();
}

// ---------------------------------------------------------------- Class list

function add_class(id, name, tag, desc, abilities)
{
    entry = spawnstruct();
    entry.id = id;
    entry.name = name;
    entry.tag = tag;
    entry.desc = desc;
    entry.abilities = abilities;
    level.mc_classes[level.mc_classes.size] = entry;
}

function ability(id, name, cooldown)
{
    entry = spawnstruct();
    entry.id = id;
    entry.name = name;
    entry.cooldown = cooldown;
    return entry;
}

function build_classes()
{
    level.mc_classes = array();
    add_class("none", "No class", "", array("Default. Nothing changes."), array());
    add_class("soldier", "Soldier", "SOL", array(
        "+15% bullet weapon damage",
        "-35% hip fire spread",
        "Keeps primary gun when downed",
        "Bowie knife on spawn"), array());
    add_class("medic", "Medic", "MED", array(
        "Teammates within 15m heal 15% faster",
        "Med-kit: +25% health in 5m for 2 min",
        "Quick Revive: instant revives",
        "No Quick Revive: revives at QR speed"),
        array(ability("medkit", "Med-Kit", 180)));
    add_class("engineer", "Engineer", "ENG", array(
        "+20% sentry damage",
        "+1 sentry limit (each type)",
        "Sentries last 1 extra round",
        "Sentry price & upgrades -20%"), array());
    add_class("olympian", "Olympian", "OLY", array(
        "Move speed upgrade starts maxed",
        "Stamin-Up gives infinite sprint",
        "Doors cost you 15% more"), array());
    add_class("brawler", "Brawler", "BRW", array(
        "Melee kills in 2 hits (1 in round 1)",
        "Longer melee reach",
        "Faster melee recovery",
        "+100% base health",
        "Max Health upgrades +20% a level",
        "-25% damage except melee"), array());
    add_class("armory", "Mobile Armory", "ARM", array(
        "Temporary HQ box (1 per round)",
        "+50% reserve ammo",
        "Drop a Max Ammo (5 min cooldown)",
        "Civil Protector (coming later)"),
        array(ability("hqbox", "HQ Box", 0), ability("maxammo", "Max Ammo", 300),
            ability("protector", "Civil Protector", getdvarint("class_protector_cooldown", 300))));
    add_class("alcoholic", "Alcoholic", "ALC", array(
        "No perk limit",
        "+15% to perk stats (Jugg health,",
        "  Stamin-Up speed, Double Tap dmg)",
        "Perks cost 10% less"), array());
    add_class("banker", "Banker", "BNK", array(
        "+15% on all points earned",
        "Doors cost you 10% less"), array());
}

function find_class(id)
{
    foreach (entry in level.mc_classes)
    {
        if (entry.id == id)
            return entry;
    }
    return level.mc_classes[0];
}

function class_index(id)
{
    for (index = 0; index < level.mc_classes.size; index++)
    {
        if (level.mc_classes[index].id == id)
            return index;
    }
    return 0;
}

// Chat names: the id, the full name, or a part of it ("arm", "med", "none").
function match_class(text)
{
    text = tolower(text);
    if (text == "none" || text == "no" || text == "default" || text == "off")
        return "none";
    foreach (entry in level.mc_classes)
    {
        if (text == entry.id || text == tolower(entry.name) || text == tolower(entry.tag))
            return entry.id;
    }
    if (text.size >= 3)
    {
        foreach (entry in level.mc_classes)
        {
            if (issubstr(tolower(entry.name), text))
                return entry.id;
        }
    }
    return undefined;
}

// The class a player has picked (live or not).
function picked()
{
    if (isdefined(self.mc_class))
        return self.mc_class;
    return "none";
}

// The class that is switched on for this player.
function active_class()
{
    if (is_true(self.mc_class_active) && isdefined(self.mc_class))
        return self.mc_class;
    return "none";
}

function holder(id)
{
    if (id == "none")
        return undefined;
    foreach (player in getplayers())
    {
        if (player picked() == id)
            return player;
    }
    return undefined;
}

function class_name(player)
{
    if (!isdefined(player))
        return "";
    if (player picked() == "none")
        return "None";
    return find_class(player picked()).name;
}

function class_tag(player)
{
    if (!isdefined(player))
        return "";
    return find_class(player picked()).tag;
}

// ---------------------------------------------------------------- Picking

function lobby_open()
{
    return is_true(level.pregame_active) && !is_true(level.mc_locked);
}

function try_pick(id, quiet)
{
    if (!isdefined(id))
        return false;
    if (is_true(level.mc_locked))
    {
        if (self picked() != "none" || is_true(self.mc_late_used))
        {
            self iprintln("Classes are locked for this match");
            return false;
        }
        if (getdvarstring("class_late_pick", "1") == "0")
        {
            self iprintln("Classes can only be picked in the pre-game lobby");
            return false;
        }
        if (id == "none")
            return false;
    }
    other = holder(id);
    if (isdefined(other) && other != self)
    {
        if (!is_true(quiet))
            self iprintln(find_class(id).name + " is taken by " + other.name);
        return false;
    }
    self.mc_class = id;
    if (id == "none")
        iprintln(self.name + " has no class");
    else
        iprintln(self.name + " is the ^5" + find_class(id).name);

    if (is_true(level.mc_locked))
    {
        self.mc_late_used = true;
        self activate_class();
    }
    return true;
}

// Next free class (No class is always free), wrapping round.
function cycle_class()
{
    count = level.mc_classes.size;
    start = class_index(self picked());
    for (step = 1; step <= count; step++)
    {
        entry = level.mc_classes[(start + step) % count];
        other = holder(entry.id);
        if (!isdefined(other) || other == self)
        {
            self try_pick(entry.id, true);
            return;
        }
    }
}

// The match has started once the pre-game lobby has closed (or there is none).
function watch_lock()
{
    level endon("end_game");
    while (true)
    {
        if (!is_true(level.pregame_active))
        {
            if (isdefined(level.pregame_done) || isdefined(level.midnight_game_mode))
                break;
            if (getdvarstring("plugin_pregame") == "0" && is_true(level.passed_introscreen))
                break;
            if (isdefined(level.round_number) && level.round_number >= 2)
                break;
        }
        wait(0.1);
    }
    level.mc_locked = true;
    foreach (player in getplayers())
    {
        player destroy_lobby_hud();
        if (player picked() != "none")
            player activate_class();
    }
}

// ---------------------------------------------------------------- Players

function watch_connect()
{
    for (;;)
    {
        level waittill("connected", player);
        player thread player_init();
    }
}

function player_init()
{
    self endon("disconnect");
    self.mc_class = "none";
    self thread chat_listener();
    for (;;)
    {
        self waittill("spawned_player");
        self wait_loaded();
        if (self active_class() != "none")
            self thread apply_spawn();
        else if (is_true(level.mc_locked) && !is_true(self.mc_late_used) && !is_true(self.mc_late_offered) &&
            getdvarstring("class_late_pick", "1") != "0")
            self thread late_picker();
    }
}

// Holds until the player's game has finished loading (midnight_menu/join_ready.gsc), so the
// class HUD and picker are not sent to a game still on the loading screen.
function wait_loaded()
{
    if (!isdefined(level.midnight_player_loaded))
        return;
    while (!(self [[level.midnight_player_loaded]]()))
        wait(0.25);
}

function activate_class()
{
    self notify("mc_class_end");
    self.mc_class_active = true;
    self.mc_ability_index = 0;
    self.mc_cd = array();
    id = self active_class();
    logprint("CLASS " + self.name + " = " + id + "\n");

    if (id == "soldier")
    {
        self thread keep_perk("specialty_bulletaccuracy");
        self thread soldier_downed();
    }
    else if (id == "olympian")
        self thread olympian_loop();
    else if (id == "brawler")
    {
        self thread keep_perk("specialty_fastmeleerecovery");
        self thread brawler_reach();
    }
    else if (id == "alcoholic")
        self thread alcoholic_loop();

    if (find_class(id).abilities.size > 0)
        self thread ability_input();
    self thread class_hud();
    self thread apply_spawn();
}

// Things a respawn takes away.
function apply_spawn()
{
    self endon("disconnect");
    self endon("mc_class_end");
    wait(1);
    if (!isalive(self))
        return;
    id = self active_class();
    if (id == "soldier")
        self give_bowie();
    else if (id == "olympian" && isdefined(level.hq_class_enh))
        [[level.hq_class_enh]](self, "speed", getdvarint("hq_speed_max_level", 10));
    else if (id == "armory" && isdefined(level.hq_class_reserves))
        [[level.hq_class_reserves]](self);
    if (isdefined(level.hq_class_speed))
        [[level.hq_class_speed]](self);
    self.mc_health_last = undefined;
}

// Engine perks the class adds. Perks can be cleared on a down, so they are put back.
function keep_perk(perk)
{
    self endon("disconnect");
    self endon("mc_class_end");
    for (;;)
    {
        if (isalive(self) && !self hasperk(perk))
            self setperk(perk);
        wait(1);
    }
}

// ---------------------------------------------------------------- Shared numbers
// The headquarters plugin calls this as [[level.class_stat]](player, key, fallback).

function class_stat(player, key, fallback)
{
    if (!isdefined(player) || !isplayer(player))
        return fallback;
    id = player active_class();
    switch (key)
    {
        case "sentry_damage":
            if (id == "engineer")
                return 1 + getdvarint("class_eng_sentry_damage", 20) / 100.0;
            break;
        case "sentry_extra":
            if (id == "engineer")
                return 1;
            break;
        case "sentry_rounds":
            if (id == "engineer")
                return 1;
            break;
        case "sentry_cost":
            if (id == "engineer")
                return 1 - getdvarint("class_eng_sentry_discount", 20) / 100.0;
            break;
        case "health_mult":
            if (is_true(player.mc_in_medkit))
                return 1 + getdvarint("class_medkit_health", 25) / 100.0;
            break;
        case "health_upgrade":
            if (id == "brawler")
                return getdvarint("class_brawler_health_upgrade", 20);
            break;
        case "health_add":
            add = 0;
            if (id == "brawler")
                add += getdvarint("class_brawler_health", 100);
            if (id == "alcoholic" && player hasperk("specialty_armorvest"))
                add += int((getdvarint("class_jugg_health", 250) - 100) * 0.15);
            return add;
        case "speed_bonus":
            if (id == "alcoholic" && player hasperk("specialty_staminup"))
                return 0.01;
            break;
        case "reserve_bonus":
            if (id == "armory")
                return getdvarint("class_armory_reserve", 50) / 100.0;
            break;
    }
    return fallback;
}

// ---------------------------------------------------------------- Damage

// Chained after the headquarters hook so its damage numbers show the class change.
function hook_damage_late()
{
    deadline = gettime() + 6000;
    while (!isdefined(level.hq_actor_damage) && gettime() < deadline)
        wait(0.1);
    wait(0.5);
    if (!isdefined(level.callbackactordamage))
        return;
    level.mc_actor_damage = level.callbackactordamage;
    level.callbackactordamage = &class_actor_damage;
}

function class_actor_damage(inflictor, attacker, damage, flags, mod, weapon, point, direction, hitloc, origin, time, boneindex, modelindex, surfacetype, normal)
{
    if (isdefined(attacker) && isplayer(attacker) && isdefined(mod) && isdefined(self.health) &&
        damage > 0 && damage < self.health && attacker active_class() != "none")
        damage = attacker class_damage(self, damage, mod, weapon);

    self [[level.mc_actor_damage]](inflictor, attacker, damage, flags, mod, weapon, point, direction, hitloc, origin, time, boneindex, modelindex, surfacetype, normal);
}

function is_bullet(mod)
{
    return mod == "MOD_PISTOL_BULLET" || mod == "MOD_RIFLE_BULLET" || mod == "MOD_HEAD_SHOT";
}

function is_boss(target)
{
    if (is_true(target.is_boss))
        return true;
    if (!isdefined(target.archetype))
        return false;
    bosses = array("margwa", "mechz", "raz", "sentinel_drone", "thrasher", "keeper", "apothicon_fury");
    foreach (name in bosses)
    {
        if (target.archetype == name)
            return true;
    }
    return false;
}

function class_damage(target, damage, mod, weapon)
{
    id = self active_class();
    total = float(damage);
    melee = issubstr(mod, "MOD_MELEE");

    if (id == "brawler")
    {
        if (melee)
        {
            if (is_boss(target) && getdvarstring("class_brawler_bosses") != "1")
                return damage;
            // Round 1: one hit. After that: two hits, whatever the round (half the zombie's
            // full health each). Set class_brawler_hits to change the number of hits.
            if (!isdefined(level.round_number) || level.round_number <= 1)
                return target.health + 1;
            hits = getdvarint("class_brawler_hits", 2);
            if (hits < 1)
                hits = 1;
            dealt = int(target.maxhealth / hits) + 1;
            if (dealt > 2000000000)
                dealt = 2000000000;
            if (dealt < damage)
                dealt = damage;
            return dealt;
        }
        total = total * 0.75;
    }
    else if (id == "soldier" && is_bullet(mod))
        total = total * 1.15;
    else if (id == "alcoholic" && is_bullet(mod) && self hasperk("specialty_doubletap2"))
        total = total * 1.075;

    if (total > 2000000000)
        total = 2000000000;
    if (total < 1)
        total = 1;
    return int(total);
}

// ---------------------------------------------------------------- Soldier

function give_bowie()
{
    names = array(getdvarstring("class_bowie_weapon", "bowie_knife"), "bowie_knife", "classic_bowie_knife");
    bowie = undefined;
    foreach (name in names)
    {
        if (name == "")
            continue;
        weapon = getweapon(name);
        if (isdefined(weapon) && weapon != level.weaponnone)
        {
            bowie = weapon;
            break;
        }
    }
    if (!isdefined(bowie))
        return;

    current = self zm_utility::get_player_melee_weapon();
    if (isdefined(current) && current == bowie)
        return;
    if (isdefined(current) && current != level.weaponnone)
        self takeweapon(current);
    self giveweapon(bowie);
    self zm_utility::set_player_melee_weapon(bowie);
}

// When downed, the gun in hand (or the first primary) is handed back after the last stand
// pistol, with the ammo it had. Ammo spent while downed stays spent after the revive.
function soldier_downed()
{
    self endon("disconnect");
    self endon("mc_class_end");
    for (;;)
    {
        self waittill("entering_last_stand");
        gun = self getcurrentweapon();
        primaries = self getweaponslistprimaries();
        if (!isdefined(gun) || !isinarray(primaries, gun))
        {
            gun = undefined;
            if (primaries.size > 0)
                gun = primaries[0];
        }
        if (!isdefined(gun) || gun == level.weaponnone)
            continue;
        clip = self getweaponammoclip(gun);
        stock = self getweaponammostock(gun);

        wait(0.75);
        if (!self laststand::player_is_in_laststand())
            continue;

        gave = false;
        if (self getcurrentweapon() != gun)
        {
            if (!self hasweapon(gun))
            {
                self giveweapon(gun);
                self setweaponammoclip(gun, clip);
                self setweaponammostock(gun, stock);
                gave = true;
            }
            self switchtoweapon(gun);
        }

        while (isdefined(self) && self laststand::player_is_in_laststand())
        {
            if (self hasweapon(gun))
            {
                clip = self getweaponammoclip(gun);
                stock = self getweaponammostock(gun);
            }
            wait(0.1);
        }

        if (gave && isalive(self) && self.sessionstate == "playing")
        {
            wait(0.5);
            if (self hasweapon(gun))
            {
                self setweaponammoclip(gun, clip);
                self setweaponammostock(gun, stock);
            }
        }
    }
}

// ---------------------------------------------------------------- Olympian / Alcoholic

function olympian_loop()
{
    self endon("disconnect");
    self endon("mc_class_end");
    for (;;)
    {
        wait(0.5);
        has = self hasperk("specialty_staminup");
        if (has && !self hasperk("specialty_unlimitedsprint"))
        {
            self setperk("specialty_unlimitedsprint");
            self.mc_sprint_set = true;
        }
        else if (!has && is_true(self.mc_sprint_set))
        {
            self unsetperk("specialty_unlimitedsprint");
            self.mc_sprint_set = undefined;
        }
    }
}

function alcoholic_loop()
{
    self endon("disconnect");
    self endon("mc_class_end");
    for (;;)
    {
        self.player_perk_purchase_limit = 99;
        wait(1);
    }
}

// ---------------------------------------------------------------- Brawler

function brawler_reach()
{
    self endon("disconnect");
    self endon("mc_class_end");
    was = false;
    for (;;)
    {
        wait(0.05);
        pressed = self meleebuttonpressed();
        if (pressed && !was && isalive(self) && !self laststand::player_is_in_laststand() && !is_true(self.hq_placing))
            self thread extended_melee();
        was = pressed;
    }
}

// The stock knife already reaches close zombies. Past that, up to class_brawler_reach units,
// the zombie in front gets the melee hit from script.
function extended_melee()
{
    self endon("disconnect");
    wait(0.15);
    eye = self geteye();
    forward = anglestoforward(self getplayerangles());
    normal = getdvarint("class_melee_normal", 64);
    reach = getdvarint("class_brawler_reach", 120);
    best = undefined;
    best_gap = 0;
    foreach (zombie in getaiteamarray(level.zombie_team))
    {
        if (!isdefined(zombie) || !isalive(zombie))
            continue;
        gap = distance2d(self.origin, zombie.origin);
        if (gap > reach || abs(zombie.origin[2] - self.origin[2]) > 72)
            continue;
        centre = zombie getcentroid();
        if (vectordot(vectornormalize(centre - eye), forward) < 0.7)
            continue;
        if (gap <= normal)
            return;
        if (!sighttracepassed(eye, centre, false, self))
            continue;
        if (!isdefined(best) || gap < best_gap)
        {
            best = zombie;
            best_gap = gap;
        }
    }
    if (isdefined(best))
        best dodamage(150, best getcentroid(), self, self, "none", "MOD_MELEE", 0, self zm_utility::get_player_melee_weapon());
}

// ---------------------------------------------------------------- Medic

// Medic aura, med-kits, and keeping class health and speed in step. 4 times a second.
function support_loop()
{
    level endon("end_game");
    level.mc_medkits = array();
    for (;;)
    {
        wait(0.25);
        players = getplayers();
        medics = array();
        foreach (player in players)
        {
            if (player active_class() == "medic" && isalive(player) && !player laststand::player_is_in_laststand())
                medics[medics.size] = player;
        }

        kits = array();
        foreach (kit in level.mc_medkits)
        {
            if (gettime() < kit.until)
                kits[kits.size] = kit;
            else if (isdefined(kit.ent))
                kit.ent delete();
        }
        level.mc_medkits = kits;

        aura_range = getdvarint("class_medic_aura", 590);
        kit_range = getdvarint("class_medkit_radius", 197);
        foreach (player in players)
        {
            alive = isalive(player) && player.sessionstate == "playing" && !player laststand::player_is_in_laststand();

            inside = false;
            if (alive)
            {
                foreach (kit in kits)
                {
                    if (distance(player.origin, kit.origin) <= kit_range)
                        inside = true;
                }
            }
            if (inside != is_true(player.mc_in_medkit))
            {
                player.mc_in_medkit = inside;
                player medkit_hud(inside);
            }

            // Health and speed bonuses are applied by the headquarters plugin.
            mult = class_stat(player, "health_mult", 1);
            add = class_stat(player, "health_add", 0);
            key = "" + mult + "/" + add;
            if (alive && isdefined(level.hq_class_health) && (!isdefined(player.mc_health_last) || player.mc_health_last != key))
            {
                if (isdefined(player.mc_health_last) || mult != 1 || add != 0)
                {
                    [[level.hq_class_health]](player);
                    if (inside)
                        player.health = player.maxhealth;
                }
                player.mc_health_last = key;
            }
            speed = class_stat(player, "speed_bonus", 0);
            if (alive && isdefined(level.hq_class_speed) && (!isdefined(player.mc_speed_last) || player.mc_speed_last != speed))
            {
                if (isdefined(player.mc_speed_last) || speed != 0)
                    [[level.hq_class_speed]](player);
                player.mc_speed_last = speed;
            }

            // Aura: 15% on top of whatever the player healed since the last check.
            if (!alive)
            {
                player.mc_heal_last = undefined;
                continue;
            }
            near = false;
            foreach (medic in medics)
            {
                if (medic != player && distance(medic.origin, player.origin) <= aura_range)
                    near = true;
            }
            if (near && isdefined(player.mc_heal_last) && player.health > player.mc_heal_last && player.health < player.maxhealth)
            {
                if (!isdefined(player.mc_heal_frac))
                    player.mc_heal_frac = 0;
                owed = (player.health - player.mc_heal_last) * getdvarint("class_medic_heal", 15) / 100.0 + player.mc_heal_frac;
                whole = int(owed);
                player.mc_heal_frac = owed - whole;
                if (whole > 0)
                {
                    health = player.health + whole;
                    if (health > player.maxhealth)
                        health = player.maxhealth;
                    player.health = health;
                }
            }
            player.mc_heal_last = player.health;
        }
    }
}

function medkit_hud(show)
{
    if (!show)
    {
        if (isdefined(self.mc_kit_hud))
            self.mc_kit_hud destroy();
        self.mc_kit_hud = undefined;
        return;
    }
    if (isdefined(self.mc_kit_hud))
        return;
    hud = newclienthudelem(self);
    hud.alignx = "center";
    hud.aligny = "bottom";
    hud.horzalign = "center";
    hud.vertalign = "bottom";
    hud.x = 0;
    hud.y = -110;
    hud.font = "default";
    hud.fontscale = 1.2;
    hud.color = (0.55, 0.95, 0.6);
    hud.hidewheninmenu = true;
    hud settext("MED-KIT  +" + getdvarint("class_medkit_health", 25) + "% health");
    self.mc_kit_hud = hud;
}

function drop_medkit()
{
    trace = bullettrace(self.origin + (0, 0, 30), self.origin - (0, 0, 120), false, self);
    spot = self.origin;
    if (trace["fraction"] < 1)
        spot = trace["position"];

    model = getdvarstring("class_medkit_model");
    if (model == "")
        model = "p7_zm_power_up_carpenter";
    kit = spawnstruct();
    kit.origin = spot;
    kit.until = gettime() + 1000 * getdvarint("class_medkit_time", 120);
    kit.ent = spawn("script_model", spot + (0, 0, 16));
    kit.ent setmodel(model);
    kit.ent thread spin_model();
    level.mc_medkits[level.mc_medkits.size] = kit;
    iprintln(self.name + " dropped a ^2Med-Kit");
    return true;
}

function spin_model()
{
    self endon("death");
    for (;;)
    {
        self rotateyaw(360, 4);
        wait(4);
    }
}

// Medic revives: instant with Quick Revive, otherwise at Quick Revive speed (half of 3s).
function revive_loop()
{
    level endon("end_game");
    for (;;)
    {
        wait(0.05);
        players = getplayers();
        foreach (downed in players)
        {
            if (!isdefined(downed) || !isalive(downed) || !downed laststand::player_is_in_laststand() ||
                !isdefined(downed.revivetrigger) || !is_true(downed.revivetrigger.beingrevived))
            {
                if (isdefined(downed))
                    downed.mc_medic_since = undefined;
                continue;
            }

            medic = undefined;
            foreach (player in players)
            {
                if (player == downed || player active_class() != "medic" || !isalive(player) ||
                    player laststand::player_is_in_laststand() || !player usebuttonpressed())
                    continue;
                if (distance(player.origin, downed.origin) > 128)
                    continue;
                if (!player zm_laststand::is_reviving(downed))
                    continue;
                medic = player;
            }
            if (!isdefined(medic))
            {
                downed.mc_medic_since = undefined;
                continue;
            }
            if (!isdefined(downed.mc_medic_since))
                downed.mc_medic_since = gettime();

            need = getdvarfloat("class_medic_revive_time", 1.5);
            if (medic hasperk("specialty_quickrevive"))
                need = 0.15;
            if (gettime() - downed.mc_medic_since >= need * 1000)
            {
                downed.mc_medic_since = undefined;
                downed zm_laststand::revive_success(medic);
            }
        }
    }
}

// ---------------------------------------------------------------- Abilities

function slot_pressed(slot)
{
    switch (slot)
    {
        case 2: return self actionslottwobuttonpressed();
        case 3: return self actionslotthreebuttonpressed();
        case 4: return self actionslotfourbuttonpressed();
    }
    return self actionslotonebuttonpressed();
}

function ability_list()
{
    return find_class(self active_class()).abilities;
}

function ability_input()
{
    self endon("disconnect");
    self endon("mc_class_end");
    was = false;
    down_at = undefined;
    for (;;)
    {
        wait(0.05);
        pressed = self slot_pressed(getdvarint("class_ability_slot", 1));
        if (isdefined(self.midnight_window_open) || is_true(self.hq_menu_open))
            pressed = false;
        if (pressed && !was)
            down_at = gettime();
        if (pressed && isdefined(down_at) && gettime() - down_at >= 500)
        {
            self cycle_ability();
            down_at = undefined;
        }
        if (!pressed && was && isdefined(down_at))
        {
            self use_ability(self.mc_ability_index);
            down_at = undefined;
        }
        was = pressed;
    }
}

function cycle_ability()
{
    list = self ability_list();
    if (list.size < 2)
        return;
    self.mc_ability_index = (self.mc_ability_index + 1) % list.size;
    self iprintln("Ability: ^5" + list[self.mc_ability_index].name);
}

function ability_by_id(id)
{
    list = self ability_list();
    for (index = 0; index < list.size; index++)
    {
        if (list[index].id == id)
            return index;
    }
    return undefined;
}

function cooldown_left(id)
{
    if (!isdefined(self.mc_cd) || !isdefined(self.mc_cd[id]))
        return 0;
    left = int((self.mc_cd[id] - gettime() + 999) / 1000);
    if (left < 0)
        return 0;
    return left;
}

function use_ability(index)
{
    list = self ability_list();
    if (!isdefined(index) || index < 0 || index >= list.size)
    {
        self iprintln("Your class has no ability like that");
        return;
    }
    entry = list[index];
    if (!is_true(level.mc_locked) || is_true(level.pregame_active))
        return;
    if (!isalive(self) || self laststand::player_is_in_laststand() || self.sessionstate != "playing")
        return;
    if (is_true(self.hq_placing))
        return;
    left = self cooldown_left(entry.id);
    if (left > 0)
    {
        self iprintln(entry.name + " is ready in " + clock(left));
        return;
    }

    if (entry.id == "hqbox")
    {
        self thread use_hqbox();
        return;
    }

    used = false;
    if (entry.id == "medkit")
        used = self drop_medkit();
    else if (entry.id == "maxammo")
        used = self drop_max_ammo();
    else if (entry.id == "protector")
        used = self summon_protector();

    if (used && entry.cooldown > 0)
        self.mc_cd[entry.id] = gettime() + entry.cooldown * 1000;
}

function drop_max_ammo()
{
    forward = anglestoforward((0, self.angles[1], 0));
    spot = self.origin + (forward[0] * 60, forward[1] * 60, 0);
    trace = bullettrace(spot + (0, 0, 40), spot - (0, 0, 120), false, self);
    if (trace["fraction"] < 1)
        spot = trace["position"];
    if (!bullettracepassed(self geteye(), spot + (0, 0, 20), false, self))
        spot = self.origin;
    zm_powerups::specific_powerup_drop("full_ammo", spot);
    iprintln(self.name + " dropped a ^3Max Ammo");
    return true;
}

// Stub until the Civil Protector mod exists. It does not use the cooldown.
function summon_protector()
{
    if (isdefined(level.mc_civil_protector))
        return [[level.mc_civil_protector]](self);
    self iprintln("Civil Protector is not available yet");
    return false;
}

// One temporary HQ box a round. It is gone at the end of the round.
function use_hqbox()
{
    self endon("disconnect");
    if (!isdefined(level.hq_temp_box))
    {
        self iprintln("The HQ plugin is not running");
        return;
    }
    if (isdefined(self.mc_hqbox_round) && isdefined(level.round_number) && self.mc_hqbox_round == level.round_number)
    {
        self iprintln("You already placed an HQ box this round");
        return;
    }
    if (![[level.hq_temp_box]](self))
        return;
    self waittill("hq_temp_box_done", placed);
    if (is_true(placed))
        self.mc_hqbox_round = level.round_number;
}

function clock(seconds)
{
    minutes = int(seconds / 60);
    rest = seconds % 60;
    if (rest < 10)
        return minutes + ":0" + rest;
    return minutes + ":" + rest;
}

// ---------------------------------------------------------------- Points and prices

// Banker: +15% on every award. Stock awards announce themselves with "earned_points"; the
// headquarters plugin's own awards (sentries, point multiplier, shares) with "hq_earned_points".
function income_listener()
{
    level thread income_watch("earned_points");
    level thread income_watch("hq_earned_points");
}

function income_watch(event)
{
    level endon("end_game");
    for (;;)
    {
        level waittill(event, player, points);
        if (!isdefined(player) || !isplayer(player) || !isdefined(points) || points <= 0)
            continue;
        if (player active_class() != "banker" || level.intermission)
            continue;
        if (!isdefined(player.mc_bank_frac))
            player.mc_bank_frac = 0;
        owed = points * getdvarint("class_banker_bonus", 15) / 100.0 + player.mc_bank_frac;
        whole = int(owed);
        player.mc_bank_frac = owed - whole;
        if (whole <= 0)
            continue;
        // Paid straight in, so it does not set off another "earned" event.
        player.score += whole;
        player.pers["score"] = player.score;
        player incrementplayerstat("scoreEarned", whole);
    }
}

function door_mult()
{
    id = self active_class();
    if (id == "olympian")
        return 1 + getdvarint("class_olympian_doors", 15) / 100.0;
    if (id == "banker")
        return 1 - getdvarint("class_banker_doors", 10) / 100.0;
    return 1;
}

// Doors: the stock door code asks level.custom_door_buy_check first, which lets the higher
// Olympian price be refused when it cannot be paid. The difference is charged or refunded
// when the game takes the normal price. Debris has no such check, so for debris the extra
// is only taken if the player has it.
function hook_doors()
{
    wait(1);
    level.mc_prev_door_check = level.custom_door_buy_check;
    level.custom_door_buy_check = &door_check;

    names = array("zombie_door", "zombie_airlock_buy", "zombie_debris");
    foreach (name in names)
    {
        triggers = getentarray(name, "targetname");
        foreach (trigger in triggers)
            trigger thread watch_door_trigger();
    }
}

function door_check(door)
{
    if (isdefined(level.mc_prev_door_check) && !(self [[level.mc_prev_door_check]](door)))
        return false;
    mult = self door_mult();
    if (mult == 1 || !isdefined(door.zombie_cost) || door.zombie_cost <= 0)
        return true;
    need = round_ten(door.zombie_cost * mult);
    if (mult > 1 && self.score < need && !self zm_score::can_player_purchase(need))
    {
        self iprintln("This costs you " + need + " (Olympian)");
        return false;
    }
    self.mc_door_pending = gettime();
    return true;
}

function watch_door_trigger()
{
    self endon("death");
    level endon("end_game");
    for (;;)
    {
        self waittill("trigger", who);
        if (isdefined(who) && isplayer(who) && who door_mult() != 1)
            who.mc_door_pending = gettime();
    }
}

function round_ten(value)
{
    return int((value + 5) / 10) * 10;
}

function spent_listener()
{
    level endon("end_game");
    for (;;)
    {
        level waittill("spent_points", player, points);
        if (!isdefined(player) || !isplayer(player) || !isdefined(points) || points <= 0)
            continue;

        // A door or debris bought just now.
        if (isdefined(player.mc_door_pending) && gettime() - player.mc_door_pending <= 250)
        {
            player.mc_door_pending = undefined;
            change = round_ten(points * player door_mult()) - points;
            if (change > 0)
            {
                if (change > player.score)
                    change = player.score;
                player.score -= change;
                player.pers["score"] = player.score;
                player iprintln("Olympian door tax: -" + change);
            }
            else if (change < 0)
            {
                player.score -= change;
                player.pers["score"] = player.score;
                player iprintln("Banker door discount: +" + (0 - change));
            }
            continue;
        }

        // Alcoholic: a perk machine price paid next to that machine.
        if (player active_class() == "alcoholic" && player bought_perk(points))
        {
            refund = round_ten(points * getdvarint("class_alcoholic_discount", 10) / 100.0);
            player.score += refund;
            player.pers["score"] = player.score;
            player iprintln("Alcoholic discount: +" + refund);
        }
    }
}

function bought_perk(points)
{
    if (!isdefined(level._custom_perks))
        return false;
    machines = getentarray("zombie_vending", "targetname");
    foreach (machine in machines)
    {
        if (!isdefined(machine.script_noteworthy) || distance(machine.origin, self.origin) > 200)
            continue;
        perk = machine.script_noteworthy;
        if (!isdefined(level._custom_perks[perk]) || !isdefined(level._custom_perks[perk].cost))
            continue;
        cost = level._custom_perks[perk].cost;
        if (!isint(cost) && !isfloat(cost))
            cost = [[cost]]();
        if (isdefined(cost) && int(cost) == points)
            return true;
    }
    return false;
}

// ---------------------------------------------------------------- Chat

function chat_listener()
{
    self endon("disconnect");
    level endon("end_game");
    for (;;)
    {
        self waittill("say", message);
        if (!isdefined(message))
            continue;
        words = strtok(tolower(message), " ");
        if (!isdefined(words) || words.size == 0)
            continue;
        command = words[0];

        if (command == "!classes" || (command == "!class" && words.size == 1))
            self list_classes();
        else if (command == "!class")
        {
            name = words[1];
            for (index = 2; index < words.size; index++)
                name += " " + words[index];
            id = match_class(name);
            if (!isdefined(id))
                self iprintln("No class called " + name + ". Type !classes");
            else if (!lobby_open() && !is_true(level.mc_locked))
                self iprintln("Pick a class in the pre-game lobby");
            else
                self try_pick(id, false);
        }
        else if (command == "!ability" || command == "!a")
        {
            if (words.size > 1)
                self use_ability(int(words[1]) - 1);
            else
                self use_ability(self.mc_ability_index);
        }
        else if (command == "!medkit")
            self use_ability(self ability_by_id("medkit"));
        else if (command == "!hqbox")
            self use_ability(self ability_by_id("hqbox"));
        else if (command == "!maxammo")
            self use_ability(self ability_by_id("maxammo"));
        else if (command == "!protector")
            self use_ability(self ability_by_id("protector"));
    }
}

function list_classes()
{
    self iprintln("Your class: ^5" + find_class(self picked()).name);
    text = "";
    foreach (entry in level.mc_classes)
    {
        if (entry.id == "none")
            continue;
        other = holder(entry.id);
        mark = "";
        if (isdefined(other))
            mark = "*";
        if (text != "")
            text += ", ";
        text += entry.id + mark;
    }
    self iprintln(text + "   (* taken)");
}

// ---------------------------------------------------------------- Lobby panel

// The pregame lobby window shows the classes (level.mc_class_name). Melee picks the next
// free class. The old side panel (create_lobby_hud) is no longer drawn.
function lobby_loop()
{
    level endon("end_game");
    for (;;)
    {
        wait(0.05);
        if (!lobby_open())
            continue;
        foreach (player in getplayers())
        {
            if (!isdefined(player.pregame_hud))
            {
                player destroy_lobby_hud();
                continue;
            }
            melee = player meleebuttonpressed();
            if (!isdefined(player.mc_previous_melee))
                player.mc_previous_melee = melee;
            if (melee && !player.mc_previous_melee)
                player cycle_class();
            player.mc_previous_melee = melee;
        }
    }
}

function create_lobby_hud()
{
    accent = (0.43, 0.80, 1);
    hud = spawnstruct();
    x = 158;
    hud.rows = array();
    hud.states = array();
    y = 74;
    for (index = 0; index < level.mc_classes.size; index++)
    {
        hud.rows[index] = self hud_text(x + 10, y, 0.95, (1, 1, 1));
        hud.rows[index] settext(level.mc_classes[index].name);
        hud.states[index] = self hud_text(x + 118, y, 0.85, (0.7, 0.79, 0.89));
        y += 16;
    }
    y += 8;
    hud.desc_title = self hud_text(x + 10, y, 1.0, accent);
    y += 17;
    hud.desc = array();
    for (index = 0; index < 6; index++)
    {
        hud.desc[index] = self hud_text(x + 10, y, 0.85, (0.86, 0.9, 0.95));
        y += 14;
    }
    y += 6;
    hud.footer = self hud_text(x + 10, y, 0.85, (0.95, 0.75, 0.35));
    hud.footer settext("Melee  /  Next class     !class <name>");
    y += 22;
    hud.background = self hud_bar(x, 44, 222, y - 44, (0.035, 0.052, 0.086), 0.94, 10);
    hud.border = self hud_bar(x, 44, 222, 2, accent, 1, 11);
    hud.title = self hud_text(x + 10, 52, 1.2, accent);
    hud.title settext("CLASS");
    self.mc_lobby_hud = hud;
}

function update_lobby_hud()
{
    hud = self.mc_lobby_hud;
    mine = self picked();
    for (index = 0; index < level.mc_classes.size; index++)
    {
        entry = level.mc_classes[index];
        other = holder(entry.id);
        state = "";
        color = (1, 1, 1);
        if (entry.id == mine)
        {
            state = "YOU";
            color = (0.55, 0.91, 0.64);
        }
        else if (isdefined(other))
        {
            state = clean(other.name, 14);
            color = (0.55, 0.55, 0.6);
        }
        set_if_changed(hud.states[index], state);
        hud.states[index].color = color;
        hud.rows[index].color = color;
    }
    entry = find_class(mine);
    set_if_changed(hud.desc_title, entry.name);
    for (index = 0; index < hud.desc.size; index++)
    {
        line = "";
        if (index < entry.desc.size)
            line = entry.desc[index];
        set_if_changed(hud.desc[index], line);
    }
}

function destroy_lobby_hud()
{
    if (!isdefined(self.mc_lobby_hud))
        return;
    hud = self.mc_lobby_hud;
    self.mc_lobby_hud = undefined;
    foreach (elem in hud.rows)
        elem destroy();
    foreach (elem in hud.states)
        elem destroy();
    foreach (elem in hud.desc)
        elem destroy();
    hud.desc_title destroy();
    hud.footer destroy();
    hud.title destroy();
    hud.border destroy();
    hud.background destroy();
}

// ---------------------------------------------------------------- Late join picker
// A player who joins after the lobby gets a class window on their first spawn. They are
// held in place and zombies ignore them while it is open. Melee: next free class,
// F: take it, Fire: no class. It closes by itself after class_late_time seconds (30).

function free_for(id)
{
    other = holder(id);
    return !isdefined(other) || other == self;
}

function late_picker()
{
    self endon("disconnect");
    wait(1.5);
    // A spawn straight into spectating does not count as the offer.
    if (!isalive(self) || self.sessionstate != "playing" || self picked() != "none" || is_true(level.pregame_active))
        return;
    if (is_true(self.mc_late_offered) || is_true(self.rogue_picking))
        return;
    self.mc_late_offered = true;
    logprint("CLASS_PICKER open player=" + self.name + "\n");

    self.mc_picking = true;
    self freezecontrols(true);
    self.ignoreme = true;
    hud = self create_picker_hud();

    cursor = 1;
    if (!self free_for(level.mc_classes[cursor].id))
        cursor = self next_free(cursor);
    previous_melee = true;
    previous_use = true;
    previous_attack = true;
    // Presses only count once every button has been let go after the window opened, and
    // not in the first 1.5s: players coming back from spectating are often still clicking
    // Fire to switch view, which used to take "no class" straight away.
    armed = false;
    opened = gettime();
    deadline = gettime() + 1000 * getdvarint("class_late_time", 30);
    chosen = undefined;
    reason = "timeout";
    while (gettime() < deadline && isalive(self) && self picked() == "none")
    {
        if (!self free_for(level.mc_classes[cursor].id))
            cursor = self next_free(cursor);
        melee = self meleebuttonpressed();
        use = self usebuttonpressed();
        attack = self attackbuttonpressed();
        if (!armed)
        {
            if (!melee && !use && !attack && gettime() - opened >= 1500)
                armed = true;
            melee = true;
            use = true;
            attack = true;
        }
        if (melee && !previous_melee)
            cursor = self next_free(cursor);
        if (use && !previous_use)
        {
            chosen = level.mc_classes[cursor].id;
            reason = "use";
            break;
        }
        if (attack && !previous_attack)
        {
            reason = "fire";
            break;
        }
        previous_melee = melee;
        previous_use = use;
        previous_attack = attack;
        self update_picker_hud(hud, cursor, int((deadline - gettime() + 999) / 1000));
        wait(0.05);
    }

    foreach (elem in hud)
        elem destroy();
    // Keep the closing press from buying or shooting anything.
    while (self usebuttonpressed() || self attackbuttonpressed())
        wait(0.05);
    self freezecontrols(false);
    self.ignoreme = false;
    self.mc_picking = undefined;

    if (isdefined(chosen))
        logprint("CLASS_PICKER close player=" + self.name + " reason=" + reason + " class=" + chosen + "\n");
    else
        logprint("CLASS_PICKER close player=" + self.name + " reason=" + reason + "\n");
    if (isdefined(chosen) && chosen != "none")
        self try_pick(chosen, false);
    else if (self picked() == "none")
        self iprintln("No class. You can still pick one with ^3!class <name>");
}

// The next class after this one that nobody else has. No class is always free.
function next_free(cursor)
{
    count = level.mc_classes.size;
    for (step = 1; step <= count; step++)
    {
        index = (cursor + step) % count;
        if (self free_for(level.mc_classes[index].id))
            return index;
    }
    return 0;
}

function create_picker_hud()
{
    accent = (0.43, 0.80, 1);
    hud = spawnstruct();
    hud.background = self hud_bar(-190, 44, 380, 300, (0.035, 0.052, 0.086), 0.94, 10);
    hud.border = self hud_bar(-190, 44, 380, 2, accent, 1, 11);
    hud.title = self hud_text(-178, 52, 1.35, accent);
    hud.title settext("CHOOSE A CLASS");
    hud.timer = self hud_text(90, 57, 0.96, accent);
    hud.timer settext("Closes in");
    hud.clock = self hud_text(150, 57, 0.96, (1, 1, 1));
    hud.clock settimer(getdvarint("class_late_time", 30));
    hud.list = self hud_text(-175, 82, 1.05, (1, 1, 1));
    hud.desc = self hud_text(-20, 82, 0.96, (0.86, 0.9, 0.95));
    hud.hint = self hud_text(0, 300, 0.96, (0.74, 0.82, 0.91));
    hud.hint.alignx = "center";
    hud.hint settext("Melee to change class (one person each to a class)\nPress F to take it  |  Fire for no class");
    return array(hud.background, hud.border, hud.title, hud.timer, hud.list, hud.desc, hud.hint, hud.clock);
}

// Elements: 0 background, 1 border, 2 title, 3 timer, 4 list, 5 description, 6 hint.
function update_picker_hud(hud, cursor, seconds)
{
    list = "";
    for (index = 0; index < level.mc_classes.size; index++)
    {
        entry = level.mc_classes[index];
        if (index > 0)
            list += "\n";
        if (index == cursor)
            list += "^3> " + entry.name;
        else if (!self free_for(entry.id))
            list += "^8" + entry.name + " (taken)";
        else
            list += "^7" + entry.name;
    }
    set_if_changed(hud[4], list);

    entry = level.mc_classes[cursor];
    desc = "^5" + entry.name + "^7";
    foreach (line in entry.desc)
        desc += "\n" + no_percent(line);
    set_if_changed(hud[5], desc);

}

// ---------------------------------------------------------------- In-game HUD

// Class name and ability state, at the left edge.
function class_hud()
{
    self endon("disconnect");
    self notify("mc_hud_restart");
    self endon("mc_hud_restart");
    self wait_loaded();
    if (isdefined(self.mc_hud_name))
    {
        self.mc_hud_name destroy();
        self.mc_hud_ability destroy();
        self.mc_hud_clock destroy();
    }
    // Cooldowns are a game clock, not new text each second: every new HUD text goes to all
    // players as a must-arrive message, and players still loading fell out of sync.
    y = getdvarint("class_hud_y", 40);
    self.mc_hud_name = self hud_side(y, 1.1, (0.43, 0.80, 1));
    self.mc_hud_ability = self hud_side(y + 15, 0.96, (0.9, 0.9, 0.9));
    self.mc_hud_clock = self hud_side(y + 30, 0.96, (1, 0.85, 0.4));
    self.mc_hud_clock.alpha = 0;
    clock_end = undefined;
    set_if_changed(self.mc_hud_name, find_class(self active_class()).name);
    for (;;)
    {
        list = self ability_list();
        text = "";
        if (list.size > 0)
        {
            entry = list[self.mc_ability_index];
            left = self cooldown_left(entry.id);
            if (entry.id == "hqbox" && isdefined(self.mc_hqbox_round) && isdefined(level.round_number) && self.mc_hqbox_round == level.round_number)
                state = "^1next round";
            else if (left > 0)
                state = "^3cooling down";
            else
                state = "^2ready";
            end = undefined;
            if (left > 0)
                end = self.mc_cd[entry.id];
            if (!isdefined(end))
            {
                self.mc_hud_clock.alpha = 0;
                clock_end = undefined;
            }
            else if (!isdefined(clock_end) || clock_end != end)
            {
                clock_end = end;
                self.mc_hud_clock settimer(left);
                self.mc_hud_clock.alpha = 1;
            }
            text = entry.name + "  " + state;
            if (list.size > 1)
                text = "< " + text + " ^7>";
        }
        set_if_changed(self.mc_hud_ability, text);
        wait(0.25);
    }
}

function hud_side(y, scale, color)
{
    elem = newclienthudelem(self);
    elem.alignx = "left";
    elem.aligny = "top";
    elem.horzalign = "left";
    elem.vertalign = "middle";
    elem.x = 8;
    elem.y = y;
    elem.color = color;
    elem.alpha = 1;
    elem.font = "default";
    elem.fontscale = scale;
    elem.hidewheninmenu = true;
    return elem;
}

// ---------------------------------------------------------------- Helpers

// HUD text cannot show a percent sign, so "15%" is written "15 pct".
function no_percent(text)
{
    out = "";
    for (index = 0; index < text.size; index++)
    {
        if (text[index] == "%")
            out += " pct";
        else
            out += text[index];
    }
    return out;
}

function set_if_changed(elem, text)
{
    if (isdefined(elem.mc_text) && elem.mc_text == text)
        return;
    elem.mc_text = text;
    elem settext(text);
}

function clean(text, most)
{
    text = "" + text;
    out = "";
    for (index = 0; index < text.size && out.size < most; index++)
    {
        if (text[index] == "^")
        {
            index++;
            continue;
        }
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
    elem.x = x;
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
