local resources = {
	{ -- mid NW
		x = 3523,
		z = 2684,
		feature = nil,
		radiusmult = 0.7,
	},
	{ -- mid SE
		x = 5736,
		z = 3395,
		feature = nil,
		radiusmult = 0.7,
	},
	{ -- peak W
		x = 3206,
		z = 3809,
		feature = nil,
		radiusmult = 0.4,
		points = 0,
	},
	{ -- peak E
		x = 6027,
		z = 2332,
		feature = nil,
		radiusmult = 0.4,
		points = 0,
	},
}

local temps = {
	ambient = 24,
	water = 14,
	weather = { fog = 10},
}

local starts = {
	[0] = {
		x = 1542,
		z = 3889,
		alwaysbeacon = true,
		radiusmult = 0.6,
	},
	[1] = {
		x = 7653,
		z = 2260,
		alwaysbeacon = true,
		radiusmult = 0.6,
	},
	[2] = {
		x = 4141,
		z = 1097,
		alwaysbeacon = true,
		radiusmult = 0.6,
	},
	[3] = {
		x = 5008,
		z = 5006,
		alwaysbeacon = true,
		radiusmult = 0.6,
	},
}

local camps = {
	{
		x = 5162,
		z = 2625,
	},
	{
		x = 5087,
		z = 2164,
	},
	{
		x = 1924,
		z = 2826,
	},
	{
		x = 2621,
		z = 3594,
	},
	{
		x = 7392,
		z = 3419,
	},
	{
		x = 3499,
		z = 1274,
	},
}

return resources, temps, starts, camps
