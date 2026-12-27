-- Buildings ----
-- Static structures that are not outposts: not sold at beacons, no crate or dropship delivery,
-- no upgrades, and they neither hold nor block a beacon.
local yard = ""
for i = 1, 16 do
	yard = yard .. "o"
end

local Building = Unit:New{
	script				= "Building.lua",
	iconType			= "building",
	category 			= "structure ground notbeacon narctag",
	explodeAs          	= "outpostexplode",
	footprintX			= 4,
	footprintZ 			= 4,
	yardmap				= yard, -- one "o" per footprint square, so set it again along with a new footprint
	maxSlope			= 30,
	maxVelocity			= 0,
	idleAutoHeal		= 0,
	cantbetransported	= true,

	canMove				= false,
	canAttack			= false, -- set to true on a building with weapons
	canFight			= false,
	canPatrol			= false,
	canGuard			= false,
	canRepeat			= false,

	-- No buildCostMetal here: unitdefs_post.lua sets it from customparams.price
	customparams = {
		baseclass		= "building",
		ignoreatbeacon	= true,
	},
}

return {
	Building = Building,
}
