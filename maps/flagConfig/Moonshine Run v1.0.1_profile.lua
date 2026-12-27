local resources = {
	{
		x = 4264,
		z = 6711,
		feature = nil
	},
	{
		x = 8025,
		z = 1419,
		feature = nil
	},
	{
		x = 4137,
		z = 1859,
		feature = nil
	},
	{
		x = 8078,
		z = 6394,
		feature = nil
	},
	{
		x = 3684,
		z = 4619,
		feature = nil
	},
	{
		x = 9066,
		z = 3788,
		feature = nil
	},
	{
		x = 5900,
		z = 3175,
		feature = nil
	},
	{
		x = 6360,
		z = 4969,
		feature = nil
	},
	{
		x = 11364,
		z = 4739,
		feature = nil
	},
	{
		x = 1031,
		z = 3440,
		feature = nil
	},
}

local temps = {
	ambient = -5,
	water = -20,
	weather = { ash = 1, wind = 0.5, meteor = 3 },
	hovers = true,
}

local starts = {
	[0] = { -- teamID
		x = 1897,
		z = 6601,
	},
	[1] = { -- teamID
		x = 10343,
		z = 1472,
	},
	[2] = { -- teamID
		x = 1482,
		z = 1377,
	},
	[3] = { -- teamID
		x = 10677,
		z = 6695,
	},
}

local camps = {
	{
		x = 4694,
		z = 3526,
	},
	{
		x = 7594,
		z = 4647,
	},
	{
		x = 7180,
		z = 7613,
	},
	{
		x = 5943,
		z = 1441,
	},
	{
		x = 11248,
		z = 2484,
	},
	{
		x = 869,
		z = 5679,
	},
}

return resources, temps, starts, camps
