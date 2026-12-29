local Savior = Support:New{
	name              	= "Savior Repair Vehicle",
	description         = "Repair Vehicle - Repairs mechs on the frontline.",
	trackWidth			= 27,--width to render the decal
	
	transportSize		= 3,
	transportCapacity	= 3, -- 1x transportSize
	transportMass		= 10000,
	loadingradius		= 75, -- from there its script walks the Mech onto the platform
	holdSteady = true,
	releaseHeld = true, -- the Mech gets out if the Savior is destroyed
	weapons	= {	
		[1] = {
			name	= "SBL",
		},
	},
	
	customparams = {
		needsoutpost	= "outpost_mechbay", -- can only be ordered while the team has one, see outpost_dropZone.lua
		tonnage			= 60,
		variant         = "",
		speed			= 60,
		price			= 8900,
		heatlimit 		= 10,
		armor			= 1,
		squadsize 		= 1,
		--mods			= {"ferrofibrousarmour"},
		hitchmaxy		= 60,
		normaltex		= "unittextures/normals/Savior_Normals.dds",
		texmod 			= "player",
	},
}

return lowerkeys({
	["Savior"] = Savior:New(),
})