local Turret_AC2 = Turret:New{
	description         = "Quad AC/2",
	buildCostMetal      = 2200,
	maxDamage           = 1500,

	weapons = {	
		[1] = {
			name	= "AC2_AA",
			onlyTargetCategory = "air",
		},
		[2] = {
			name	= "AC2_AA",
			onlyTargetCategory = "air",
			SlaveTo = 1,
		},
		[3] = {
			name	= "AC2_AA",
			onlyTargetCategory = "air",
			SlaveTo = 1,
		},
		[4] = {
			name	= "AC2_AA",
			onlyTargetCategory = "air",
			SlaveTo = 1,
		},
	},
	customparams = {
		barrelrecoildist = {2, 2, 2, 2},
		maxammo 		= {ac2 = 2},
		turretturnspeed = 450,
		elevationspeed  = 500,
		chainfiredelays = {[2] = 133, [3] = 265, [4] = 375},
		turrettype = "turret",
    },
}

return lowerkeys({
	["Turret_AC2"] = Turret_AC2,
})