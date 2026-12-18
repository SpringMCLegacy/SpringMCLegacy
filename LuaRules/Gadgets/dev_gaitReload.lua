function gadget:GetInfo()
	return {
		name    = "Dev - Mech Gait Reload",
		desc    = "/luarules gaitreload [chassis]: reloads MechGait.lua and the chassis GAIT settings on live mechs",
		author  = "MCL",
		date    = "18/12/26",
		license = "GNU GPL v2",
		layer   = 0,
		enabled = true,
	}
end

-- For tuning walk animations without restarting a game. Needs cheats on (/cheat), then:
--   /luarules gaitreload           every mech on the map
--   /luarules gaitreload atlas     only mechs whose chassis name starts with "atlas"
-- Re-reads scripts/Anims/MechGait.lua and scripts/Anims/Mechs/<Chassis>.lua from disk, so save the file
-- first. Only the walk/turn/jump animation code is replaced; the rest of each mech's script
-- (weapons, damage, heat...) keeps running untouched.

if not gadgetHandler:IsSyncedCode() then
	return false
end

local HEADER_FILE = "luarules/includes/unit_script_header.lua"
local GAIT_FILE = "anims/mechgait.lua"
local SCRIPT_DIR = "scripts/"

local function vfsMode()
	return Spring.IsDevLuaEnabled() and VFS.RAW_ONLY or VFS.ZIP_ONLY
end

-- same naming rule as the include at the top of scripts/Mech.lua
local function ChassisOf(unitDef)
	return unitDef.name:sub(4, (unitDef.name:find("_", 4) or 0) - 1)
end

local function Compile(header, path)
	local text = VFS.LoadFile(SCRIPT_DIR .. path, vfsMode())
	if not text then return nil, "can't read " .. SCRIPT_DIR .. path end
	return loadstring(header .. text, path)
end

local function Reload(filter)
	local header = VFS.LoadFile(HEADER_FILE, vfsMode())
	if not header then
		Spring.Echo("gaitreload: can't read " .. HEADER_FILE)
		return
	end
	local gaitChunk, err = Compile(header, GAIT_FILE)
	if not gaitChunk then
		Spring.Echo("gaitreload: MechGait.lua failed to load, nothing changed: " .. tostring(err))
		return
	end
	local chassisChunks = {}
	local done, failed, skipped = 0, 0, 0
	for _, unitID in ipairs(Spring.GetAllUnits()) do
		local unitDef = UnitDefs[Spring.GetUnitDefID(unitID)]
		local env = Spring.UnitScript.GetScriptEnv(unitID)
		if unitDef and env and env.anim_Walk then
			local chassis = ChassisOf(unitDef)
			if not filter or chassis:lower():find(filter, 1, true) == 1 then
				local path = "anims/mechs/" .. chassis .. ".lua"
				local chunk = chassisChunks[path]
				if chunk == nil then
					local e
					chunk, e = Compile(header, path)
					if not chunk then
						Spring.Echo("gaitreload: " .. path .. " failed to load: " .. tostring(e))
						chunk = false
					end
					chassisChunks[path] = chunk
				end
				if not env.GaitShutdown then
					skipped = skipped + 1 -- running a copy of the code from before reload support
				elseif chunk then
					local ok, e = pcall(Spring.UnitScript.CallAsUnit, unitID, function()
						env.GaitShutdown()
						env.GAIT = nil
						-- the chassis file includes MechGait: hand it the fresh copy, not the cached one
						local include = env.include
						env.include = function(f)
							if f:lower() == GAIT_FILE then
								setfenv(gaitChunk, env)
								return gaitChunk()
							end
							return include(f)
						end
						setfenv(chunk, env)
						local ok2, e2 = pcall(chunk)
						env.include = include
						if not ok2 then error(e2, 0) end
						-- pick up whatever the mech is doing now
						local vx, _, vz = Spring.GetUnitVelocity(unitID)
						if vx and vx * vx + vz * vz > 0.0004 then
							Spring.UnitScript.StartThread(env.anim_Walk)
						end
					end)
					if ok then done = done + 1 else
						failed = failed + 1
						Spring.Echo("gaitreload: " .. unitDef.name .. ": " .. tostring(e))
					end
				else
					failed = failed + 1
				end
			end
		end
	end
	local msg = "gaitreload: reloaded " .. done .. " mech(s)"
	if failed > 0 then msg = msg .. ", " .. failed .. " failed" end
	if skipped > 0 then
		msg = msg .. ", " .. skipped .. " skipped (created before the game was restarted with reload support)"
	end
	Spring.Echo(msg)
end

function gadget:GotChatMsg(msg, playerID)
	local filter = msg:match("^gaitreload%s*(.*)$") or msg:match("^luarules%s+gaitreload%s*(.*)$")
	if not filter then return end
	if not Spring.IsCheatingEnabled() then
		Spring.Echo("gaitreload needs cheats on: type /cheat first")
		return true
	end
	filter = filter:lower()
	Reload(filter ~= "" and filter or nil)
	return true
end
