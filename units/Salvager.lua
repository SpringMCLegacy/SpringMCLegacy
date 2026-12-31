local Salvager = Support:New{
	name              	= "Salvager",
	description         = "Support Vehicle - Collects salvage from the battlefield for the Militia, and brings it to its player's Salvage Yard or to a Repair Yard.",
	trackWidth			= 25,--width to render the decal
	
	builder 			= true,
	canReclaim 			= true,
	-- Only the Militia makes these (LuaRules/Gadgets/ai_botBuddy.lua). Without customParams.needsoutpost
	-- the Dropship doesn't sell them, and they use no tonnage and no support slot
	--canResurrect 		= true,
	canRestore			= false,
	canRepair			= false,
	harvestStorage		= 1000,
	workerTime			= 200,
	buildDistance 		= 50,
	
	--weapons	= {	
	--},

	customparams = {
		tonnage			= 60,
		variant         = "",
		speed			= 50,
		price			= 5085,
		heatlimit 		= 10,
		armor			= 6,
		squadsize 		= 1,
		wheels			= true,
		normaltex		= "unittextures/normals/Salvager_Normals.dds",
		texmod 			= "player",
	},
}

return lowerkeys({
	["Salvager"] = Salvager:New(),
})