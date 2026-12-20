local	resources = {
		graphics = {
			-- Spring Defaults
			groundfx = {
				groundflash	= 'groundflash.tga',
				groundring	= 'groundring.tga',
				seismic		= 'circles.tga',
			},
			projectiletextures = {
				circularthingy		= 'circularthingy.tga',
				laserend			= 'laserend.tga',
				laserfalloff		= 'laserfalloff.tga',
				randdots			= 'randdots.tga',
				smoketrail			= 'smoketrail.tga',
				wake				= 'wake.tga',
				flare				= 'flare.tga',
				explo				= 'explo.tga',
				explofade			= 'explofade.tga',
				heatcloud			= 'explo.tga',
				flame				= 'flame.tga',
				muzzleside			= 'muzzleside.tga',
				muzzlefront			= 'muzzlefront.tga',
				largebeam			= 'largelaserfalloff.tga',
				lupsflames			= 'cgtextures/Flames0028_2_S.jpg', -- effects/LupsParticles.lua (dropship hull heat)
			},
		}
	}

local VFSUtils = VFS.Include('gamedata/VFSUtils.lua')

local function AutoAdd(subDir, map, filter)
	local dirList = RecursiveFileSearch("bitmaps/" .. subDir)
	for _, fullPath in ipairs(dirList) do
		local path, key, ext = fullPath:match("bitmaps/(.*/(.*)%.(.*))")
		local subTable = resources["graphics"][subDir] or {}
		resources["graphics"][subDir] = subTable
		if (not filter or filter == ext) then
			if not map then
				--Spring.Echo("adding resource texture", subDir, path)
				table.insert(subTable, path)
			else -- a mapped subtable
				subTable[key] = path
			end
		end
	end
end


AutoAdd("scars", false)
AutoAdd("decals", false)

local campDecals = resources["graphics"].decals or {}
resources["graphics"].decals = campDecals

for _, fullPath in ipairs(RecursiveFileSearch("bitmaps/Decals/camps")) do
	local path, _, ext = fullPath:match("bitmaps/(.*/(.*)%.(.*))")
	if path and ext and ext:lower() == "png" then
		table.insert(campDecals, path)
	end
end

AutoAdd("projectiletextures", true)

return resources
