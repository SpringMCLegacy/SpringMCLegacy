local modOptions = Spring.GetModOptions()
if not modOptions.startcbills then -- load via file
	local raw = VFS.Include("modoptions.lua", nil, VFS.ZIP)
	for i, v in ipairs(raw) do
		if v.type ~= "section" then
			modOptions[v.key] = v.def
		end
	end
end
local START_TONNAGE	 = modOptions.starttonnage
local TONNAGE_MULT = modOptions.tonnagemult

local Leopard = DropShip:New{
	name				= "Leopard",
	iconType			= "leopard",
	maxDamage			= 20000,
	buildPic			= "Dropship_Leopard.png", 

	weapons 		= {	
		-- turret
		[1] = {
			name	= "PPC",
			maxAngleDif = 280,
		},
		[2] = {
			name	= "PPC",
			maxAngleDif = 280,
			SlaveTo = 1,
		},
		[3] = {
			name	= "LBL",
			maxAngleDif = 280,
			SlaveTo = 1,
		},
		[4] = {
			name	= "LBL",
			maxAngleDif = 280,
			SlaveTo = 1,
		},
		-- nose
		[5] = {
			name	= "LBL",
			maxAngleDif = 45,
		},
		[6] = {
			name	= "MBL",
			maxAngleDif = 45,
		},
		[7] = {
			name	= "MBL",
			maxAngleDif = 45,
		},
		-- right wing
		[8] = {
			name	= "LBL",
			maxAngleDif = 45,
		},
		[9] = {
			name	= "ERMBL",
			maxAngleDif = 45,
		},
		--left wing
		[10] = {
			name	= "LBL",
			maxAngleDif = 45,
		},
		[11] = {
			name	= "ERMBL",
			maxAngleDif = 45,
		},
		--rear
		[12] = {
			name	= "MBL",
			mainDir = "0 0 -1",
			maxAngleDif = 45,
		},
		[13] = {
			name	= "MBL",
			mainDir = "0 0 -1",
			maxAngleDif = 45,
		},
		--lrms
		[14] = {
			name	= "LRM20",
			mainDir = "0 0 1",
			maxAngleDif = 45,
		},
		[15] = {
			name	= "LRM20",
			mainDir = "0 0 1",
			maxAngleDif = 45,
		},
		[16] = { -- turret
			name	= "LRM20",
			mainDir = "0 0 1",
			maxAngleDif = 280,
			SlaveTo = 1,
		},
	},
		
	customparams = {
		mechcapacity	= 4, -- Mechs it can hold for repairs, those it brings from orbit count too
		radialdist		= 3000,
		maxtonnage		= START_TONNAGE * TONNAGE_MULT,
		cooldown		= 20 * 30,
		minpitches		= {
			[1]				= -math.rad(7),
			[2]				= -math.rad(7),
			[3]				= 0,
			[4]				= 0,
		},
	},	
}

local Union = DropShip:New{
	name              	= "Union Class Dropship",
	iconType			= "union",
	maxDamage			= 40000,
	buildPic			= "Dropship_Union.png", 

	weapons 		= {	
		-- LBLs
		[1] = {
			name	= "LPL",
			mainDir = "0 0 1",
			maxAngleDif = 90,
		},
		[2] = {
			name	= "LPL",
			mainDir = "0 0 1",
			maxAngleDif = 90,
			slaveTo = 1,
		},
		[3] = {
			name	= "LPL",
			mainDir = "-1 0 0",
			maxAngleDif = 90,
		},
		[4] = {
			name	= "LPL",
			mainDir = "-1 0 0",
			maxAngleDif = 90,
			slaveTo = 3,
		},
		[5] = {
			name	= "LPL",
			mainDir = "0 0 -1",
			maxAngleDif = 90,
		},
		[6] = {
			name	= "LPL",
			mainDir = "0 0 -1",
			maxAngleDif = 90,
			slaveTo = 5,
		},
		[7] = {
			name	= "LPL",
			mainDir = "1 0 0",
			maxAngleDif = 90,
		},
		[8] = {
			name	= "LPL",
			mainDir = "1 0 0",
			maxAngleDif = 90,
			slaveTo = 7,
		},
		-- ERMBLs
		[9] = {
			name	= "ERMBL",
			mainDir = "1 -0.5 1",
			maxAngleDif = 90,
		},
		[10] = {
			name	= "ERMBL",
			mainDir = "1 -0.5 1",
			maxAngleDif = 90,
			slaveTo = 9,
		},
		[11] = {
			name	= "ERMBL",
			mainDir = "1 -0.5 -1",
			maxAngleDif = 90,
		},
		[12] = {
			name	= "ERMBL",
			mainDir = "1 -0.5 -1",
			maxAngleDif = 90,
			slaveTo = 11,
		},
		[13] = {
			name	= "ERMBL",
			mainDir = "-1 -0.5 -1",
			maxAngleDif = 90,
		},
		[14] = {
			name	= "ERMBL",
			mainDir = "-1 -0.5 -1",
			maxAngleDif = 90,
			slaveTo = 13,
		},
		[15] = {
			name	= "ERMBL",
			mainDir = "-1 -0.5 1",
			maxAngleDif = 90,
		},
		[16] = {
			name	= "ERMBL",
			mainDir = "-1 0 1",
			maxAngleDif = 90,
			slaveTo = 15,
		},
		-- PPCs
		[17] = {
			name	= "PPC",
			mainDir = "1 -0.5 1",
			maxAngleDif = 90,
		},
		[18] = {
			name	= "PPC",
			mainDir = "1 -0.5 1",
			maxAngleDif = 90,
			slaveTo = 17,
		},
		[19] = {
			name	= "PPC",
			mainDir = "1 -0.5 -1",
			maxAngleDif = 90,
		},
		[20] = {
			name	= "PPC",
			mainDir = "1 -0.5 -1",
			maxAngleDif = 90,
			slaveTo = 19,
		},
		[21] = {
			name	= "PPC",
			mainDir = "-1 -0.5 -1",
			maxAngleDif = 90,
		},
		[22] = {
			name	= "PPC",
			mainDir = "-1 -0.5 -1",
			maxAngleDif = 90,
			slaveTo = 21,
		},
		[23] = {
			name	= "PPC",
			mainDir = "-1 -0.5 1",
			maxAngleDif = 90,
		},
		[24] = {
			name	= "PPC",
			mainDir = "-1 0 1",
			maxAngleDif = 90,
			slaveTo = 23,
		},
		-- LRM-15s
		[25] = {
			name	= "LRM15",
			mainDir = "0 0 1",
			maxAngleDif = 90,
		},
		[26] = {
			name	= "LRM15",
			mainDir = "1 0 0",
			maxAngleDif = 90,
		},
		[27] = {
			name	= "LRM15",
			mainDir = "0 0 -1",
			maxAngleDif = 90,
		},
		[28] = {
			name	= "LRM15",
			mainDir = "-1 0 0",
			maxAngleDif = 90,
		},
		[29] = {
			name = "LAMS",
			mainDir = "0 1 0", -- straight up
			maxAngleDif = 175,
		}
	},
	
	customparams = {
		mechcapacity	= 8, -- Mechs it can hold for repairs, those it brings from orbit count too
		maxtonnage		= (START_TONNAGE + 350) * TONNAGE_MULT,
		cooldown		= 30 * 30, -- 30s, time before the dropship has regained orbit, refuelled etc ready to drop again
		-- droptime
		normaltex		= "unittextures/normals/Union_Normals.dds",
	},
}

local Overlord = DropShip:New{
	name              	= "Overlord Class Dropship",
	iconType			= "overlord",
	maxDamage			= 60000,
	buildPic			= "Dropship_Overlord.png", 
	
		weapons 		= {	
		[1] = {
			name	= "QuadERPPC",
		},
		[2] = {
			name	= "UAC10",
			mainDir = "1 0 1",
			maxAngleDif = 170,
		},
		[3] = {
			name	= "UAC10",
			mainDir = "1 0 1",
			maxAngleDif = 170,
			slaveTo = 2,
		},
		[4] = {
			name	= "UAC10",
			mainDir = "-1 0 -1",
			maxAngleDif = 170,
		},
		[5] = {
			name	= "UAC10",
			mainDir = "-1 0 -1",
			maxAngleDif = 170,
			slaveTo = 4,
		},
		-- emitter 6
		[6] = {
			name	= "LBL",
			mainDir = "0 0 1",
			maxAngleDif = 90,
		},
		[7] = {
			name	= "LBL",
			mainDir = "0 0 1",
			maxAngleDif = 90,
			slaveTo =7,
		},
		[8] = {
			name	= "LBL",
			mainDir = "0 0 1",
			maxAngleDif = 90,
			slaveTo =7,
		},
		[9] = {
			name	= "LBL",
			mainDir = "0 0 1",
			maxAngleDif = 90,
			slaveTo =7,
		},
		-- emitter 10
		[10] = {
			name	= "LBL",
			mainDir = "1 0 0",
			maxAngleDif = 90,
		},
		[11] = {
			name	= "LBL",
			mainDir = "1 0 0",
			maxAngleDif = 90,
			slaveTo =10,
		},
		[12] = {
			name	= "LBL",
			mainDir = "1 0 0",
			maxAngleDif = 90,
			slaveTo =10,
		},
		[13] = {
			name	= "LBL",
			mainDir = "1 0 0",
			maxAngleDif = 90,
			slaveTo =10,
		},
		-- emitter 14
		[14] = {
			name	= "LBL",
			mainDir = "0 0 -1",
			maxAngleDif = 90,
		},
		[15] = {
			name	= "LBL",
			mainDir = "0 0 -1",
			maxAngleDif = 90,
			slaveTo =14,
		},
		[16] = {
			name	= "LBL",
			mainDir = "0 0 -1",
			maxAngleDif = 90,
			slaveTo =14,
		},
		[17] = {
			name	= "LBL",
			mainDir = "0 0 -1",
			maxAngleDif = 90,
			slaveTo =14,
		},
		-- emitter 18
		[18] = {
			name	= "LBL",
			mainDir = "-1 0 0",
			maxAngleDif = 90,
		},
		[19] = {
			name	= "LBL",
			mainDir = "-1 0 0",
			maxAngleDif = 90,
			slaveTo =18,
		},
		[20] = {
			name	= "LBL",
			mainDir = "-1 0 0",
			maxAngleDif = 90,
			slaveTo =18,
		},
		[21] = {
			name	= "LBL",
			mainDir = "-1 0 0",
			maxAngleDif = 90,
			slaveTo =18,
		},
		[22] = {
			name	= "LRM20",
			mainDir = "0 0 1",
			maxAngleDif = 120,
		},
		[23] = {
			name	= "LRM20",
			mainDir = "-1 0 0",
			maxAngleDif = 120,
		},
		[24] = {
			name	= "LRM20",
			mainDir = "0 0 -1",
			maxAngleDif = 120,
		},
		[25] = {
			name	= "LRM20",
			mainDir = "1 0 0",
			maxAngleDif = 120,
		},
		-- front blister [[x y 1]] WORKING
		[26] = { -- top
			name	= "MPL",
			mainDir = "0 1 1",
			maxAngleDif = 120,
		},
		[27] = { -- left
			name	= "MPL",
			mainDir = "1 0 1",
			maxAngleDif = 120,
		},
		[28] = { -- bottom
			name	= "MPL",
			mainDir = "0 -1 1",
			maxAngleDif = 120,
		},
		[29] = { -- right
			name	= "MPL",
			mainDir = "-1 0 1",
			maxAngleDif = 120,
		},
		-- left blister [[-1 y z]] WORKING
		[30] = { -- top
			name	= "MPL",
			mainDir = "1 1 0",
			maxAngleDif = 120,
		},
		[31] = { -- rear
			name	= "MPL",
			mainDir = "1 0 -1",
			maxAngleDif = 120,
		},
		[32] = { -- bottom
			name	= "MPL",
			mainDir = "1 -1 0",
			maxAngleDif = 120,
		},
		-- Limit is currently 32 weapons so SOL for now :(
		-- Could comment them out here but would still need to rename model pieces, not worth it
		[33] = { -- front
			name	= "MPL",
			mainDir = "1 0 1",
			maxAngleDif = 120,
		},
		-- rear blister [[x y -1]]
		[34] = { -- top
			name	= "MPL",
			mainDir = "0 1 -1",
			maxAngleDif = 120,
		},
		[35] = { -- left
			name	= "MPL",
			mainDir = "-1 0 -1",
			maxAngleDif = 120,
		},
		[36] = { -- bottom
			name	= "MPL",
			mainDir = "0 -1 -1",
			maxAngleDif = 120,
		},
		[37] = { -- right
			name	= "MPL",
			mainDir = "1 0 -1",
			maxAngleDif = 120,
		},
		-- right blister [[1 y z]]
		[38] = { -- top
			name	= "MPL",
			mainDir = "-1 1 0",
			maxAngleDif = 120,
		},
		[39] = { -- rear
			name	= "MPL",
			mainDir = "-1 0 -1",
			maxAngleDif = 120,
		},
		[40] = { -- bottom
			name	= "MPL",
			mainDir = "-1 -1 0",
			maxAngleDif = 120,
		},
		[41] = { -- front
			name	= "MPL",
			mainDir = "-1 0 1",
			maxAngleDif = 120,
		},
	},
	
	customparams = {
		mechcapacity	= 12, -- Mechs it can hold for repairs, those it brings from orbit count too
		maxtonnage		= (START_TONNAGE + 650) * TONNAGE_MULT,
		cooldown		= 50 * 30,
		barrelrecoildist = 	{[1] = 50, -- Sniper
							 [2] = 5, -- AC10
							 [3] = 5, -- AC10
							 [4] = 5, -- AC10
							 [5] = 5, -- AC10
							},
		minpitches		= {
			[1]				= -math.rad(70),
		},
		-- droptime
		normaltex		= "unittextures/normals/Overlord_Normals.dds",
	},	
}

dropShips = {}
for i, sideName in pairs(Sides) do
	dropShips[sideName .. "_dropship_leopard"] = Leopard:New{}
	dropShips[sideName .. "_dropship_union"] = Union:New{}
	dropShips[sideName .. "_dropship_overlord"] = Overlord:New{}
	--Spring.Echo("Making Dropship for", sideName)
end
return lowerkeys(dropShips)