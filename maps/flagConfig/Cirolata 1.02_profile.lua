local resources = {
	{ -- North
		x = 3730,
		z = 1503,
		feature = nil,
		points = 0,
	},
	{ -- East
		x = 6668,
		z = 3706,
		feature = nil,
		points = 0,
	},
	{ -- SOuth
		x = 4472,
		z = 6680,
		feature = nil,
		points = 0,
		
	},
	{ -- West
		x = 1569,
		z = 4401,
		feature = nil,
		points = 0,

	},
	{ -- Center
		x = 4100,
		z = 4102,
		feature = nil,
		radiusmult = 1.5,
		points = 6,
	},
}

local temps = {
	ambient = 26,
	water = 19,
	weather = { wind = 1, heat = 1, fog = 1 },
	hovers = false,
}

local starts = {
	[0] = {
		x = 1416,
		z = 2446,
		alwaysbeacon = true,
		radiusmult = 0.7,
		points = 6,
	},
	[1] = {
		x = 6765,
		z = 5765,
		alwaysbeacon = true,
		radiusmult = 0.7,
		points = 6,
	},
	[2] = {
		x = 5742,
		z = 1387,
		alwaysbeacon = true,
		radiusmult = 0.7,
		points = 6,
	},
	[3] = {
		x = 2450,
		z = 6780,
		alwaysbeacon = true,
		radiusmult = 0.7,
		points = 6,
	},
}

return resources, temps, starts
