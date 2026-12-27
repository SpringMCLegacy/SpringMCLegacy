local resources = {
	{
		x = 4671,
		z = 6810,
		feature = nil,
		radiusmult = 1.4,
	},
	{
		x = 1002,
		z = 5244,
		feature = nil,
		radiusmult = 1.4,
	},
	{
		x = 5121,
		z = 2910,
		feature = nil,
		radiusmult = 1.4,
	},
	{
		x = 1458,
		z = 1313,
		feature = nil,
		radiusmult = 1.4,
	},
	{
		x = 3031,
		z = 3767,
		feature = nil,
		points = 6,
	},
}

local temps = {
	ambient = 0,
	water = 0,
	weather = { dust = 1, fog = 0.5, meteor = 3},
	dustcolor = { 0.60, 0.53, 0.46 },
	hovers = false,
}

return resources, temps