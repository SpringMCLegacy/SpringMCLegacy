function widget:GetInfo()
	return {
		name      = "MC:L - Center camera",
		desc      = "Centers camera on your command unit on game start",
		author    = "Gnome, FLOZi (C Lawrence)",
		date      = "June 2008, Jan 2014",
		license   = "Public domain",
		layer     = -5,
		enabled   = true  --  loaded by default?
	}
end


function widget:UnitCreated(unitID, unitDefID)
	local unitDef = UnitDefs[unitDefID]
	if unitDef.name:find("dropzone") then
		local x,y,z = Spring.GetUnitPosition(unitID)
		-- select the beacon it stands on (mcl_gui_outpost_menu.lua adds the outpost slots)
		for _, nearID in ipairs(Spring.GetUnitsInCylinder(x, z, 20, Spring.GetUnitTeam(unitID))) do
			if Spring.GetUnitDefID(nearID) == UnitDefNames["beacon"].id then Spring.SelectUnitArray({nearID}) end
		end
		Spring.GiveOrderToUnit(unitID, Spring.GetGameRulesParam("CMD_MENU_FAST"), {}, {})
		Spring.SetCameraTarget(x,y,z)
		widgetHandler:RemoveWidget()
	end
end