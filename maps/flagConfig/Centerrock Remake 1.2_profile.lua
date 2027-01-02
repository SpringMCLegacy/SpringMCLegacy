local resources = {
	{ --center
		x = 4262,
		z = 3792,
		feature = nil,
		radiusmult = 1,
		points = 0,	
	},
	{ --west plateau
		x = 1305,
		z = 3890,
		feature = nil,
		radius = 300,
		points = 6,	
	},
	{ --north ridge
		x = 4640,
		z = 1000,
		feature = nil,
		points = 0,
	},
	{ --south plateau
		x = 4375,
		z = 6600,
		feature = nil,
		points = 0,
	},
	{ --east gulley
		x = 6990,
		z = 4164,
		feature = nil,	
		radius = 300,
		points = 6,	
	},
	{ --northeast corner
		x = 7687,
		z = 299,
		feature = nil,	
		radius = 300,
	},
	{ --southwest landbridge
		x = 2285,
		z = 6308,
		feature = nil,	
		radius = 300,
		points = 0,
	},
}

local temps = {
	ambient = 22,
	water = 14,
	weather = { heat = 1, dust = 1, wind = 1, fog = 0.5},
}

local starts = {
	[0] = { -- teamID 1
		x = 2253,
		z = 433,
		alwaysbeacon = 1,
		radiusmult = 0.75,
	},
	[1] = { -- teamID 2
		x = 6636,
		z = 7700,
		alwaysbeacon = 1,
		radiusmult = 0.75,
	},
}

local camps = {
	{
		x = 2114,
		z = 5418,
	},
	{
		x = 7631,
		z = 7461,
	},
	{
		x = 359,
		z = 433,
	},
	{
		x = 2132,
		z = 1803,
	},
	{
		x = 5406,
		z = 6223,
	},
	{
		x = 6323,
		z = 3811,
	},
	{
		x = 5668,
		z = 1491,
	},
	{
		x = 552,
		z = 6357,
	},
}

return resources, temps, starts, camps
