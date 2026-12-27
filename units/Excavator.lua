local Excavator = Support:New{
	name              	= "Excavator",
	description         = "Construction Vehicle - Builds, upgrades and repairs the Militia's bases.",
	iconType			= "vehiclelight",
	trackWidth			= 17,--width to render the decal

	-- Not an engine builder: LuaRules/Gadgets/ai_botBuddy.lua runs the construction with the
	-- Bot Buddy's own simulated metal, so it never touches the player's C-Bills

	customparams = {
		tonnage			= 45,
		variant         = "",
		speed			= 60,
		price			= 4000,
		heatlimit 		= 10,
		armor			= 5,
		squadsize 		= 1,
		normaltex		= "unittextures/normals/Excavator_Normals.dds",
		texmod 			= "player",
	},
}

return lowerkeys({
	["Excavator"] = Excavator:New(),
})
