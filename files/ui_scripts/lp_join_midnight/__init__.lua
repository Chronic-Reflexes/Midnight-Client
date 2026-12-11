-- "JOIN THE MIDNIGHT" button on the main menu. It connects straight to the server.
-- Install: <game>\boiii\ui_scripts\lp_join_midnight\__init__.lua
-- Change SERVER if the address or port ever changes.

local SERVER = "ca1-gs1.midnighthostingsolutions.com:25572"
local LABEL = "^5JOIN THE MIDNIGHT"

if Engine.GetCurrentMap() ~= "core_frontend" then
	return
end

if CoD == nil or CoD.LobbyButtons == nil or CoD.LobbyMenus == nil or CoD.LobbyMenus.AddButtonsForTarget == nil then
	return
end

CoD.LobbyButtons.JOIN_MIDNIGHT = {
	stringRef = LABEL,
	action = function(self, element, controller, param, menu)
		Engine.Exec(controller, "connect " .. SERVER)
	end,
	customId = "btnJoinMidnight"
}

local function has_button(buttons)
	for _, item in pairs(buttons) do
		if item.customId == "btnJoinMidnight" then
			return true
		end
	end

	return false
end

local previous = CoD.LobbyMenus.AddButtonsForTarget

CoD.LobbyMenus.AddButtonsForTarget = function(controller, id)
	local result = previous(controller, id)

	if result ~= nil and LobbyData ~= nil and LobbyData.UITargets ~= nil and LobbyData.UITargets.UI_MODESELECT ~= nil
		and id == LobbyData.UITargets.UI_MODESELECT.id and not has_button(result) then
		table.insert(result, 1, {
			optionDisplay = LABEL,
			action = CoD.LobbyButtons.JOIN_MIDNIGHT.action,
			param = nil,
			customId = "btnJoinMidnight",
			isLargeButton = false,
			isLastButtonInGroup = false,
			disabled = false,
			selected = false
		})
	end

	return result
end
