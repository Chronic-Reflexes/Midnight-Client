-- Mouse version of the Midnight Menu for the BO3 client (BOIII).
-- Install: <game>\boiii\ui_scripts\lp_midnight\__init__.lua
-- Same approach as the permissions mouse menu: the server prints ^0MM| packets,
-- this script draws them and sends clicks back with Engine.SendMenuResponse.
-- It only draws. The server decides what is listed and checks every click.

if LUI == nil or LUI.createMenu == nil then
	return
end

-- Layout, in the 1280x720 UI space. Change these to restyle.
local WIN = { left = 200, right = 1080, top = 90, bottom = 630 }
local RAIL_WIDTH = 230
local ROW_HEIGHT = 32
local ROW_STEP = 36
local ROWS_PER_COLUMN = 11
local PLUS_DROP = -2
local PLUS_WIDTH = 13
local ARROW_GAP = 24
local ARROW_WIDTH = 12

local COLOR = {
	window = { 0.04, 0.045, 0.07 },
	rail = { 0.07, 0.075, 0.1 },
	button = { 0.14, 0.15, 0.2 },
	group = { 0.1, 0.11, 0.15 },
	row = { 0.16, 0.17, 0.22 },
	selected = { 0.13, 0.28, 0.43 },
	on = { 0.12, 0.4, 0.24 },
	close = { 0.45, 0.16, 0.16 },
	accent = { 0.43, 0.8, 1 },
	text = { 0.93, 0.94, 0.96 },
	muted = { 0.6, 0.66, 0.72 }
}

local current = nil
-- Folded left column headers. Kept while the menu is closed and reopened.
local collapsed = {}
local packet = { gen = nil, parts = {} }
-- Every window this script made that may still be on screen. Closing goes through all of
-- them, so a window is never left behind once `current` is cleared (ESC could do that).
local windows = {}
-- Poll ticks (150 ms each) since the server last said its window is open (PT| lines),
-- since this game last closed its window, and since the mouse was last taken back.
local quiet_ticks = 0
local closed_ticks = 1000
local mouse_ticks = 0
-- Automatic replies to server lines are limited too: the same line can be drawn again and
-- again while a solo game is paused, and nothing reads the replies then.
local AUTO_REPLY_MAX = 10
local close_replies = 0
local vote_replies = 0

local function split(text, sep)
	local out = {}
	local start = 1

	while true do
		local at = string.find(text, sep, start, true)

		if at == nil then
			out[#out + 1] = string.sub(text, start)
			return out
		end

		out[#out + 1] = string.sub(text, start, at - 1)
		start = at + 1
	end
end

local function dvar_on(name)
	if Engine.DvarBool ~= nil then
		local ok, value = pcall(Engine.DvarBool, nil, name)

		if ok and (value == true or value == 1) then
			return true
		end
	end

	if Engine.DvarInt ~= nil then
		local ok, value = pcall(Engine.DvarInt, nil, name)

		if ok and type(value) == "number" and value ~= 0 then
			return true
		end
	end

	if Engine.DvarString ~= nil then
		local ok, value = pcall(Engine.DvarString, nil, name)

		if ok and (value == "1" or value == "true") then
			return true
		end
	end

	return false
end

local function bit_set(bit)
	if bit == nil or Engine.IsVisibilityBitSet == nil then
		return false
	end

	local ok, value = pcall(Engine.IsVisibilityBitSet, 0, bit)

	return ok and (value == true or value == 1)
end

-- Solo pause freezes the listen server, so it stops draining client commands.
-- The 150 ms poll keeps running and would fill the command buffer until the
-- game drops with a client command overflow.
local function game_paused()
	if dvar_on("cl_paused") or dvar_on("sv_paused") then
		return true
	end

	-- Fallback when the pause dvars cannot be read: the pause menu is fullscreen.
	-- Skip this while our own window is up, because that window also takes the UI.
	if current == nil and Enum ~= nil and Enum.UIVisibilityBit ~= nil
		and bit_set(Enum.UIVisibilityBit.BIT_HIDE_FOR_FULLSCREEN_MENU) then
		return true
	end

	return false
end

local function send(menu, token)
	if Engine.SendMenuResponse == nil or game_paused() then
		return
	end

	local controller = menu.mmController or 0

	if not pcall(Engine.SendMenuResponse, controller, "FullScreenBlack", "mm:" .. token) then
		pcall(Engine.SendMenuResponse, menu, "FullScreenBlack", "mm:" .. token)
	end
end

local function set_mouse(controller, on)
	-- Do not take the mouse away from the permissions menu if it is up.
	if not on and type(_G) == "table" and _G.lpPermissionsMenu ~= nil then
		return
	end

	if Engine.SetUIActive ~= nil then
		pcall(Engine.SetUIActive, controller, on)
	end

	if LUI.roots ~= nil then
		for _, root in pairs({ LUI.roots.UIRoot0, LUI.roots.UIRootFull }) do
			if root.setHandleMouse ~= nil then
				pcall(root.setHandleMouse, root, on)
			end

			if root.setHandleMouseButton ~= nil then
				pcall(root.setHandleMouseButton, root, on)
			end

			if root.setHandleMouseMove ~= nil then
				pcall(root.setHandleMouseMove, root, on)
			end
		end
	end

	if Engine.SetMouseCursor ~= nil then
		pcall(Engine.SetMouseCursor, controller, on)
	end

	if Engine.LockInput ~= nil then
		pcall(Engine.LockInput, controller, on)
	end
end

local function mouse_off(element)
	if element.setHandleMouse ~= nil then
		pcall(element.setHandleMouse, element, false)
	end

	element.m_focusable = false
end

-- Hides a window and stops it taking clicks before closing it, so even if close() does not
-- take it off the screen (the pause menu opening at the same moment) nothing is left usable.
local function kill_window(menu)
	if menu == nil or menu.mmDead then
		return
	end

	menu.mmDead = true

	for _, element in ipairs(menu.mmAll or {}) do
		mouse_off(element)
	end

	mouse_off(menu)
	pcall(function()
		menu:setAlpha(0)
	end)

	if menu.close ~= nil then
		pcall(function()
			menu:close()
		end)
	end
end

local function close_local()
	local menu = current
	local controller = 0

	if menu ~= nil then
		controller = menu.mmController or 0
	end

	current = nil
	closed_ticks = 0

	for i = #windows, 1, -1 do
		kill_window(windows[i])
		windows[i] = nil
	end

	kill_window(menu)
	set_mouse(controller, false)
end

-- For when there is no window to send from.
local function send_raw(token)
	if Engine.SendMenuResponse ~= nil and not game_paused() then
		pcall(Engine.SendMenuResponse, 0, "FullScreenBlack", "mm:" .. token)
	end
end

local function add(menu, element, keep)
	menu:addElement(element)
	menu.mmAll[#menu.mmAll + 1] = element

	if not keep then
		menu.mmDynamic[#menu.mmDynamic + 1] = element
	end
end

local function make_box(menu, x, y, w, h, color, alpha, keep)
	local box = LUI.UIImage.new()

	box:setLeftRight(true, false, x, x + w)
	box:setTopBottom(true, false, y, y + h)
	box:setRGB(color[1], color[2], color[3])
	box:setAlpha(alpha or 1)
	mouse_off(box)
	add(menu, box, keep)
end

-- Some maps ship their own font, which draws wider than the normal one, so text is drawn
-- smaller there. Add a map name below, or change the number.
local SMALL_TEXT_MAPS = { zm_supermario64 = 0.8 }

local function current_map_name()
	local tries = {
		function() return Engine.GetCurrentMap() end,
		function() return Dvar.ui_mapname:get() end,
		function() return Dvar.mapname:get() end,
		function() return Engine.DvarString(nil, "mapname") end,
		function() return Engine.DvarString(0, "ui_mapname") end
	}

	for _, try in ipairs(tries) do
		local ok, value = pcall(try)

		if ok and type(value) == "string" and value ~= "" then
			return string.lower(value)
		end
	end

	return nil
end

-- Returns the text's top and height, made smaller and kept centred where it was.
local function fit_text(y, h)
	local map = current_map_name()
	local scale = map ~= nil and SMALL_TEXT_MAPS[map] or 1

	if scale ~= 1 then
		return y + (h - h * scale) / 2, h * scale
	end

	return y, h
end

local function make_text(menu, x, y, w, h, label, color, keep)
	local text = LUI.UIText.new()

	text:setLeftRight(true, false, x, x + w)
	local top, height = fit_text(y, h)
	text:setTopBottom(true, false, top, top + height)
	text:setText(label)
	text:setRGB(color[1], color[2], color[3])
	mouse_off(text)

	if LUI.Alignment ~= nil and text.setAlignment ~= nil then
		pcall(function()
			text:setAlignment(LUI.Alignment.Left)
		end)
	end

	add(menu, text, keep)
	return text
end

-- 12345 -> 12,345
local function with_commas(value)
	local text = tostring(value)
	local sign, digits = string.match(text, "^(-?)(%d+)$")

	if digits == nil then
		return text
	end

	local out = digits
	local count

	repeat
		out, count = string.gsub(out, "^(%d+)(%d%d%d)", "%1,%2")
	until count == 0

	return sign .. out
end

local function make_button(menu, x, y, w, h, label, color, on_click, on_right)
	make_box(menu, x, y, w, h, color)
	make_text(menu, x + 10, y + 6, w - 14, h - 12, label, COLOR.text)

	local button = LUI.UIButton.new(menu, menu.mmController)

	button:setLeftRight(true, false, x, x + w)
	button:setTopBottom(true, false, y, y + h)
	button:setHandleMouse(true)

	if button.setHandleMouseButton ~= nil then
		pcall(button.setHandleMouseButton, button, true)
	end

	if button.setHandleMouseMove ~= nil then
		pcall(button.setHandleMouseMove, button, true)
	end

	button.m_focusable = true

	local function clicked()
		-- A window that is being closed only finishes closing.
		if menu.mmDead or menu ~= current then
			close_local()
			return true
		end

		-- Both events below fire for one click.
		if os ~= nil and os.clock ~= nil then
			local now = os.clock()

			if menu.mmLastClick ~= nil and now - menu.mmLastClick < 0.18 then
				return true
			end

			menu.mmLastClick = now
		end

		on_click()
		return true
	end

	button:registerEventHandler("button_action", clicked)
	button:registerEventHandler("leftclick_pressed", clicked)

	if on_right ~= nil then
		if EnableMouseButtonOnElement ~= nil then
			pcall(EnableMouseButtonOnElement, button)
		end

		button:registerEventHandler("rightmouseup", function(element, event)
			-- The event can reach buttons the cursor is not over.
			if element.IsMouseInsideElement ~= nil then
				local ok, inside = pcall(element.IsMouseInsideElement, element, event)

				if ok and not inside then
					return false
				end
			end

			on_right()
			return true
		end)
	end

	add(menu, button)
end

-- body: gen~category~back~heading~G|group~C|id|label|group~...~R|index|label~...
-- G is a header; the C entries naming that group fold under it.
-- X|row|option|label is a right-click choice for that row.
local function parse(body)
	local fields = split(body, "~")
	local page = {
		gen = fields[1],
		category = fields[2],
		back = fields[3] == "1",
		heading = fields[4] or "",
		rail = {},
		rows = {},
		options = {},
		cards = {}
	}

	for i = 5, #fields do
		local entry = split(fields[i], "|")

		if entry[1] == "G" then
			page.rail[#page.rail + 1] = { header = entry[2] }
		elseif entry[1] == "C" then
			page.rail[#page.rail + 1] = { id = entry[2], label = entry[3] or entry[2], group = entry[4] or "" }
		elseif entry[1] == "R" then
			page.rows[#page.rows + 1] = { index = entry[2], label = entry[3] or "" }
		elseif entry[1] == "D" then
			-- The server cannot send a percent sign, so it sends [PCT].
			local function pct(text)
				return (string.gsub(text or "", "%[PCT%]", "%%"))
			end

			page.cards[entry[2]] = {
				title = entry[3] or "",
				current = pct(entry[4]),
				next = pct(entry[5]),
				cost = entry[6] or "",
				button = entry[7] or "",
				lines = split(pct(entry[8]), "#"),
				stats = split(pct(entry[9]), "#"),
				upgrade = entry[10] or "",
				upgrade2 = entry[11] or ""
			}
			page.has_cards = true
		elseif entry[1] == "X" then
			local list = page.options[entry[2]] or {}
			list[#list + 1] = { index = entry[3], label = entry[4] or "" }
			page.options[entry[2]] = list
		end
	end

	return page
end

local function draw(menu, page)
	for i = 1, #menu.mmDynamic do
		local element = menu.mmDynamic[i]

		if element.close ~= nil then
			element:close()
		end
	end

	menu.mmDynamic = {}

	-- The picked card row is remembered per page.
	local sel_key = tostring(page.category) .. "/" .. tostring(page.heading)
	local y = WIN.top + 56

	for _, entry in ipairs(page.rail) do
		if entry.header ~= nil then
			local name = entry.header
			local color = COLOR.group
			local sign = "-  "

			if collapsed[name] then
				sign = "+  "

				-- Keep showing where you are when its group is folded.
				for _, other in ipairs(page.rail) do
					if other.group == name and other.id == page.category then
						color = COLOR.selected
					end
				end
			end

			make_button(menu, WIN.left + 12, y, RAIL_WIDTH - 24, ROW_HEIGHT, sign .. name, color, function()
				collapsed[name] = not collapsed[name]
				draw(menu, page)
			end)
			y = y + ROW_STEP
		elseif not collapsed[entry.group] then
			local color = COLOR.button
			local indent = 0

			if entry.id == page.category then
				color = COLOR.selected
			end

			if entry.group ~= "" then
				indent = 14
			end

			make_button(menu, WIN.left + 12 + indent, y, RAIL_WIDTH - 24 - indent, ROW_HEIGHT, entry.label, color, function()
				send(menu, "cat:" .. entry.id)
			end)
			y = y + ROW_STEP
		end
	end

	local left = WIN.left + RAIL_WIDTH + 20
	local width = WIN.right - 20 - left
	local column = math.floor((width - 10) / 2)

	make_text(menu, left, WIN.top + 58, width - 110, 22, page.heading, COLOR.accent)

	if page.back then
		make_button(menu, WIN.right - 120, WIN.top + 52, 100, ROW_HEIGHT, "< Back", COLOR.button, function()
			send(menu, "back")
		end)
	end

	-- Pages with cards list their buttons in one narrow column, card on the right.
	if page.has_cards then
		column = 300
	end

	local function place(i)
		if page.has_cards then
			return left, i - 1, 1
		end

		if i > ROWS_PER_COLUMN then
			return left + column + 10, i - 1 - ROWS_PER_COLUMN, 2
		end

		return left, i - 1, 1
	end

	-- The right-click list takes the places next to its row, so no two buttons
	-- ever overlap. It opens upward when there is no room below.
	local open = nil

	for i, row in ipairs(page.rows) do
		if row.index == menu.mmContext and page.options[row.index] ~= nil then
			local x, slot, side = place(i)
			local size = #page.options[row.index] + 1 -- plus Cancel
			local first = slot + 1

			if first + size > ROWS_PER_COLUMN then
				first = slot - size
			end

			open = { row = row, x = x, side = side, first = first, size = size }
		end
	end

	for i, row in ipairs(page.rows) do
		if i > ROWS_PER_COLUMN * 2 then
			break
		end

		local x, slot, side = place(i)
		local covered = open ~= nil and side == open.side and slot >= open.first and slot < open.first + open.size

		if not covered then
			local color = COLOR.row

			if open ~= nil and open.row == row then
				color = COLOR.selected
			elseif string.sub(row.label, -5) == " [ON]" then
				color = COLOR.on
			end

			local on_right = nil

			-- A row with a card keeps its extra actions on the card.
			if page.options[row.index] ~= nil and page.cards[row.index] == nil then
				on_right = function()
					if menu.mmContext == row.index then
						menu.mmContext = nil
					else
						menu.mmContext = row.index
					end

					draw(menu, page)
				end
			end

			local card = page.cards[row.index]

			if card ~= nil and menu.mmSelected[sel_key] == nil and i == 1 then
				menu.mmSelected[sel_key] = row.index
			end

			if card ~= nil and menu.mmSelected[sel_key] == row.index then
				color = COLOR.selected
			end

			make_button(menu, x, WIN.top + 96 + slot * ROW_STEP, column, ROW_HEIGHT, row.label, color, function()
				if card ~= nil then
					menu.mmSelected[sel_key] = row.index
					draw(menu, page)
				else
					send(menu, "row:" .. page.gen .. ":" .. row.index)
				end
			end, on_right)
		end
	end

	if page.has_cards then
		local card = page.cards[menu.mmSelected[sel_key]]

		if card ~= nil then
			local cx = left + column + 20
			local cw = WIN.right - 20 - cx
			local cy = WIN.top + 96

			local ch = WIN.bottom - 50 - cy

			make_box(menu, cx, cy, cw, ch, COLOR.group)
			make_box(menu, cx, cy, cw, 3, COLOR.accent)
			make_text(menu, cx + 16, cy + 16, cw - 32, 26, card.title, COLOR.accent)
			-- Description lines sit under the title and push the rest down.
			local o = 0

			if card.lines[1] ~= nil and card.lines[1] ~= "" then
				for i, line in ipairs(card.lines) do
					-- A line can hold two columns, split by "@".
					local at = string.find(line, "@", 1, true)

					if at ~= nil then
						local half = (cw - 32) / 2

						make_text(menu, cx + 16, cy + 48 + (i - 1) * 22, half - 6, 18, string.sub(line, 1, at - 1), COLOR.muted)
						make_text(menu, cx + 16 + half, cy + 48 + (i - 1) * 22, half - 6, 18, string.sub(line, at + 1), COLOR.muted)
					else
						make_text(menu, cx + 16, cy + 48 + (i - 1) * 22, cw - 32, 18, line, COLOR.muted)
					end
				end

				o = #card.lines * 22 + 8
			end

			local has_values = card.current ~= ""

			if not has_values then
				o = o - 52
			else
				make_text(menu, cx + 16, cy + 62 + o, cw - 32, 18, "Current  >  Next", COLOR.muted)
			end
			-- The font draws "+" a little high, so it is drawn on its own and moved down.
			-- Tune with PLUS_DROP (pixels down) and PLUS_WIDTH (gap after the sign).
			-- Rough width of a value in UI units, by kind of character.
			local function value_width(text)
				local total = 0

				for i = 1, string.len(text) do
					local c = string.sub(text, i, i)

					if c == "+" then
						total = total + PLUS_WIDTH
					elseif c == "%" then
						total = total + 15
					elseif c == " " then
						total = total + 5
					elseif string.find(c, "%d") then
						total = total + 10
					elseif string.find(c, "%u") then
						total = total + 11
					else
						total = total + 9
					end
				end

				return total
			end

			local function value(x, text)
				if string.sub(text, 1, 1) == "+" then
					make_text(menu, x, cy + 86 + o + PLUS_DROP, 20, 26, "+", COLOR.text)
					make_text(menu, x + PLUS_WIDTH, cy + 86 + o, cw / 2 - PLUS_WIDTH - 20, 26, string.sub(text, 2), COLOR.text)
				else
					make_text(menu, x, cy + 86 + o, cw / 2 - 20, 26, text, COLOR.text)
				end
			end

			-- The ">" sits the same distance from the end of the first value as from the
			-- start of the second. The end of the first is estimated (VALUE_CHAR_WIDTH
			-- per character); raise ARROW_GAP for more space around the arrow.
			local left_x = cx + 16
			local arrow_x = left_x + value_width(card.current) + ARROW_GAP

			if has_values then
				value(left_x, card.current)
				make_text(menu, arrow_x, cy + 86 + o, 20, 26, ">", COLOR.text)
				value(arrow_x + ARROW_WIDTH + ARROW_GAP, card.next)
			end

			-- Extra stat lines sit between the values and the cost.
			local p = 0

			if card.stats[1] ~= nil and card.stats[1] ~= "" then
				for i, line in ipairs(card.stats) do
					make_text(menu, cx + 16, cy + 126 + o + (i - 1) * 24, cw - 32, 20, line, COLOR.text)
				end

				p = #card.stats * 24 + 8
			end

			-- The cost always sits just above the top purchase button, whatever the
			-- description length.
			if card.cost ~= "" then
				local buttons = 0

				if card.button ~= "" then buttons = buttons + 1 end
				if card.upgrade ~= "" then buttons = buttons + 1 end
				if card.upgrade2 ~= "" then buttons = buttons + 1 end

				local top = cy + ch - 44 * buttons - 4

				if buttons == 0 then
					top = cy + ch - 16
				end

				make_text(menu, cx + 16, top - 58, cw - 32, 18, "Cost", COLOR.muted)
				make_text(menu, cx + 16, top - 34, cw - 32, 26, card.cost, COLOR.text)
			end

			if card.upgrade2 ~= "" then
				make_button(menu, cx + 16, cy + ch - ROW_HEIGHT * 3 - 40, cw - 32, ROW_HEIGHT, card.upgrade2, COLOR.button, function()
					send(menu, "ctx:" .. page.gen .. ":" .. menu.mmSelected[sel_key] .. ":1")
				end)
			end

			if card.upgrade ~= "" then
				make_button(menu, cx + 16, cy + ch - ROW_HEIGHT * 2 - 28, cw - 32, ROW_HEIGHT, card.upgrade, COLOR.button, function()
					send(menu, "ctx:" .. page.gen .. ":" .. menu.mmSelected[sel_key] .. ":0")
				end)
			end

			if card.button ~= "" then
				make_button(menu, cx + 16, cy + ch - ROW_HEIGHT - 16, cw - 32, ROW_HEIGHT, card.button, COLOR.on, function()
					send(menu, "row:" .. page.gen .. ":" .. menu.mmSelected[sel_key])
				end)
			end
		end
	end

	if open ~= nil then
		local x = open.x + 24
		local y = WIN.top + 96 + open.first * ROW_STEP

		for _, option in ipairs(page.options[open.row.index]) do
			make_button(menu, x, y, column - 24, ROW_HEIGHT, option.label, COLOR.group, function()
				menu.mmContext = nil
				send(menu, "ctx:" .. page.gen .. ":" .. open.row.index .. ":" .. option.index)
				draw(menu, page)
			end)
			y = y + ROW_STEP
		end

		make_button(menu, x, y, column - 24, ROW_HEIGHT, "Cancel", COLOR.close, function()
			menu.mmContext = nil
			draw(menu, page)
		end)
	end
end

LUI.createMenu.LpMidnight = function(controller)
	local menu = CoD.Menu.NewForUIEditor("LpMidnight")

	menu.soundSet = "default"
	menu:setOwner(controller)
	menu:setLeftRight(true, true, 0, 0)
	menu:setTopBottom(true, true, 0, 0)
	menu.menuName = "lp_midnight"
	menu.mmController = controller
	menu.mmDynamic = {}
	menu.mmAll = {}
	menu.mmSelected = {}
	menu.anyControllerAllowed = true
	menu.disablePopupOpenCloseAnim = true

	for _, name in ipairs({ "setHandleMouse", "setHandleMouseMove", "setHandleMouseButton" }) do
		if menu[name] ~= nil then
			pcall(menu[name], menu, true)
		end
	end

	if Engine.CreateModel ~= nil and Engine.GetModelForController ~= nil then
		menu.buttonModel = Engine.CreateModel(Engine.GetModelForController(controller), "LpMidnight.buttonPrompts")
	end

	local width = WIN.right - WIN.left
	local height = WIN.bottom - WIN.top

	-- Fixed window frame. Everything else is redrawn per page.
	make_box(menu, WIN.left, WIN.top, width, height, COLOR.window, 0.96, true)
	make_box(menu, WIN.left, WIN.top + 44, RAIL_WIDTH, height - 44, COLOR.rail, 1, true)
	make_box(menu, WIN.left, WIN.top + 44, width, 2, COLOR.accent, 1, true)
	make_text(menu, WIN.left + 14, WIN.top + 11, 300, 24, "MIDNIGHT GAMING", COLOR.accent, true)
	-- The player's points, right of the title. The server sends PT|<points> while the window is open.
	menu.mmPoints = make_text(menu, WIN.left + 210, WIN.top + 13, 300, 20, "", COLOR.text, true)
	make_text(menu, WIN.left + RAIL_WIDTH + 20, WIN.bottom - 26, 500, 18, "Melee or Close to exit", COLOR.muted, true)
	make_button(menu, WIN.right - 110, WIN.top + 7, 98, 30, "Close", COLOR.close, function()
		send(menu, "close")
		close_local()
	end)

	-- The Close button survives page redraws.
	menu.mmDynamic = {}

	local function escape()
		send(menu, "close")
		close_local()
		return true
	end

	if menu.AddButtonCallbackFunction ~= nil and Enum ~= nil and Enum.LUIButton ~= nil then
		for _, key in ipairs({ "LUI_KEY_XBB_PSCIRCLE", "LUI_KEY_START" }) do
			if Enum.LUIButton[key] ~= nil then
				pcall(function()
					menu:AddButtonCallbackFunction(menu, controller, Enum.LUIButton[key], nil, escape, function()
						return true
					end, false)
				end)
			end
		end
	end

	if menu.makeFocusable ~= nil then
		pcall(menu.makeFocusable, menu)
	end

	menu.m_focusable = true
	menu:processEvent({ name = "menu_loaded", controller = controller })
	return menu
end

local function open_local()
	if current == nil then
		if LUI.roots == nil then
			return
		end

		local root = LUI.roots.UIRootFull or LUI.roots.UIRoot0

		if root == nil then
			return
		end

		local menu = LUI.createMenu.LpMidnight(0)

		if root.addMenu ~= nil then
			pcall(root.addMenu, root, menu)
		else
			pcall(root.addElement, root, menu)
		end

		menu:processEvent({ name = "menu_opened", controller = 0 })
		menu:processEvent({ name = "gain_focus", controller = 0 })
		current = menu
		windows[#windows + 1] = menu
		packet = { gen = nil, parts = {} }
	end

	quiet_ticks = 0
	mouse_ticks = 0

	set_mouse(current.mmController, true)
	send(current, "ready")
end

-- Map vote drawn here on maps whose own font cannot be made smaller by the server.
-- The server sends VT| lines (HELLO, END, T|seconds, WIN|name) and VP| pieces of the ballot.
local vote = nil
local vote_packet = { gen = nil, parts = {} }
local VOTE = { width = 460, left = 410, top = 60, row_step = 30 }

local function vote_clear(box)
	for i = 1, #box.mmDynamic do
		local element = box.mmDynamic[i]

		if element.close ~= nil then
			element:close()
		end
	end

	box.mmDynamic = {}
end

local function vote_ensure()
	if vote ~= nil then
		return true
	end

	if LUI.roots == nil or LUI.UIElement == nil then
		return false
	end

	local root = LUI.roots.UIRootFull or LUI.roots.UIRoot0

	if root == nil then
		return false
	end

	local ok, box = pcall(LUI.UIElement.new)

	if not ok or box == nil then
		return false
	end

	box:setLeftRight(true, true, 0, 0)
	box:setTopBottom(true, true, 0, 0)
	box.mmDynamic = {}
	box.mmController = 0
	mouse_off(box)

	if not pcall(root.addElement, root, box) then
		return false
	end

	vote = { box = box, data = nil, seconds = nil, winner = nil }
	return true
end

local function vote_draw()
	if vote == nil then
		return
	end

	local box = vote.box
	vote_clear(box)
	local left = VOTE.left
	local top = VOTE.top
	local width = VOTE.width

	if vote.winner ~= nil then
		local w = string.len(vote.winner) * 12 + 60

		make_box(box, 640 - w / 2, 24, w, 44, COLOR.window, 0.94)
		make_box(box, 640 - w / 2, 24, w, 3, COLOR.accent, 1)
		make_text(box, 640 - w / 2 + 20, 34, w - 30, 28, vote.winner, COLOR.text)
	end

	local data = vote.data

	if data == nil then
		return
	end

	local rows = #data.rows
	local height = 84 + rows * VOTE.row_step + 28

	if data.hint ~= "" then
		height = height + 22
	end

	if data.status ~= "" then
		height = height + 22
	end

	make_box(box, left, top, width, height, COLOR.window, 0.94)
	make_box(box, left, top, width, 3, COLOR.accent, 1)
	make_text(box, left + 18, top + 10, width - 150, 28, data.title, COLOR.accent)
	make_text(box, left + 18, top + 44, width - 150, 20, data.subtitle, COLOR.muted)

	if vote.seconds ~= nil then
		make_text(box, left + width - 110, top + 40, 96, 24, vote.seconds .. " sec", COLOR.accent)
	end

	for i, row in ipairs(data.rows) do
		local y = top + 76 + (i - 1) * VOTE.row_step

		if data.cursor == i - 1 then
			make_box(box, left + 10, y - 2, width - 20, 28, COLOR.selected, 0.96)
		end

		make_text(box, left + 20, y, width - 100, 24, row.name, COLOR.text)

		if row.count ~= "" then
			make_text(box, left + width - 56, y, 40, 24, row.count, COLOR.accent)
		end
	end

	local y = top + 76 + rows * VOTE.row_step + 6

	make_text(box, left + 18, y, width - 36, 20, data.footer, COLOR.muted)
	y = y + 22

	if data.hint ~= "" then
		make_text(box, left + 18, y, width - 36, 20, data.hint, COLOR.accent)
		y = y + 22
	end

	if data.status ~= "" then
		make_text(box, left + 18, y, width - 36, 20, data.status, { 0.55, 0.91, 0.64 })
	end
end

-- title~subtitle~cursor~footer~status~hint~R|name|count~...
local function vote_parse(body)
	local fields = split(body, "~")
	local data = {
		title = fields[1] or "",
		subtitle = fields[2] or "",
		cursor = tonumber(fields[3] or "-1") or -1,
		footer = fields[4] or "",
		status = fields[5] or "",
		hint = fields[6] or "",
		rows = {}
	}

	for i = 7, #fields do
		local entry = split(fields[i], "|")

		if entry[1] == "R" then
			data.rows[#data.rows + 1] = { name = entry[2] or "", count = entry[3] or "" }
		end
	end

	return data
end

local function vote_command(text)
	if text == "HELLO" then
		if vote_ensure() and vote_replies < AUTO_REPLY_MAX and not game_paused() then
			vote_replies = vote_replies + 1
			pcall(Engine.SendMenuResponse, 0, "FullScreenBlack", "mm:vc")
		end
	elseif text == "END" then
		vote_replies = 0

		if vote ~= nil then
			vote.data = nil
			vote.seconds = nil
			vote_draw()
		end
	elseif string.sub(text, 1, 2) == "T|" then
		if vote_ensure() then
			vote.seconds = string.sub(text, 3)
			vote_draw()
		end
	elseif string.sub(text, 1, 4) == "WIN|" then
		if vote_ensure() then
			vote.winner = "Next map: " .. string.sub(text, 5)
			vote_draw()
		end
	elseif string.sub(text, 1, 3) == "MR|" then
		if vote_ensure() then
			vote.winner = "Map Restarting..."
			vote_draw()
		end
	elseif string.sub(text, 1, 3) == "MC|" then
		-- An admin changed the map: same banner, different words.
		if vote_ensure() then
			vote.winner = "Map change: " .. string.sub(text, 4)
			vote_draw()
		end
	end
end

local function vote_piece(text)
	local gen, index, total, piece = string.match(text, "^(%d+)|(%d+)/(%d+)|(.*)$")

	if gen == nil or not vote_ensure() then
		return
	end

	index = tonumber(index)
	total = tonumber(total)

	if vote_packet.gen ~= gen then
		vote_packet = { gen = gen, parts = {} }
	end

	vote_packet.parts[index] = piece
	local body = ""

	for i = 1, total do
		if vote_packet.parts[i] == nil then
			return
		end

		body = body .. vote_packet.parts[i]
	end

	vote.data = vote_parse(body)
	vote_draw()
end

-- "OPEN", "CLOSE" or "PG|gen|i/n|piece"
local function take(text)
	if string.sub(text, 1, 3) == "VT|" then
		vote_command(string.sub(text, 4))
		return
	end

	if string.sub(text, 1, 3) == "VP|" then
		vote_piece(string.sub(text, 4))
		return
	end

	if text == "OPEN" then
		close_replies = 0
		open_local()
		return
	end

	-- XH|0 hides the crosshair (pre-game lobby), XH|1 brings it back.
	if string.sub(text, 1, 3) == "XH|" then
		if Engine.Exec ~= nil then
			local flag = "1"

			if string.sub(text, 4, 4) == "0" then
				flag = "0"
			end

			pcall(Engine.Exec, 0, "set cg_drawCrosshair " .. flag)
		end
		return
	end

	-- The server sends PT| about once a second while it has the window open.
	if string.sub(text, 1, 3) == "PT|" then
		if current ~= nil then
			quiet_ticks = 0

			if current.mmPoints ~= nil then
				current.mmPoints:setText("Points: " .. with_commas(string.sub(text, 4)))
			end
		elseif closed_ticks > 10 and close_replies < AUTO_REPLY_MAX then
			-- The server still has a window open that this game no longer shows, so the
			-- player would stay frozen. Not right after a close, when lines are still on the way.
			closed_ticks = 0
			close_replies = close_replies + 1
			send_raw("close")
		end
		return
	end

	if text == "CLOSE" then
		close_local()
		return
	end

	local gen, index, total, piece = string.match(text, "^PG|(%d+)|(%d+)/(%d+)|(.*)$")

	if gen == nil or current == nil then
		return
	end

	index = tonumber(index)
	total = tonumber(total)

	if packet.gen ~= gen then
		packet = { gen = gen, parts = {} }
	end

	packet.parts[index] = piece
	local body = ""

	for i = 1, total do
		if packet.parts[i] == nil then
			return
		end

		body = body .. packet.parts[i]
	end

	-- The same line can be set more than once; draw each page once.
	if body ~= current.mmBody then
		current.mmBody = body
		current.mmContext = nil
		draw(current, parse(body))
	end
end

-- Returns true when the string was one of our packets.
local function consume(raw)
	if type(raw) ~= "string" then
		return false
	end

	local at = string.find(raw, "MM|", 1, true)

	if at == nil or at > 6 then
		return false
	end

	take(string.sub(raw, at + 3))
	return true
end

-- F9 asks the server to open the menu. The server decides whether this player may.
local last_open = 0

local function key_name(value)
	if type(value) ~= "string" or value == "" then
		return nil
	end

	local token = string.upper(value)

	if string.sub(token, 1, 4) == "KEY_" then
		token = string.sub(token, 5)
	end

	return token
end

local function open_key_pressed(event)
	if type(event) ~= "table" or event.name ~= "gamepad_button" or event.down == false then
		return false
	end

	return key_name(event.key) == "F9" or key_name(event.keyName) == "F9" or key_name(event.char) == "F9"
		or key_name(event.text) == "F9"
end

local function send_open()
	if os ~= nil and os.clock ~= nil then
		local now = os.clock()

		if now - last_open < 0.4 then
			return
		end

		last_open = now
	end

	if Engine.SendMenuResponse ~= nil and not game_paused() then
		pcall(Engine.SendMenuResponse, 0, "FullScreenBlack", "mm:open")
	end
end

-- F9 is bound to a console command that raises a flag dvar; a timer on the root
-- watches the flag and asks the server to open the menu.
local function poll_open_flag()
	if Engine.DvarString == nil then
		return
	end

	local ok, value = pcall(Engine.DvarString, nil, "midnight_open")

	if ok and value == "1" then
		pcall(Engine.Exec, 0, "set midnight_open 0")
		send_open()
	end
end

-- Tells the server this game has finished loading ("mm:loaded"), so the server waits for it
-- before sending a joining player windows and HUD text. The HUD-visible bit is off on the
-- loading screen. Sent a few times after the HUD comes up, in case one was lost, then stops.
-- join_ready only needs the first one; repeating forever is what overflowed a paused solo game.
local loaded_ticks = 0
local loaded_sends = 0
local LOADED_SEND_MAX = 8
-- Set when the HUD comes up (match start or restart), so poll_scoreboard reports afresh.
local scoreboard_resync = false

local function poll_loaded()
	if Engine.IsVisibilityBitSet == nil or Enum == nil or Enum.UIVisibilityBit == nil
		or Enum.UIVisibilityBit.BIT_HUD_VISIBLE == nil or Engine.SendMenuResponse == nil then
		return
	end

	local ok, visible = pcall(Engine.IsVisibilityBitSet, 0, Enum.UIVisibilityBit.BIT_HUD_VISIBLE)

	if not ok or not (visible == true or visible == 1) then
		loaded_ticks = 0
		loaded_sends = 0
		return
	end

	if game_paused() or loaded_sends >= LOADED_SEND_MAX then
		return
	end

	loaded_ticks = loaded_ticks - 1

	if loaded_ticks <= 0 then
		loaded_ticks = 20
		loaded_sends = loaded_sends + 1

		if loaded_sends == 1 then
			scoreboard_resync = true
		end

		pcall(Engine.SendMenuResponse, 0, "FullScreenBlack", "mm:loaded")
	end
end

-- Tells the server when the scoreboard is open, so the HQ zombie counter and timers can
-- show only then. Sent on every change, then repeated in case the server was not listening yet.
-- The repeats MUST stay limited: a paused solo game reads no commands, the queue holds only
-- about 128, and game_paused() cannot be relied on to notice every pause. Each repeat waits
-- twice as long as the last (3 s, 6 s, 12 s...) and they stop after SCOREBOARD_REPEAT_MAX.
local SCOREBOARD_REPEAT_TICKS = 20
local SCOREBOARD_REPEAT_MAX = 10
local scoreboard_open = nil
local scoreboard_ticks = 0
local scoreboard_wait = SCOREBOARD_REPEAT_TICKS
local scoreboard_repeats = 0

local function poll_scoreboard()
	if Engine.IsVisibilityBitSet == nil or Enum == nil or Enum.UIVisibilityBit == nil
		or Enum.UIVisibilityBit.BIT_SCOREBOARD_OPEN == nil or Engine.SendMenuResponse == nil then
		return
	end

	local ok, open = pcall(Engine.IsVisibilityBitSet, 0, Enum.UIVisibilityBit.BIT_SCOREBOARD_OPEN)

	if not ok then
		return
	end

	open = open == true or open == 1

	if game_paused() then
		scoreboard_resync = true
		return
	end

	scoreboard_ticks = scoreboard_ticks + 1

	local changed = scoreboard_resync or open ~= scoreboard_open
	local repeat_due = scoreboard_repeats < SCOREBOARD_REPEAT_MAX and scoreboard_ticks >= scoreboard_wait

	if changed or repeat_due then
		if changed then
			scoreboard_wait = SCOREBOARD_REPEAT_TICKS
			scoreboard_repeats = 0
		else
			scoreboard_wait = scoreboard_wait * 2
			scoreboard_repeats = scoreboard_repeats + 1
		end

		scoreboard_open = open
		scoreboard_ticks = 0
		scoreboard_resync = false
		local flag = "0"

		if open then
			flag = "1"
		end

		pcall(Engine.SendMenuResponse, 0, "FullScreenBlack", "hq:sb:" .. flag)
	end
end

if Engine.Exec ~= nil then
	-- Undo a crosshair left hidden by a pre-game lobby that was quit mid-way.
	pcall(Engine.Exec, 0, "set cg_drawCrosshair 1")
	pcall(Engine.Exec, 0, "set midnight_open 0")
	pcall(Engine.Exec, 0, 'bind F9 "set midnight_open 1"')
end

-- These hooks stack on top of the permissions menu's hooks, in either order.
-- Hook setText on every load. The game loads UI scripts again on joining a match
-- and can restore setText while LUI.UIText keeps our fields, so do not guard this
-- with a flag stored on it.
if LUI.UIText ~= nil and LUI.UIText.setText ~= nil then
	local set_text = LUI.UIText.setText

	LUI.UIText.setText = function(element, text, ...)
		if consume(text) then
			return set_text(element, "", ...)
		end

		-- Do not put a percent sign back into game text here: the engine reads "%" in drawn
		-- text as a format code and crashed the client (2026-12-13, Kowloon lobby class box).

		return set_text(element, text, ...)
	end
end

local function escape_pressed(event)
	if type(event) ~= "table" or event.name ~= "gamepad_button" or event.down == false then
		return false
	end

	local key = key_name(event.key) or key_name(event.keyName)

	return key == "ESCAPE" or key == "ESC" or event.button == "start"
end

-- Runs every poll tick while a window is up.
local function window_tick()
	-- Pause stops PT| heartbeats. Do not treat that as a missed CLOSE.
	if game_paused() then
		return
	end

	if current == nil then
		if closed_ticks < 1000 then
			closed_ticks = closed_ticks + 1
		end
		return
	end

	-- Several seconds without PT| means the server closed its window and the CLOSE line
	-- was missed. Do not leave a window on screen during gameplay.
	quiet_ticks = quiet_ticks + 1

	if quiet_ticks > 30 then
		close_local()
		return
	end

	-- Closing the pause menu hands the mouse back to the game while the window is still up.
	-- Take it back about once a second.
	mouse_ticks = mouse_ticks + 1

	if mouse_ticks >= 7 then
		mouse_ticks = 0
		set_mouse(current.mmController or 0, true)
	end
end

-- The game loads this script again on joining a match, but the root hooks below are added
-- only once. They call through LUI.mmHooks, which each load replaces with its own functions.
-- Both UI roots can own a timer, so ignore a second tick in the same 100 ms.
local last_tick_clock = 0

LUI.mmHooks = {
	tick = function()
		if os ~= nil and os.clock ~= nil then
			local now = os.clock()

			if now - last_tick_clock < 0.1 then
				return
			end

			last_tick_clock = now
		end

		poll_open_flag()
		poll_scoreboard()
		poll_loaded()
		window_tick()
	end,
	event = function(event)
		-- ESC closes the window here, before the game can open its pause menu over it.
		if current ~= nil and escape_pressed(event) then
			send(current, "close")
			close_local()
			return true
		end

		if open_key_pressed(event) then
			send_open()
		end

		if type(event) == "table" and (event.name == "obituary" or event.name == "game_message")
			and consume(event.message or event.text) then
			return true
		end

		return false
	end
}

if LUI.roots ~= nil then
	for _, root in pairs({ LUI.roots.UIRoot0, LUI.roots.UIRootFull }) do
		if root.processEvent ~= nil and not root._mmEventHooked then
			root._mmEventHooked = true

			if LUI.UITimer ~= nil and LUI.UITimer.new ~= nil then
				local timer_ok, timer = pcall(LUI.UITimer.new, 150, "mm_open_poll", false, root)

				if timer_ok and timer ~= nil then
					pcall(root.addElement, root, timer)
				end
			end
			local process = root.processEvent

			root.processEvent = function(self, event)
				local hooks = LUI.mmHooks

				if type(event) == "table" and event.name == "mm_open_poll" then
					if hooks ~= nil then
						pcall(hooks.tick)
					end
					return true
				end

				if hooks ~= nil then
					local ok, handled = pcall(hooks.event, event)

					if ok and handled then
						return true
					end
				end

				return process(self, event)
			end
		end
	end
end
