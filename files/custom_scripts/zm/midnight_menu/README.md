# Midnight Menu

Zombies admin menu with a map list and map vote, for BOIII.

## Install

Copy `init.gsc` and `map_vote.gsc` to `custom/scripts/midnight_menu/` and restart. Requires the permissions plugin.

Optional mouse menu: copy `client/lp_midnight/` to `<BO3>/boiii/ui_scripts/` and restart the game.

## Custom maps

Every `usermaps/zm_*` folder that holds `zone/<folder name>.ff` is added to the map list and vote by itself. The name shown is the `Title` in its `workshop.json` or `workshop.json.bak`.

The server's start script renames `workshop.json` to `workshop.json.bak` on every boot, because BOIII under Wine crashes (`c0000409`) on its Workshop check. Without that file, joining players may not be offered the Workshop download.

Scripts can only read under `boiii/scriptdata`, so `usermaps` has to be linked there:

- Server: the current `start-bo3-zombies.sh` does this at boot.
- Your own game (Windows): `mklink /J "<BO3>\boiii\scriptdata\usermaps" "<BO3>\usermaps"`
- Official maps are found the same way: the server links `custom/zone` to `boiii/scriptdata/zonefiles`, and a map is listed when `zonefiles/<map>.ff` exists. Your own game (Windows): `mklink /J "<BO3>\boiii\scriptdata\zonefiles" "<BO3>\zone"`

## Use

Press **F9** to open (needs the client scripts installed). The **Permissions** button in the menu opens the permissions menu. Players without the client scripts can type `!admin` in chat. Aim + Melee is off by default; turn it on with `set midnight_menu_open_melee 1`.

- Mouse menu: pick a category on the left, then click a feature. Click **Map settings** or **Cheat Menu** to fold or unfold its categories. **Melee** or **Close** exits. You are frozen and cannot be hurt while it is open.
- HUD menu (clients without the script, after a short delay): **Melee** moves, **Use** selects, **Aim + Melee** goes back or closes.

## Permissions

You only see the items you have permission for. `midnight.*` grants everything.

| Permission | Allows |
| --- | --- |
| `midnight.menu` | Open the menu (needed for everything else) |
| `midnight.points` | Give yourself points |
| `midnight.recovery` | Restore your health, ammo and grenades |
| `midnight.perks` | Give yourself perks |
| `midnight.armory` | Weapons and Pack-a-Punch |
| `midnight.powerups` | Drop power-ups |
| `midnight.rounds` | Advance or jump rounds |
| `midnight.practice` | God mode and practice settings |
| `hq.place` | HQ Settings (needs the headquarters plugin) |
| `midnight.hud` | Live round HUD |
| `midnight.squad` | Squad points, support and revives |
| `midnight.players` | View, revive, resurrect, heal and resupply a player |
| `midnight.players.give` | Give a player points and perks |
| `midnight.players.kick` | Kick players (holders cannot be kicked from this menu) |
| `midnight.map.change` | Change or restart the map |
| `midnight.map.vote` | Start a map vote |

## Settings (server cfg)

| Setting | Default | Effect |
| --- | --- | --- |
| `plugin_midnight_menu` | on | `0` turns the plugin off |
| `midnight_map_vote_maps` | `zm_zod` | Official maps always offered for change and vote. Official maps whose `.ff` is in `custom/zone/` are found by themselves, so this is only needed if that link is missing. A vote needs two maps in total |
| `midnight_map_vote_usermaps` | `1` | `0` stops adding the maps found in `usermaps/` |
| `midnight_map_vote_enabled` | `1` | `0` disables voting |
| `midnight_map_vote_startup` | `0` | `1` runs a vote before round one (untested on BOIII) |
| `midnight_map_vote_end` | `1` | `0` turns off the vote shown when a match ends. Every detected map is offered; no votes or a tie stays on the current map |
| `midnight_map_vote_end_seconds` | `30` | How long the end of match vote stays open (minimum 5). The game over time is raised to fit it automatically |
| `midnight_map_hop` | `1` | `0` turns off the stop on a stock map when changing from one custom map to another (that switch leaves the client with no HUD or crashes it) |
| `midnight_map_hop_map` | `zm_zod` | The stock map used as that stop |
| `midnight_map_hop_replay` | `zm_verrukt_remastered zm_evkla_vk` | Maps that must go through the stop map even to play themselves again (space separated) |
| `midnight_map_hop_delay` | `0` | Extra seconds to wait on the stock map before moving on. By default it leaves as soon as the server has the map up |
| `midnight_map_hop_wait_player` | `0` | `1` waits until a player is in on the stock map before moving on |
| `midnight_map_hop_fast` | `1` | Leaves the stock map at once, skipping the game over screen (about 20 seconds). `0` uses the normal end of match |
| `midnight_menu_mouse` | `1` | `0` always uses the HUD menu |
| `midnight_menu_keyboard` | `0` | `1` adds arrow and Enter control; run `config/midnight_admin_keyboard.cfg` on the client |
| `midnight_menu_open_melee` | `0` | `1` also opens the menu with Aim + Melee (F9 always works) |
| `midnight_late_join` | `1` | `0` turns off the late join fix: whoever joins during round 1 waits, then is put into the game at round 2 on every map |
