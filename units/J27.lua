local J27 = Support:New{
	name              	= "J-27 Ordnance Transport",
	description         = "Resupply Vehicle - Supplies ammunition to mechs on the frontline.",
	trackWidth			= 27,--width to render the decal
	
	--weapons	= {	
	--},
	
	customparams = {
		needsoutpost	= "outpost_mechbay", -- can only be ordered while the team has one, see outpost_dropZone.lua
		tonnage			= 30,
		variant         = "",
		speed			= 60,
		price			= 8900,
		heatlimit 		= 10,
		armor			= 1,
		squadsize 		= 1,
		hitchmaxy		= 60,
		normaltex		= "unittextures/normals/J-27_Normals.dds",
		texmod 			= "player",
	},
}

return lowerkeys({
	["J27"] = J27:New(),
})