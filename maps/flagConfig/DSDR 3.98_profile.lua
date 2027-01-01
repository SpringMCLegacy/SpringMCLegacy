local resources = {
	{ -- east hills
		x = 6250,
		z = 2145,
		feature = nil,
		radiusmult = 0.8,
	},
	{ -- west hills
		x = 3713,
		z = 2050,
		feature = nil,
		radiusmult = 0.75,
	},
	{ -- cliff southwest
		x = 1510,
		z = 5770,
		feature = nil,
		radiusmult = 0.75,
	},
	{ -- cliff southeast
		x = 9125,
		z = 5615,
		feature = nil,
		radiusmult = 0.75,
	},
	--{ -- flats west
	--	x = 3805,
	--	z = 4599,
	--	feature = nil,
	--	points = 6,
	--},
	--{ -- flats east
	--	x = 6372,
	--	z = 4632,
	--	feature = nil,
	--	points = 6,
	--},
	{ -- center flats
		x = 5008,
		z = 4768,
		feature = nil,
		radiusmult = 1.75,
		points = 6,
	},
}

local temps = {
	ambient = 25,
	water = 16,
	weather = { dust = 3, heat = 1, wind = 1 },
}

local starts = {
	[0] = {
		x = 1230,
		z = 2709,
		alwaysbeacon = true,
		radiusmult = 0.8,
		points = 6,
	},
	[1] = {
		x = 9306,
		z = 2425,
		alwaysbeacon = true,
		radiusmult = 0.8,
		points = 6,
	},
}

local camps = {
	{
		x = 429,
		z = 1034,
	},
	{
		x = 9777,
		z = 1774,
	},
	{
		x = 2520,
		z = 2280,
	},
	{
		x = 4610,
		z = 626,
	},
	{
		x = 6334,
		z = 905,
	},
	{
		x = 7164,
		z = 3596,
	},
	{
		x = 3266,
		z = 5516,
	},
}

return resources, temps, starts, camps
