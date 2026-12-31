local MML_Class = Weapon:New{
	weaponType              = "MissileLauncher",
	explosionGenerator    	= "custom:Missile_Medium",
	cegTag					= "ATMTrail",
	smokeTrail				= false,
	soundHit              	= "ATM_Hit",
	soundStart            	= "ATM_Fire",
	burnblow				= true, 	--Bullets explode at range limit.
	collideFriendly			= true,
	noSelfDamage            = true,
	turret                  = true,
	range                   = 1620,--2700*0.6
	accuracy                = 500,
	sprayangle				= 1000,
	wobble					= 1000,
	dance 					= 150,
	trajectoryHeight		= 0.5,
	tracks					= true,
	turnRate				= 4000,
	flightTime				= 10,
	weaponTimer				= 20,
	areaOfEffect            = 20,
	startVelocity			= 200,
	weaponVelocity          = 800,
	weaponAcceleration 		= 500,
	reloadtime              = 10,
	burstrate				= 0.1,
	model					= "Weapons/Missile.s3o",
	DynDamageExp			= 1,
	DynDamageMin			= 100,--100 DPS 
	--DynDamageRange			= 1200,--Weapon will decrease in damage up to this range
	damage = {
		default = 200,--2 DPS per missile, down to 100 at minimum range
	},
	customparams = {
		cegflare			= "MISSILE_MUZZLEFLASH",
		projectilelups		= {"missileEngine"},
		weaponclass			= "missile",
		ammotype			= "mml",
		ecmminrange			= 540,--900*0.6, up to here it fires short range missiles, which ECM doesn't affect
    },
}

local MML_Short = MML_Class:New{
	range                   = 540,--900*0.6
	trajectoryHeight		= 0,
	damage = {
		default = 200,--20 DPS
	},
}

local MML_Long = MML_Class:New{
	range                   = 1620,--2700*0.6
	trajectoryHeight		= 1,
	damage = {
		default = 100,--10 DPS
	},
	customparams = {
		minrange              = 540,--900*0.6
    },
}

local MML3 = MML_Class:New{
	name                    = "MML 3",
	burst					= 3,
	customparams = {
		heatgenerated		= 2,
	}
}

local MML5 = MML_Class:New{
	name                    = "MML 5",
	burst					= 5,
	customparams = {
		heatgenerated		= 3,
	}
}

local MML7 = MML_Class:New{
	name                    = "MML 7",
	burst					= 7,
	customparams = {
		heatgenerated		= 4,
	}
}

local MML9 = MML_Class:New{
	name                    = "MML 9",
	burst					= 9,
	customparams = {
		heatgenerated		= 5,
	}
}

return lowerkeys({
	MML3 = MML3,
	MML5 = MML5,
	MML7 = MML7,
	MML9 = MML9,
	MML_Short = MML_Short,
	MML_Long = MML_Long,
})