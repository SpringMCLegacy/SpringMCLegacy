local Salvager = Support:New{
	name              	= "Salvager",
	description         = "Support Vehicle - Gradually removes salvage from wrecks and deposits it at the salvage yard.",
	trackWidth			= 25,--width to render the decal
	
	builder 			= true,
	canReclaim 			= true,
	--canResurrect 		= true,
	canRestore			= false,
	canRepair			= false,
	harvestStorage		= 1000,
	workerTime			= 200,
	buildDistance 		= 50,
	
	--weapons	= {	
	--},

	customparams = {
		needsoutpost	= "outpost_salvageyard", -- can only be ordered while the team has one, see outpost_dropZone.lua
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