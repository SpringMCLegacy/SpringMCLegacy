local resources = {
	{
		x = 1447,
		z = 3414,
		feature = nil,
		radiusmult = 0.8,
	},
	{
		x = 4839,
		z = 3625,
		feature = nil,
		radiusmult = 0.8,
	},
	{
		x = 3094,
		z = 3563,
		feature = nil,
		radiusmult = 1.5,
		points = 6,
	},
}

local temps = {
	ambient = 28,
	water = 16,
	weather = { dust = 2, heat = 2, wind = 1 },
}

local starts = {
	[0] = {
		x = 573,
		z = 989,
		alwaysbeacon = true,
		radiusmult = 0.8,
	},
	[1] = {
		x = 5576,
		z = 6115,
		alwaysbeacon = true,
		radiusmult = 0.8,
	},
	[2] = {
		x = 980,
		z = 6244,
		alwaysbeacon = true,
		radiusmult = 0.8,
	},
	[3] = {
		x = 5151,
		z = 933,
		alwaysbeacon = true,
		radiusmult = 0.8,
	},
}

local camps = {
	{
		x = 1183,
		z = 5469,
	},
	{
		x = 3034,
		z = 5522,
	},
	{
		x = 3363,
		z = 6015,
	},
	{
		x = 5268,
		z = 4475,
	},
	{
		x = 1005,
		z = 2534,
	},
	{
		x = 2695,
		z = 1584,
	},
	{
		x = 3285,
		z = 1360,
	},
	{
		x = 4804,
		z = 1914,
	},
}

return resources, temps, starts, camps
