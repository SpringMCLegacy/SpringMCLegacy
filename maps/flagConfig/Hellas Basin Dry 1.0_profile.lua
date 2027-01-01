local resources = {
	{ -- SW
		x = 1945,
		z = 10286,
		feature = nil,
		radiusmult = 1.6,
		points = 6,
	},
	{ -- NE Canyon
		x = 11245,
		z = 1070,
		feature = nil,
		radiusmult = 0.7,
		points = 0,
	},
	{ -- NE Scrags
		x = 8753,
		z = 3506,
		feature = nil,
		radiusmult = 2,
		points = 0,
	},
	{ -- NW flats
		x = 2228,
		z = 7797,
		feature = nil,
	},
	{ -- SW flats
		x = 4485,
		z = 10194,
		feature = nil,
	},
	{ -- bridge SE
		x = 7912,
		z = 8369,
		feature = nil,
		points = 6,
	},
	{ -- bridge NW
		x = 3811,
		z = 4203,
		feature = nil,
		points = 6,
	},
	{ -- bridge center
		x = 5165,
		z = 7155,
		feature = nil,
	},
}

local temps = {
	ambient = -4,
	water = -10,
	weather = { dust = 3, fog = 2, snow = 0.5 },
}

local starts = {
	[0] = {
		x = 593,
		z = 2111,
	},
	[1] = {
		x = 11388,
		z = 10391,
	},
	[2] = {
		x = 1849,
		z = 844,
	},
	[3] = {
		x = 10155,
		z = 11715,
	},
	[4] = {
		x = 4699,
		z = 1162,
	},
	[5] = {
		x = 7544,
		z = 11265,
	},
	[6] = {
		x = 996,
		z = 4900,
	},
	[7] = {
		x = 11094,
		z = 7507,
	},
}

local camps = {
	{
		x = 4933,
		z = 6353,
	},
	{
		x = 5792,
		z = 7322,
	},
	{
		x = 6862,
		z = 3908,
	},
	{
		x = 11643,
		z = 3707,
	},
	{
		x = 4981,
		z = 10976,
	},
	{
		x = 3664,
		z = 7297,
	},
	{
		x = 960,
		z = 7928,
	},
}

return resources, temps, starts, camps
