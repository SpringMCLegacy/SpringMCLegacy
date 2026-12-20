-- Effects that belong to a unit for its whole life, drawn by LuaRules
-- (LuaRules/Gadgets/fx_emitSfx.lua). unitDefName -> list of
-- {fx = <effect name in fx_emit_fxs.lua>, piece = <piece name>, opts = <optional overrides>}.
--
-- The aerofighter exhaust jets, wingtip contrails and dropship fin trails moved here
-- from LuaUI/Configs/lupsUnitFXs.lua when jets and ribbons went GL4. Exhaust pieces
-- are named exhaust1..N with the big ones first.

local numExhausts = {
	corsair     = { big = 3, small = 2 },
	sparrowhawk = { big = 2, small = 2 },
	bashkir_p   = { big = 2, small = 0 },
	sulla       = { big = 2, small = 0 },
	lightning   = { big = 1, small = 2 },
	stuka       = { big = 1, small = 2 },
}

local function AeroJets(model)
	local counts = numExhausts[model]
	local list = {}
	for i = 1, counts.big do
		list[#list + 1] = { fx = "aero_exhaust_big", piece = "exhaust" .. i }
	end
	for i = 1, counts.small do
		list[#list + 1] = { fx = "aero_exhaust_small", piece = "exhaust" .. (counts.big + i) }
	end
	-- wingtip contrails
	list[#list + 1] = { fx = "unit_ribbon", piece = "lwingtip", opts = { width = 1, size = 8 } }
	list[#list + 1] = { fx = "unit_ribbon", piece = "rwingtip", opts = { width = 1, size = 8 } }
	return list
end

local function Ribbon(piece, width, size)
	return { fx = "unit_ribbon", piece = piece, opts = { width = width, size = size } }
end

-- fin and nose trails
local leopard = {
	Ribbon("fin1", 4, 12), Ribbon("fin2", 4, 12),
	Ribbon("fin3", 2, 8),  Ribbon("fin4", 2, 8),
	Ribbon("nose1", 6, 6), Ribbon("nose22", 6, 6),
}
local avenger = {
	Ribbon("fin1", 4, 12), Ribbon("fin2", 4, 12),
	Ribbon("fin3", 2, 8),  Ribbon("fin4", 2, 8),
	Ribbon("root1", 6, 6), Ribbon("root2", 6, 6),
}

local unitFXs = {}

local sideData = VFS.Include("gamedata/sidedata.lua")
for _, data in pairs(sideData) do
	local side = data.shortName:lower()
	unitFXs[side .. "_dropship_leopard"] = leopard
	if data.techBase == "IS" then
		unitFXs[side .. "_avenger"] = avenger
		unitFXs[side .. "_corsair"] = AeroJets("corsair")
		unitFXs[side .. "_sparrowhawk"] = AeroJets("sparrowhawk")
		-- variants exist only for some IS sides; names that don't exist are skipped
		unitFXs[side .. "_lightning_ltng15"] = AeroJets("lightning")
		unitFXs[side .. "_lightning_ltng16d"] = AeroJets("lightning")
		unitFXs[side .. "_lightning_ltng16l"] = AeroJets("lightning")
		unitFXs[side .. "_lightning_ltng16s"] = AeroJets("lightning")
		unitFXs[side .. "_stuka_stud6"] = AeroJets("lightning") -- as before: the stuka used the lightning layout
	elseif data.techBase == "CL" then
		unitFXs[side .. "_bashkir_p"] = AeroJets("bashkir_p")
		unitFXs[side .. "_sulla"] = AeroJets("sulla")
	end
end

-- ECM bubbles (were LUPS ShieldSphere + ShieldJitter in LuaUI/Configs/lupsUnitFXs.lua)
for name, unitDef in pairs(UnitDefNames) do
	if unitDef.customParams.ecm then
		local size = 500
		if name == "outpost_ewar" then
			size = 1000
		elseif name == "narc_ecm" then
			size = 150
		end
		local list = unitFXs[name] or {}
		list[#list + 1] = { fx = "ecm_bubble", opts = { size = size } }
		unitFXs[name] = list
	end
end

return unitFXs
