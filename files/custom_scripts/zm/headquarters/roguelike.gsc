#using scripts/shared/laststand_shared;
#using scripts/zm/_zm_utility;

#namespace hq_roguelike;

// Roguelike game mode (picked in the pregame lobby's mode vote). At the end of every round the
// next round waits while each player picks one of 3 random items from one pool: HQ upgrades,
// perks (custom and the map's own) and ordnance. Picks are free. The pool itself lives in
// init.gsc (rogue_pool / rogue_grant).
//
// Controls: Fire next, Aim back, Use (F) take, or type !1 / !2 / !3.
// Settings:
//   set rogue_pick_time 30    seconds to pick before the highlighted card is taken
//   set rogue_choices 3       cards offered
//   set rogue_pick_delay 1    seconds between the last zombie dying and the picks opening
function autoexec __init__()
{
    if (getdvarstring("plugin_headquarters") == "0")
        return;
    level thread start();
}

function start()
{
    level endon("end_game");
    if (!isdefined(level.midnight_game_mode))
        level waittill("midnight_game_mode");
    if (level.midnight_game_mode != "roguelike")
        return;

    // The game runs this right after each round ends and waits for it.
    level.rogue_previous_round_end = level.round_end_custom_logic;
    level.round_end_custom_logic = &round_end;
    logprint("ROGUELIKE on map=" + getdvarstring("mapname") + "\n");
}

function round_end()
{
    if (isdefined(level.rogue_previous_round_end))
        [[level.rogue_previous_round_end]]();
    if (!isdefined(level.hq_rogue_pool) || !isdefined(level.hq_rogue_grant))
        return;
    // A short pause after the last zombie dies before the picks open (rogue_pick_delay, 1s).
    delay = getdvarfloat("rogue_pick_delay", 1);
    if (delay > 0)
        wait(delay);
    run_picks();
}

function run_picks()
{
    pick_time = getdvarint("rogue_pick_time", 30);
    if (pick_time < 5)
        pick_time = 5;

    most = 1;
    pickers = array();
    foreach (player in getplayers())
    {
        if (isdefined(player.pers["isBot"]) && player.pers["isBot"])
            continue;
        if (!isdefined(player.rogue_pending))
            player.rogue_pending = 0;
        // Down or dead at the round end: the pick waits for the next one.
        if (!isalive(player) || player.sessionstate != "playing" || player laststand::player_is_in_laststand())
        {
            player.rogue_pending++;
            player iprintln("You missed this round's pick: you get it next round");
            continue;
        }
        count = 1 + player.rogue_pending;
        player.rogue_pending = 0;
        if (count > most)
            most = count;
        player.rogue_count = count;
        pickers[pickers.size] = player;
    }
    if (pickers.size == 0)
        return;

    // The deadline is set before any window opens. It used to be set after, so from round 2
    // on each window saw the previous round's (past) deadline and took a card at once.
    level.rogue_deadline = gettime() + 1000 * pick_time * most;
    foreach (player in pickers)
    {
        player.rogue_picking = true;
        player thread offer_picks(player.rogue_count);
    }
    while (gettime() < level.rogue_deadline + 500)
    {
        waiting = false;
        foreach (player in pickers)
        {
            if (isdefined(player) && isdefined(player.rogue_picking))
                waiting = true;
        }
        if (!waiting)
            break;
        wait(0.05);
    }
}

function offer_picks(count)
{
    self endon("disconnect");

    self freezecontrols(true);
    self zm_utility::increment_ignoreme();
    for (number = 1; number <= count; number++)
    {
        offers = self roll_offers();
        if (offers.size == 0)
        {
            self iprintln("You already have everything on offer");
            break;
        }
        choice = self choose(offers, number, count);
        self [[level.hq_rogue_grant]](offers[choice]);
        wait(0.25);
    }
    self freezecontrols(false);
    self zm_utility::decrement_ignoreme();
    self.rogue_picking = undefined;
}

function roll_offers()
{
    pool = self [[level.hq_rogue_pool]]();
    wanted = getdvarint("rogue_choices", 3);
    if (wanted < 1)
        wanted = 1;
    if (wanted > 4)
        wanted = 4;
    offers = array();
    while (offers.size < wanted && pool.size > 0)
    {
        index = randomint(pool.size);
        offers[offers.size] = pool[index];
        rest = array();
        for (other = 0; other < pool.size; other++)
        {
            if (other != index)
                rest[rest.size] = pool[other];
        }
        pool = rest;
    }
    return offers;
}

// Returns the index taken. At the deadline the highlighted card is taken.
function choose(offers, number, count)
{
    self endon("disconnect");

    hud = self create_hud(offers, number, count);
    self.rogue_chat_pick = undefined;
    self thread chat_listener(offers.size);
    cursor = 0;
    previous_attack = self attackbuttonpressed();
    previous_ads = self adsbuttonpressed();
    previous_use = self usebuttonpressed();
    chosen = undefined;

    while (!isdefined(chosen))
    {
        attack = self attackbuttonpressed();
        ads = self adsbuttonpressed();
        use = self usebuttonpressed();
        if (isdefined(self.rogue_chat_pick))
            chosen = self.rogue_chat_pick;
        else if (use && !previous_use)
            chosen = cursor;
        else if (attack && !previous_attack)
            cursor = (cursor + 1) % offers.size;
        else if (ads && !previous_ads)
            cursor = (cursor + offers.size - 1) % offers.size;
        previous_attack = attack;
        previous_ads = ads;
        previous_use = use;

        if (!isdefined(chosen) && gettime() >= level.rogue_deadline)
        {
            chosen = cursor;
            self iprintln("Time is up: took " + offers[cursor].title);
        }
        self update_hud(hud, cursor);
        wait(0.05);
    }
    self notify("rogue_pick_done");
    self destroy_hud(hud);
    logprint("ROGUELIKE pick player=" + self.name + " item=" + offers[chosen].kind + ":" + offers[chosen].title + "\n");
    return chosen;
}

function chat_listener(size)
{
    self endon("disconnect");
    self endon("rogue_pick_done");
    for (;;)
    {
        self waittill("say", message);
        if (!isdefined(message))
            continue;
        for (index = 0; index < size; index++)
        {
            if (message == "!" + (index + 1))
                self.rogue_chat_pick = index;
        }
    }
}

// ---------------------------------------------------------------- HUD

// HUD text drops % and ' (and mangles what follows), and font sizes under about 0.9 draw
// huge on some maps, so text is cleaned and every size stays at 0.96 or more.
function hud_safe(text)
{
    text = "" + text;
    out = "";
    for (index = 0; index < text.size; index++)
    {
        letter = text[index];
        if (letter == "%")
            out += " pct";
        else if (letter == "'" || letter == "^" || letter == "&")
            continue;
        else
            out += letter;
    }
    return out;
}

function group_color(group)
{
    if (group == "PERK")
        return (0.55, 0.91, 0.64);
    if (group == "ORDNANCE")
        return (0.98, 0.70, 0.35);
    return (0.43, 0.80, 1);
}

function create_hud(offers, number, count)
{
    accent = (0.43, 0.80, 1);
    hud = spawnstruct();
    card_height = 58;
    top = 100;
    bottom = top + offers.size * (card_height + 6);
    hud.parts = array();
    hud.background = self hud_bar(-160, 44, 320, bottom - 44 + 40, (0.035, 0.052, 0.086), 0.94, 10);
    hud.border = self hud_bar(-160, 44, 320, 2, accent, 1, 11);
    hud.title = self hud_text(-148, 52, 1.35, accent);
    hud.title settext("ROUND " + level.round_number + " COMPLETE");
    hud.subtitle = self hud_text(-148, 73, 0.96, (0.70, 0.79, 0.89));
    subtitle = "CHOOSE ONE";
    if (count > 1)
        subtitle += "  /  PICK " + number + " OF " + count;
    hud.subtitle settext(subtitle);
    hud.timer = self hud_text(100, 73, 0.96, accent);

    hud.cards = array();
    for (index = 0; index < offers.size; index++)
    {
        y = top + index * (card_height + 6);
        card = spawnstruct();
        card.y = y;
        card.box = self hud_bar(-150, y, 300, card_height, (0.07, 0.10, 0.16), 0.96, 11);
        card.group = self hud_text(-140, y + 4, 0.96, group_color(offers[index].group));
        card.group settext((index + 1) + "  /  " + offers[index].group);
        card.name = self hud_text(-140, y + 17, 1.15, (1, 1, 1));
        card.name settext(hud_safe(offers[index].title));
        card.desc = self hud_text(-140, y + 38, 0.96, (0.70, 0.79, 0.89));
        card.desc settext(hud_safe(offers[index].desc));
        hud.cards[index] = card;
    }
    hud.highlight = self hud_bar(-152, top - 2, 2, card_height + 4, accent, 1, 12);
    hud.footer = self hud_text(-148, bottom + 6, 0.96, (0.74, 0.82, 0.91));
    hud.footer settext("Fire / Aim  Browse     F  Take     or  !1  !2  !3");
    hud.last_seconds = -1;
    hud.last_cursor = -1;
    return hud;
}

function update_hud(hud, cursor)
{
    seconds = int((level.rogue_deadline - gettime() + 999) / 1000);
    if (seconds < 0)
        seconds = 0;
    if (seconds != hud.last_seconds)
    {
        // A clock instead of new text each second: every new HUD text is sent to all
        // players as a must-arrive message, and players still loading fell out of sync.
        if (seconds > 0)
            hud.timer settimer(seconds);
        else
            hud.timer settext("0:00");
        hud.last_seconds = seconds;
    }
    if (cursor != hud.last_cursor)
    {
        hud.last_cursor = cursor;
        hud.highlight.y = hud.cards[cursor].y - 2;
        for (index = 0; index < hud.cards.size; index++)
        {
            if (index == cursor)
                hud.cards[index].box.color = (0.13, 0.28, 0.43);
            else
                hud.cards[index].box.color = (0.07, 0.10, 0.16);
        }
    }
}

function destroy_hud(hud)
{
    foreach (card in hud.cards)
    {
        card.box destroy();
        card.group destroy();
        card.name destroy();
        card.desc destroy();
    }
    hud.highlight destroy();
    hud.footer destroy();
    hud.timer destroy();
    hud.subtitle destroy();
    hud.title destroy();
    hud.border destroy();
    hud.background destroy();
}

function hud_text(x, y, scale, color)
{
    elem = self hud_element(x, y, color, 1, 13);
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
