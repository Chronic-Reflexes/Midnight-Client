-- Mouse permissions menu for the BO3 client (BOIII / legacy T7x).
-- BOIII: <game>\boiii\ui_scripts\lp_permissions\__init__.lua (run client\install_lp_ui.ps1)
-- The dedicated server does not send it.
-- The server prints ^0LP| packets to this client. This script opens the menu
-- locally and sends clicks back with Engine.SendMenuResponse.

if LUI == nil or LUI.createMenu == nil then
	return
end

local function split_keep(text, sep)
	local out = {}
	local current = ""

	if text == nil then
		text = ""
	end

	for i = 1, #text do
		local char = string.sub(text, i, i)

		if char == sep then
			out[#out + 1] = current
			current = ""
		else
			current = current .. char
		end
	end

	out[#out + 1] = current
	return out
end

local function split_first(text, sep)
	local at = string.find(text, sep, 1, true)

	if at == nil then
		return text, ""
	end

	return string.sub(text, 1, at - 1), string.sub(text, at + 1)
end

local function body_of(value)
	if type(value) ~= "string" or value == "" then
		return nil
	end

	local at = string.find(value, "&", 1, true)

	if at == nil then
		return nil
	end

	return string.sub(value, at + 1)
end

local function read_child(model, path)
	if model == nil or Engine.GetModel == nil then
		return nil
	end

	local child = Engine.GetModel(model, path)

	if child == nil then
		return nil
	end

	return Engine.GetModelValue(child)
end

-- Shared across double-loads (folder + lua_fixes embed). Locals alone desync.
local lpMenu = nil

if type(_G) == "table" and _G.lpPermissionsMenu ~= nil then
	lpMenu = _G.lpPermissionsMenu
end

local function lp_bind_menu(menu)
	lpMenu = menu

	if type(_G) == "table" then
		_G.lpPermissionsMenu = menu
	end
end

local function lp_field_paint(menu)
	local label = menu.lpFieldLabel

	if label == nil or label.setText == nil then
		return
	end

	local text = menu.lpFieldText or ""
	local shown = text

	if menu.lpFocusedField then
		shown = shown .. "_"
	end

	if shown == "" then
		shown = menu.lpFieldHint or "Type here"

		if label.setRGB ~= nil then
			label:setRGB(0.5, 0.54, 0.58)
		end
	elseif label.setRGB ~= nil then
		label:setRGB(1, 1, 1)
	end

	label:setText(shown)

	if menu.lpFieldBg ~= nil and menu.lpFieldBg.setRGB ~= nil then
		if menu.lpFocusedField then
			menu.lpFieldBg:setRGB(0.16, 0.32, 0.22)
		else
			menu.lpFieldBg:setRGB(0.08, 0.09, 0.12)
		end
	end
end

local function lp_field_allowed(menu, ch)
	if ch == nil or #ch ~= 1 then
		return false
	end

	if string.match(ch, "%w") ~= nil or ch == "_" or ch == "-" then
		return true
	end

	if menu.lpFieldNodes and (ch == "." or ch == "*") then
		return true
	end

	return false
end

local function lp_field_sanitize(text)
	local out = ""

	if text == nil then
		return out
	end

	text = string.lower(text)

	for i = 1, #text do
		local ch = string.sub(text, i, i)

		if string.match(ch, "%w") ~= nil or ch == "_" or ch == "-" or ch == "." or ch == "*" then
			out = out .. ch
		end
	end

	if #out > 48 then
		out = string.sub(out, 1, 48)
	end

	return out
end

local lp_set_typing
local lp_mouse

local function lp_field_submit(menu)
	local text = lp_field_sanitize(menu.lpFieldText or "")

	if text == "" then
		return
	end

	if lp_set_typing ~= nil then
		lp_set_typing(menu, false)
	else
		menu.lpFocusedField = false
		lp_field_paint(menu)
	end

	menu.lpFieldText = ""

	local controller = menu.lpController

	if controller == nil then
		controller = 0
	end

	-- Menuresponse only, so nothing shows in chat.
	if Engine.SendMenuResponse ~= nil then
		local names = { "FullScreenBlack" }

		for i = 1, #names do
			pcall(Engine.SendMenuResponse, controller, names[i], "txt:" .. text)
		end
	end
end

local function lp_key_token(value)
	if type(value) == "number" and value >= 32 and value < 127 then
		return string.char(value)
	end

	if type(value) ~= "string" or value == "" then
		return nil
	end

	local token = string.upper(value)

	if string.sub(token, 1, 4) == "KEY_" then
		token = string.sub(token, 5)
	end

	return token
end

local function lp_field_type(menu, ch)
	if not lp_field_allowed(menu, ch) or #(menu.lpFieldText or "") >= 48 then
		return false
	end

	if os ~= nil and os.clock ~= nil then
		local now = os.clock()

		if menu.lpLastChar == ch and now - (menu.lpLastCharAt or 0) < 0.12 then
			return true
		end

		menu.lpLastCharAt = now
	end

	menu.lpLastChar = ch
	menu.lpFieldText = (menu.lpFieldText or "") .. ch
	lp_field_paint(menu)
	return true
end

local function lp_field_key(event)
	local menu = lpMenu

	if (menu == nil or menu.lpFocusedField ~= true) and type(_G) == "table" and _G.lpPermissionsMenu ~= nil then
		menu = _G.lpPermissionsMenu
		lpMenu = menu
	end

	-- Only accept keystrokes while the textbox has been clicked/focused.
	if menu == nil or not menu.lpFocusedField or type(event) ~= "table" then
		return false
	end

	-- T7x key_shortcut often omits down / leaves buttonDown=false. Only reject
	-- an explicit boolean false on down.
	if event.down == false then
		return false
	end

	-- T7x delivers PC letters as gamepad_button + button=key_shortcut + key=F.
	local tokens = {
		lp_key_token(event.key),
		lp_key_token(event.keyName),
		lp_key_token(event.char),
		lp_key_token(event.character),
		lp_key_token(event.text),
		lp_key_token(event.keyCode),
		lp_key_token(event.which),
		lp_key_token(event.charCode)
	}

	if type(event.button) == "string" then
		local button = string.lower(event.button)

		-- key_shortcut is the routing tag, not the character.
		if button ~= "key_shortcut" and button ~= "secondary" and button ~= "primary"
			and button ~= "shoulderr" and button ~= "shoulderl"
			and button ~= "up" and button ~= "down" and button ~= "left" and button ~= "right" then
			tokens[#tokens + 1] = lp_key_token(event.button)
		end
	elseif type(event.button) == "number" and event.button >= 32 then
		tokens[#tokens + 1] = lp_key_token(event.button)
	end

	for i = 1, #tokens do
		local token = tokens[i]

		if token == "ESCAPE" or token == "ESC" then
			if lp_set_typing ~= nil then
				lp_set_typing(menu, false)
			else
				menu.lpFocusedField = false
				lp_field_paint(menu)
			end

			return true
		end

		if token == "BACKSPACE" or token == "BACK" or token == "DEL" or token == "DELETE" then
			local text = menu.lpFieldText or ""
			menu.lpFieldText = string.sub(text, 1, math.max(0, #text - 1))
			lp_field_paint(menu)
			return true
		end

		if token == "ENTER" or token == "RETURN" or token == "KP_ENTER" then
			lp_field_submit(menu)
			return true
		end

		if token == "PERIOD" then
			token = "."
		elseif token == "MINUS" or token == "KP_MINUS" then
			token = "-"
		elseif token == "UNDERLINE" or token == "UNDERSCORE" then
			token = "_"
		elseif token == "STAR" or token == "KP_STAR" or token == "ASTERISK" then
			token = "*"
		end

		if token ~= nil and #token == 1 and lp_field_type(menu, string.lower(token)) then
			return true
		end
	end

	return false
end

local function consider(menu, value, kind)
	local body = body_of(value)

	if body == nil then
		return
	end

	-- Compare body only. Gen-prefixed packets (12&… vs 13&…) must not rebuild
	-- the pane and wipe textbox focus / typed text.
	if kind == "sidebar" then
		if body == menu.lpLastSidebar then
			return
		end

		menu.lpLastSidebar = body
		menu.lpSidebar = body
		menu.lpRebuildRail()
	else
		if body == menu.lpLastDetail then
			return
		end

		menu.lpLastDetail = body
		menu.lpDetail = body
		menu.lpRebuildPane()
	end
end

local function pull(menu, controller)
	local ok, menuModel = pcall(function()
		return menu:getModel()
	end)

	if ok and menuModel ~= nil then
		consider(menu, read_child(menuModel, "sidebar"), "sidebar")
		consider(menu, read_child(menuModel, "detail"), "detail")
		consider(menu, read_child(menuModel, "title"), "sidebar")
		consider(menu, read_child(menuModel, "description"), "detail")
	end

	if Engine.GetModelForController ~= nil then
		local root = Engine.GetModelForController(controller)

		if root ~= nil then
			consider(menu, read_child(root, "LpPermissions.sidebar"), "sidebar")
			consider(menu, read_child(root, "LpPermissions.detail"), "detail")
			consider(menu, read_child(root, "sidebar"), "sidebar")
			consider(menu, read_child(root, "detail"), "detail")
		end
	end

	local sidebarDvar = nil
	local detailDvar = nil

	if Engine.DvarString ~= nil then
		local readOk, sidebar = pcall(Engine.DvarString, nil, "lp_ui_sidebar")
		local detailOk, detail = pcall(Engine.DvarString, nil, "lp_ui_detail")

		if readOk then
			sidebarDvar = sidebar
		end

		if detailOk then
			detailDvar = detail
		end
	end

	if sidebarDvar == nil and Engine.GetDvarString ~= nil then
		local readOk, sidebar = pcall(Engine.GetDvarString, "lp_ui_sidebar")
		local detailOk, detail = pcall(Engine.GetDvarString, "lp_ui_detail")

		if readOk then
			sidebarDvar = sidebar
		end

		if detailOk then
			detailDvar = detail
		end
	end

	consider(menu, sidebarDvar, "sidebar")
	consider(menu, detailDvar, "detail")
end

local function watch_model(menu, model, path, kind, create)
	if model == nil or menu.subscribeToModel == nil or Engine.GetModel == nil then
		return
	end

	local child = Engine.GetModel(model, path)

	if child == nil and create and Engine.CreateModel ~= nil then
		child = Engine.CreateModel(model, path)
	end

	if child == nil then
		return
	end

	menu:subscribeToModel(child, function(updated)
		consider(menu, Engine.GetModelValue(updated), kind)
	end)
end

local function track(menu, element)
	menu:addElement(element)
	menu.lpDynamic[#menu.lpDynamic + 1] = element
end

local function clear_dynamic(menu)
	if menu.lpDynamic == nil then
		return
	end

	for i = 1, #menu.lpDynamic do
		local element = menu.lpDynamic[i]

		if element ~= nil and element.close ~= nil then
			element:close()
		end
	end

	menu.lpDynamic = {}
end

local function send(menu, token)
	if Engine.SendMenuResponse == nil then
		return
	end

	local controller = menu.lpController

	if controller == nil then
		controller = 0
	end

	local names = { "FullScreenBlack" }

	for i = 1, #names do
		local ok = pcall(Engine.SendMenuResponse, controller, names[i], token)

		if not ok then
			pcall(Engine.SendMenuResponse, menu, names[i], token)
		end
	end
end

local function lp_mouse_off(element)
	if element == nil then
		return
	end

	if element.setHandleMouse ~= nil then
		pcall(element.setHandleMouse, element, false)
	end

	if element.setHandleMouseButton ~= nil then
		pcall(element.setHandleMouseButton, element, false)
	end

	if element.setHandleMouseMove ~= nil then
		pcall(element.setHandleMouseMove, element, false)
	end

	element.m_focusable = false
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

local function make_text(menu, x, y, w, h, label, red, green, blue)
	local text = LUI.UIText.new()

	text:setLeftRight(true, false, x, x + w)
	local top, height = fit_text(y, h)
	text:setTopBottom(true, false, top, top + height)
	text:setText(label)
	text:setRGB(red, green, blue)
	-- Labels must not steal clicks from buttons underneath / beside them.
	lp_mouse_off(text)

	if LUI.Alignment ~= nil and text.setAlignment ~= nil then
		pcall(function()
			text:setAlignment(LUI.Alignment.Left)
		end)
	end

	track(menu, text)
	return text
end

local function make_button(menu, controller, x, y, w, h, label, token, red, green, blue, textRed, textGreen, textBlue)
	local background = LUI.UIImage.new()

	background:setLeftRight(true, false, x, x + w)
	background:setTopBottom(true, false, y, y + h)
	background:setRGB(red, green, blue)
	background:setAlpha(1)
	lp_mouse_off(background)
	track(menu, background)
	make_text(menu, x + 12, y, w - 16, h, label, textRed, textGreen, textBlue)

	if token == nil then
		return
	end

	local button = LUI.UIButton.new(menu, controller)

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
	button.m_inputDisabled = false

	local function on_click()
		if os ~= nil and os.clock ~= nil then
			local now = os.clock()

			if menu.lpLastClickToken == token and now - (menu.lpLastClickAt or 0) < 0.18 then
				return true
			end

			menu.lpLastClickAt = now
			menu.lpLastClickToken = token
		end

		if lp_set_typing ~= nil then
			lp_set_typing(menu, false)
		else
			menu.lpFocusedField = false
		end

		if token == "exp:g" then
			menu.lpGroupsOpen = not menu.lpGroupsOpen
			menu.lpRebuildRail()
			-- Rail rebuild adds elements on top; refresh pane so detail stays clickable.
			menu.lpRebuildPane()
			return true
		end

		if token == "exp:u" then
			menu.lpUsersOpen = not menu.lpUsersOpen
			menu.lpRebuildRail()
			menu.lpRebuildPane()
			return true
		end

		send(menu, token)
		return true
	end

	button:registerEventHandler("button_action", on_click)
	button:registerEventHandler("leftclick_pressed", on_click)
	track(menu, button)
end

local function parse_sidebar(body)
	local parts = split_keep(body or "", ";")
	local groups = {}
	local users = {}

	if parts[2] ~= nil and parts[2] ~= "" then
		groups = split_keep(parts[2], ",")
	end

	if parts[3] ~= nil and parts[3] ~= "" then
		local rows = split_keep(parts[3], ",")

		for i = 1, #rows do
			local name, xuid = split_first(rows[i], "|")
			users[#users + 1] = { name = name, xuid = xuid }
		end
	end

	return parts[1] or "n", groups, users
end

local function rebuild_rail(menu, controller)
	if menu.lpRail ~= nil then
		for i = 1, #menu.lpRail do
			local element = menu.lpRail[i]

			if element ~= nil and element.close ~= nil then
				element:close()
			end
		end
	end

	menu.lpRail = {}
	local previous = menu.lpDynamic
	menu.lpDynamic = {}

	local selected, groups, users = parse_sidebar(menu.lpSidebar)
	local y = 64
	local mark = ">"

	if menu.lpGroupsOpen then
		mark = "v"
	end

	make_button(menu, controller, 12, y, 276, 28, mark .. "  GROUPS (" .. tostring(#groups) .. ")", "exp:g", 0.14, 0.15, 0.2, 0.93, 0.94, 0.96)
	y = y + 32

	if menu.lpGroupsOpen then
		for i = 1, #groups do
			local bgRed, bgGreen, bgBlue = 0.1, 0.11, 0.15
			local textRed, textGreen, textBlue = 0.82, 0.84, 0.88

			if selected == "g:" .. tostring(i - 1) then
				bgRed, bgGreen, bgBlue = 0.12, 0.4, 0.24
				textRed, textGreen, textBlue = 1, 1, 1
			end

			make_button(menu, controller, 12, y, 276, 24, "    " .. groups[i], "sel:g:" .. tostring(i - 1), bgRed, bgGreen, bgBlue, textRed, textGreen, textBlue)
			y = y + 26
		end
	end

	mark = ">"

	if menu.lpUsersOpen then
		mark = "v"
	end

	make_button(menu, controller, 12, y, 276, 28, mark .. "  USERS (" .. tostring(#users) .. ")", "exp:u", 0.14, 0.15, 0.2, 0.93, 0.94, 0.96)
	y = y + 32

	if menu.lpUsersOpen then
		for i = 1, #users do
			local bgRed, bgGreen, bgBlue = 0.1, 0.11, 0.15
			local textRed, textGreen, textBlue = 0.82, 0.84, 0.88

			if selected == "u:" .. tostring(i - 1) then
				bgRed, bgGreen, bgBlue = 0.12, 0.4, 0.24
				textRed, textGreen, textBlue = 1, 1, 1
			end

			make_button(menu, controller, 12, y, 276, 24, "    " .. users[i].name, "sel:u:" .. tostring(i - 1), bgRed, bgGreen, bgBlue, textRed, textGreen, textBlue)
			y = y + 26

			if y > 680 then
				break
			end
		end
	end

	menu.lpRail = menu.lpDynamic
	menu.lpDynamic = previous
end

local function rebuild_pane(menu, controller)
	if menu.lpPane ~= nil then
		for i = 1, #menu.lpPane do
			local element = menu.lpPane[i]

			if element ~= nil and element.close ~= nil then
				element:close()
			end
		end
	end

	menu.lpPane = {}
	local previous = menu.lpDynamic
	menu.lpDynamic = {}
	local body = menu.lpDetail or ""
	local parts = split_keep(body, "~")
	local title = parts[1]
	local was_typing = menu.lpFocusedField
	local saved_text = menu.lpFieldText or ""

	if title == nil or title == "" then
		title = "Permissions"
	end

	local sub = parts[2]

	if sub == nil or sub == "" then
		sub = "Choose a group or user from the side bar"
	end

	make_text(menu, 320, 64, 760, 32, title, 1, 1, 1)
	make_text(menu, 320, 96, 900, 24, sub, 0.7, 0.74, 0.78)

	local y = 140
	local typing_page = title == "Add permission" or title == "Create group"

	menu.lpFieldLabel = nil
	menu.lpFieldBg = nil
	menu.lpFieldElement = nil
	menu.lpFieldNodes = false

	if not typing_page then
		menu.lpFieldText = ""
		menu.lpFocusedField = false
	end

	if typing_page then
		menu.lpFieldText = saved_text
		menu.lpFieldNodes = title == "Add permission"
		menu.lpFieldHint = "shop.buy"

		if title == "Create group" then
			menu.lpFieldHint = "group name"
		end

		local background = LUI.UIImage.new()

		background:setLeftRight(true, false, 320, 960)
		background:setTopBottom(true, false, y, y + 32)
		background:setRGB(0.16, 0.32, 0.22)
		background:setAlpha(1)
		lp_mouse_off(background)
		track(menu, background)
		menu.lpFieldBg = background
		menu.lpFieldLabel = make_text(menu, 332, y, 600, 32, "_", 1, 1, 1)

		local field = LUI.UIButton.new(menu, controller)

		field:setLeftRight(true, false, 320, 960)
		field:setTopBottom(true, false, y, y + 32)
		field:setHandleMouse(true)

		if field.setHandleMouseButton ~= nil then
			pcall(field.setHandleMouseButton, field, true)
		end

		if field.setHandleMouseMove ~= nil then
			pcall(field.setHandleMouseMove, field, true)
		end

		-- BO3 only dispatches keydown down the active focus chain.
		if field.makeFocusable ~= nil then
			pcall(field.makeFocusable, field)
		end

		field.m_focusable = true
		field.m_inputDisabled = false

		if field.setActive ~= nil then
			pcall(field.setActive, field, true)
		end

		menu.lpFieldElement = field

		-- Focus only after an explicit click on the box.
		local function focus_field()
			lp_set_typing(menu, true)
		end

		field:registerEventHandler("button_action", focus_field)
		field:registerEventHandler("leftclick_pressed", focus_field)
		field:registerEventHandler("mouseenter", function()
			-- hover only; do not focus until click
		end)

		local function on_field_key(element, event)
			if type(event) ~= "table" then
				return
			end

			if event.name == nil or event.name == "" then
				event.name = "keydown"
			end

			if event.down == false then
				return
			end

			-- Do not auto-focus from key events. Click required.
			if lp_field_key(event) then
				return true
			end
		end

		-- T7x PC letters arrive as gamepad_button + key_shortcut.
		local key_names = {
			"keydown", "key_down", "key_char", "char", "character",
			"raw_char", "rawkeydown", "text", "key", "gamepad_button"
		}

		for i = 1, #key_names do
			field:registerEventHandler(key_names[i], on_field_key)
		end

		track(menu, field)

		-- Keep focus + typed text across same-page rebuilds.
		if was_typing then
			lp_set_typing(menu, true)
		else
			menu.lpFocusedField = false
			lp_field_paint(menu)
		end

		make_text(menu, 320, y + 36, 640, 22, "Click the box, then type. Enter submits", 0.55, 0.6, 0.64)
		y = y + 64
	elseif was_typing then
		lp_set_typing(menu, false)
	end

	for i = 3, #parts do
		local id, label = split_first(parts[i], "|")

		if label == nil or label == "" then
			label = id
		end

		if id ~= nil and id ~= "" then
			make_button(menu, controller, 320, y, 640, 30, label, "act:" .. id, 0.16, 0.17, 0.22, 0.92, 0.93, 0.95)
			y = y + 34

			if y > 680 then
				break
			end
		end
	end

	menu.lpPane = menu.lpDynamic
	menu.lpDynamic = previous
end

LUI.createMenu.LpPermissions = function(controller)
	local menu = CoD.Menu.NewForUIEditor("LpPermissions")

	menu.soundSet = "default"
	menu:setOwner(controller)
	menu:setLeftRight(true, true, 0, 0)
	menu:setTopBottom(true, true, 0, 0)
	menu.menuName = "lp_permissions"
	menu.lpController = controller
	menu.anyControllerAllowed = true
	menu.disablePopupOpenCloseAnim = true

	if menu.setHandleMouse ~= nil then
		pcall(menu.setHandleMouse, menu, true)
	end

	if menu.setHandleMouseMove ~= nil then
		pcall(menu.setHandleMouseMove, menu, true)
	end

	if menu.setHandleMouseButton ~= nil then
		pcall(menu.setHandleMouseButton, menu, true)
	end

	if Engine.CreateModel ~= nil and Engine.GetModelForController ~= nil then
		menu.buttonModel = Engine.CreateModel(Engine.GetModelForController(controller), "LpPermissions.buttonPrompts")
	end

	menu.lpGroupsOpen = false
	menu.lpUsersOpen = false
	menu.lpDynamic = {}
	menu.lpRail = {}
	menu.lpPane = {}
	menu.lpSidebar = ""
	menu.lpDetail = ""
	menu.lpLastSidebar = ""
	menu.lpLastDetail = ""
	menu.lpFieldElement = nil

	local shade = LUI.UIImage.new()

	shade:setLeftRight(true, true, 0, 0)
	shade:setTopBottom(true, true, 0, 0)
	shade:setRGB(0.04, 0.045, 0.07)
	shade:setAlpha(0.96)
	lp_mouse_off(shade)
	menu:addElement(shade)

	local rail = LUI.UIImage.new()

	rail:setLeftRight(true, false, 0, 300)
	rail:setTopBottom(true, true, 0, 0)
	rail:setRGB(0.07, 0.075, 0.1)
	rail:setAlpha(1)
	lp_mouse_off(rail)
	menu:addElement(rail)

	local title = LUI.UIText.new()

	title:setLeftRight(true, false, 16, 420)
	title:setTopBottom(true, false, 14, 44)
	title:setText("Permissions")
	title:setRGB(1, 1, 1)
	lp_mouse_off(title)
	menu:addElement(title)

	make_button(menu, controller, 1100, 14, 150, 32, "Close", "close", 0.45, 0.78, 0.22, 0.05, 0.08, 0.05)

	-- make_button tracked the close button as dynamic. Keep the chrome above rebuilds.
	menu.lpDynamic = {}

	menu.lpRebuildRail = function()
		rebuild_rail(menu, controller)
	end

	menu.lpRebuildPane = function()
		rebuild_pane(menu, controller)
	end

	menu.lpRebuildRail()
	menu.lpRebuildPane()

	local ok, menuModel = pcall(function()
		return menu:getModel()
	end)

	if ok then
		watch_model(menu, menuModel, "sidebar", "sidebar", false)
		watch_model(menu, menuModel, "detail", "detail", false)
		watch_model(menu, menuModel, "title", "sidebar", false)
		watch_model(menu, menuModel, "description", "detail", false)
	end

	if Engine.GetModelForController ~= nil then
		local root = Engine.GetModelForController(controller)

		watch_model(menu, root, "LpPermissions.sidebar", "sidebar", true)
		watch_model(menu, root, "LpPermissions.detail", "detail", true)
	end

	if LUI.UITimer ~= nil and LUI.UITimer.new ~= nil then
		local timerOk, timer = pcall(LUI.UITimer.new, 100, "lp_poll", false, menu)

		if timerOk and timer ~= nil then
			menu:addElement(timer)
			menu:registerEventHandler("lp_poll", function()
				pull(menu, controller)
			end)
		end
	end

	if menu.AddButtonCallbackFunction ~= nil and Enum ~= nil and Enum.LUIButton ~= nil then
		pcall(function()
			menu:AddButtonCallbackFunction(menu, controller, Enum.LUIButton.LUI_KEY_XBB_PSCIRCLE, nil, function()
				if menu.lpFocusedField then
					lp_set_typing(menu, false)
					return true
				end

				send(menu, "close")
				return true
			end, function()
				return true
			end, false)
		end)
	end

	local function on_key(element, event)
		if type(event) ~= "table" then
			return
		end

		if event.name == nil or event.name == "" then
			event.name = "keydown"
		end

		local handled = lp_field_key(event)

		if handled then
			return true
		end
	end

	local key_names = {
		"keydown", "key_down", "key_char", "char", "character",
		"raw_char", "rawkeydown", "text", "key"
	}

	for i = 1, #key_names do
		menu:registerEventHandler(key_names[i], on_key)
	end

	-- Default CoD.Menu navigation eats Enter / Backspace / arrows before keydown.
	-- Register AFTER AddButtonCallbackFunction so CoD.Menu.HandleGamepadButton
	-- does not overwrite this handler (lp_bind_text_keys removed for that reason).
	menu:registerEventHandler("gamepad_button", function(element, event)
		if menu.lpFocusedField then
			if lp_field_key(event) then
				return true
			end

			return true
		end
	end)

	if menu.setActive ~= nil then
		pcall(menu.setActive, menu, true)
	end

	-- Parent menu must be focusable or UIRootFull skips it during keyboard traversal.
	if menu.makeFocusable ~= nil then
		pcall(menu.makeFocusable, menu)
	end

	menu.m_focusable = true
	menu.m_inputDisabled = false

	menu:processEvent({
		name = "menu_loaded",
		controller = controller
	})

	menu:processEvent({
		name = "menu_opened",
		controller = controller
	})

	menu:processEvent({
		name = "gain_focus",
		controller = controller
	})

	send(menu, "ready")
	-- OpenLUIMenu creates this instance; bind it so LP|OPEN / root keys use the same one.
	lp_bind_menu(menu)

	if lp_mouse ~= nil then
		lp_mouse(controller, true)
	end

	return menu
end

local lpHooked = false
local lpParts = { SB = {}, DT = {} }
local lpGen = { SB = nil, DT = nil }

local function lp_payload(msg)
	if type(msg) ~= "string" then
		return nil
	end

	local start = 1

	if string.sub(msg, 1, 1) == "^" and #msg >= 3 then
		start = 3
	end

	if string.sub(msg, start, start + 2) ~= "LP|" then
		return nil
	end

	return string.sub(msg, start + 3)
end

local function lp_root_mouse(on)
	if LUI.roots == nil then
		return
	end

	local roots = { LUI.roots.UIRoot0, LUI.roots.UIRootFull }

	for i = 1, #roots do
		local root = roots[i]

		if root ~= nil then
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
end

lp_mouse = function(controller, on)
	-- LockInput is what stops CL_MouseEvent / game binds and routes
	-- mouse + keyboard to LUI. SetUIActive alone is not enough on T7x.
	if Engine.SetUIActive ~= nil then
		pcall(Engine.SetUIActive, controller, on)
	end

	lp_root_mouse(on)

	if Engine.SetMouseCursor ~= nil then
		pcall(Engine.SetMouseCursor, controller, on)
	end

	if Engine.LockInput ~= nil then
		pcall(Engine.LockInput, controller, on)
	end
end

lp_set_typing = function(menu, on)
	if menu == nil then
		return
	end

	-- Always point lpMenu at the instance the player actually clicked.
	lp_bind_menu(menu)

	local controller = menu.lpController

	if controller == nil then
		controller = 0
	end

	menu.lpFocusedField = on and true or false

	local field = menu.lpFieldElement

	if field ~= nil then
		if on then
			if field.makeFocusable ~= nil then
				pcall(field.makeFocusable, field)
			end

			field.m_focusable = true

			if field.setActive ~= nil then
				pcall(field.setActive, field, true)
			end

			field:processEvent({
				name = "gain_focus",
				controller = controller
			})
		else
			field:processEvent({
				name = "lose_focus",
				controller = controller
			})
		end
	end

	if menu.lpFieldLabel ~= nil then
		lp_field_paint(menu)
	end
end

local function lp_find_existing_menu()
	if lpMenu ~= nil then
		return lpMenu
	end

	if type(_G) == "table" and _G.lpPermissionsMenu ~= nil then
		lpMenu = _G.lpPermissionsMenu
		return lpMenu
	end

	if LUI.roots == nil then
		return nil
	end

	local roots = { LUI.roots.UIRootFull, LUI.roots.UIRoot0 }

	for i = 1, #roots do
		local root = roots[i]

		if root ~= nil and root.getChildById ~= nil then
			local ok, child = pcall(root.getChildById, root, "LpPermissions")

			if ok and child ~= nil then
				return child
			end
		end

		-- Walk first-level children looking for our menu.
		if root ~= nil and root.getFirstChild ~= nil then
			local ok, child = pcall(root.getFirstChild, root)

			while ok and child ~= nil do
				if child.menuName == "lp_permissions" or child.id == "LpPermissions" then
					return child
				end

				if child.getNextSibling ~= nil then
					ok, child = pcall(child.getNextSibling, child)
				else
					break
				end
			end
		end
	end

	return nil
end

local function lp_close()
	local controller = 0

	if lpMenu ~= nil and lpMenu.lpController ~= nil then
		controller = lpMenu.lpController
	end

	lp_mouse(controller, false)

	local menu = lpMenu
	lp_bind_menu(nil)

	if menu ~= nil and menu.close ~= nil then
		pcall(function()
			menu:close()
		end)
	end
end

local function lp_open()
	local existing = lp_find_existing_menu()

	if existing ~= nil then
		lp_bind_menu(existing)
		send(existing, "ready")
		lp_mouse(existing.lpController or 0, true)
		return
	end

	if LUI.createMenu.LpPermissions == nil then
		return
	end

	local root = nil

	if LUI.roots ~= nil then
		root = LUI.roots.UIRootFull or LUI.roots.UIRoot0
	end

	if root == nil then
		return
	end

	-- UIRootFull has no :openMenu. Engine.OpenMenu is GSC-only.
	-- Create the menu, attach it, then fire opened/focus so LUI routes input.
	local menu = LUI.createMenu.LpPermissions(0)

	if menu == nil then
		return
	end

	if root.addMenu ~= nil then
		pcall(root.addMenu, root, menu)
	elseif root.addElement ~= nil then
		pcall(root.addElement, root, menu)
	end

	menu:processEvent({
		name = "menu_opened",
		controller = 0
	})
	menu:processEvent({
		name = "gain_focus",
		controller = 0
	})

	lp_bind_menu(menu)
	lp_mouse(0, true)
end

local function lp_apply(kind, text)
	if lpMenu == nil then
		return
	end

	if kind == "SB" then
		consider(lpMenu, text, "sidebar")
	elseif kind == "DT" then
		consider(lpMenu, text, "detail")
	end
end

local function lp_take(body)
	local kind, rest = split_first(body, "|")

	if kind == "OPEN" then
		lp_open()
		return
	end

	if kind == "CLOSE" then
		lp_close()
		return
	end

	if kind ~= "SB" and kind ~= "DT" then
		return
	end

	local gen, rest2 = split_first(rest, "|")
	local frac, payload = split_first(rest2, "|")
	local indexText, totalText = split_first(frac, "/")
	local index = tonumber(indexText)
	local total = tonumber(totalText)

	if index == nil or total == nil or index < 1 or total < 1 or index > total then
		return
	end

	if lpGen[kind] ~= gen then
		lpGen[kind] = gen
		lpParts[kind] = {}
	end

	lpParts[kind][index] = payload or ""
	local joined = ""

	for i = 1, total do
		if lpParts[kind][i] == nil then
			return
		end

		joined = joined .. lpParts[kind][i]
	end

	lp_apply(kind, joined)
end

local function lp_hook_text()
	if lpHooked or LUI.UIText == nil or LUI.UIText.setText == nil then
		return
	end

	lpHooked = true
	LUI.UIText._lpHooked = true
	local origSetText = LUI.UIText.setText

	LUI.UIText.setText = function(element, text, ...)
		if type(text) == "string" then
			local idx = string.find(text, "LP|", 1, true)

			if idx ~= nil and idx <= 6 then
				lp_take(string.sub(text, idx + 3))
				return origSetText(element, "", ...)
			end
		end

		return origSetText(element, text, ...)
	end
end

local function lp_hook_root(root)
	if root == nil or root.processEvent == nil or root._lpEventHooked then
		return
	end

	root._lpEventHooked = true
	local origProcess = root.processEvent

	root.processEvent = function(self, event)
		local handled = lp_field_key(event)

		if handled then
			return true
		end

		if type(event) == "table" and (event.name == "obituary" or event.name == "game_message") then
			local raw = event.message or event.text or ""

			if type(raw) == "string" then
				local idx = string.find(raw, "LP|", 1, true)

				if idx ~= nil and idx <= 6 then
					lp_take(string.sub(raw, idx + 3))
					return true
				end
			end
		end

		return origProcess(self, event)
	end
end

lp_hook_text()

if LUI.roots ~= nil then
	lp_hook_root(LUI.roots.UIRoot0)
	lp_hook_root(LUI.roots.UIRootFull)
end
