function widget:GetInfo()
	return {
		name	  = "MC:L - HealthBars & Icons",
		desc	  = "Custom healthbars, unit type icons and status icons (GL4, instanced)",
		author	  = "TheFatController/Gnome, adapted from IW Healthbars", --Updated by FLOZi and ashdnazg 2014-2015, GL4 rewrite 2026
		date	  = "November 2009",
		license	  = "PD",
		layer	  = 0,
		enabled	  = true
	}
end

--------------------------------------------------------------------------------
-- GL4 rewrite (Dec 2026)
-- The unit logic (which bars, which status icons, when to show them) is the same as
-- the old immediate-mode widget. What changed is how it is drawn:
--  * Every bar, bar background, type icon and status icon is one instance of a quad
--    in a single instance VBO, drawn with one call per frame.
--  * The GPU positions and billboards each quad from the unit's draw position in the
--    engine's unit uniform buffer, so nothing is recomputed per frame in Lua.
--  * Health is read live from the unit uniform buffer; reload progress is computed
--    in the shader from the reload frame, so both bars move smoothly between rebuilds.
--  * Lua rebuilds the instance list REBUILD_INTERVAL times a second (and right away
--    on selection change or unit death) instead of every draw frame.
--  * All icon PNGs go into one texture atlas at startup.
-- No unit uniform buffer slots are written (cus_gl4.lua owns slots 0, 6, 11, 12).
-- The immediate-mode version is kept in the project backups if this one misbehaves.
--------------------------------------------------------------------------------

local active = true
local iconDist = Spring.GetConfigInt('UnitIconDist')

local IsGUIHidden = Spring.IsGUIHidden
local GetVisibleUnits = Spring.GetVisibleUnits
local IsUnitSelected = Spring.IsUnitSelected
local GetUnitDefID = Spring.GetUnitDefID
local GetUnitTeam = Spring.GetUnitTeam
local GetUnitHealth = Spring.GetUnitHealth
local GetUnitRulesParam = Spring.GetUnitRulesParam
local GetLocalTeamID = Spring.GetLocalTeamID
local GetUnitRadius = Spring.GetUnitRadius
local GetUnitWeaponState = Spring.GetUnitWeaponState
local GetTimer = Spring.GetTimer
local DiffTimers = Spring.DiffTimers

local currentFrame = 0

local mathFloor = math.floor

local MINE_UDID = UnitDefNames["mine"].id

local MIN_RELOAD_TIME = 4
local reloadDataList = {} -- {[unitDefID] = {primaryWeapon, reloadTime}}

local REBUILD_INTERVAL = 1 / 15 -- seconds between instance rebuilds
local AURA_INTERVAL = 30 -- game frames between status icon refreshes (as before)

local teamColors = {}
local function GetTeamColor(teamID)
	local color = teamColors[teamID]
	if (color) then
		return color[1],color[2],color[3]
	end

	local r,g,b = Spring.GetTeamColor(teamID)
	color = { r, g, b }
	teamColors[teamID] = color
	return r, g, b
end

local unitData = {}
local unitAuras = {}
local unitBars = {}

local ICON_TYPE = {}
local SHOW_ICON = {}
local ICON_SCALE = {} -- [unitDefID] = size of the type icon, if not 1

local spectatedTeam


local iconTypes = VFS.Include("gamedata/icontypes.lua")
for defID, defs in ipairs(UnitDefs) do
	if defs.iconType ~= "default" and iconTypes[defs.iconType] then
		ICON_TYPE[defID] = iconTypes[defs.iconType].bitmap
	end
	-- Militia buildings get theirs like outposts do; a Militia turret is two units, only the gun shows one
	local cp = defs.customParams
	if cp.baseclass == "building" or cp.mounted then ICON_SCALE[defID] = 0.66 end
	if (not cp.ignoreatbeacon or cp.baseclass == "building" or cp.mounted) and not cp.foundation then
		SHOW_ICON[defID] = true
	end
end

-- Draw order of the bars, bottom to top (the old widget used pairs(), so the order was random)
local BAR_ORDER = {"health", "ammo", "reload", "salvage", "recovery", "apc"}

-- Status icons, in the order they are laid out left to right
local AURA_ORDER = {"heat", "shutdown", "damage", "noammo", "run", "narc", "tag", "ppc",
	"missilelock", "nolock", "ecmprotection", "eccm", "ecmprotectionenemy", "supported", "xp"}
local function AuraTexture(auraType)
	return "bitmaps/icons/" .. auraType .. ".png"
end

--------------------------------------------------------------------------------
-- GL4 objects
--------------------------------------------------------------------------------

local LuaShader
local InstanceVBOTable
local healthbarShader
local quadVBO
local instanceTable
local atlasTexture
local atlasUV = {} -- [texture path] = {u1, v1, u2, v2}
local dirty = true
local lastRebuild

local INSTANCE_LAYOUT = {
	{id = 1, name = 'posR',     size = 4}, -- x1, y1, x2, y2: parts that scale with the unit radius (baked)
	{id = 2, name = 'posH',     size = 4}, -- x1, y1, x2, y2: multipliers of the camera height scale
	{id = 3, name = 'color',    size = 4},
	{id = 4, name = 'uvRect',   size = 4}, -- atlas u1, v1, u2, v2
	{id = 5, name = 'params',   size = 4}, -- kind (0 rect, 1 fill bar), valueMode (0 static, 1 health, 2 reload), alphaMode (0 none, 1 type icon fade), textured
	{id = 6, name = 'data',     size = 4}, -- value or reloadFrame, reloadFrames, display flag, health colouring
	{id = 7, name = 'instData', size = 4, type = GL.UNSIGNED_INT},
}
local INSTANCE_STEP = 28

local vsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shader_storage_buffer_object : require
#extension GL_ARB_shading_language_420pack: require

layout (location = 0) in vec2 corner;   // 0..1
layout (location = 1) in vec4 posR;
layout (location = 2) in vec4 posH;
layout (location = 3) in vec4 color;
layout (location = 4) in vec4 uvRect;
layout (location = 5) in vec4 params;
layout (location = 6) in vec4 data;
layout (location = 7) in uvec4 instData;

//__ENGINEUNIFORMBUFFERDEFS__

struct SUniformsBuffer {
	uint composite;
	uint unused2;
	uint unused3;
	uint unused4;

	float maxHealth;
	float health;
	float unused5;
	float unused6;

	vec4 drawPos;
	vec4 speed;
	vec4[4] userDefined;
};

layout(std140, binding=1) readonly buffer UniformsBuffer {
	SUniformsBuffer uni[];
};

#define UNITUNIFORMS uni[instData.y]

out DataVS {
	vec4 v_color;
	vec2 v_uv;
	float v_textured;
};

void main()
{
	vec3 basePos = UNITUNIFORMS.drawPos.xyz;
	vec3 camPos = cameraViewInv[3].xyz;

	// same scale rule as the old widget: grows with camera distance so bars keep their screen size
	vec3 d = (camPos - basePos) / 500.0;
	float h = max(max(d.x, d.y), d.z);

	vec4 rect = posR + posH * h;
	bool hidden = false;

	float pct = data.x;
	if (params.y > 1.5) { // reload: progress from the frame the weapon is reloaded at
		float frame = timeInfo.x + timeInfo.w;
		pct = 1.0 - (data.x - frame) / max(data.y, 1.0);
		if (pct < 0.0) hidden = true;
	} else if (params.y > 0.5) { // health, live from the engine
		pct = UNITUNIFORMS.health / max(UNITUNIFORMS.maxHealth, 1.0);
	}
	pct = clamp(pct, 0.0, 1.0);

	if (params.x > 0.5) { // fill bar: shrink the right edge
		rect.z = rect.x + (rect.z - rect.x) * pct;
	}

	vec4 col = color;
	if (data.w > 0.5) { // health colouring, red to green
		col.r = min(1.0, 2.0 * (1.0 - pct));
		col.g = min(1.0, 2.0 * pct);
		col.b = 0.0;
	}
	if (params.z > 0.5) { // type icon: full when bars show, else fades in with distance
		float a = (data.z > 0.5) ? 1.0 : h / 3.4;
		if (a <= 0.3) hidden = true;
		col.a = a;
	}

	vec2 local = vec2(mix(rect.x, rect.z, corner.x), mix(rect.y, rect.w, corner.y));
	vec3 right = cameraViewInv[0].xyz;
	vec3 up    = cameraViewInv[1].xyz;
	vec3 worldPos = basePos + right * local.x + up * local.y;

	gl_Position = cameraViewProj * vec4(worldPos, 1.0);
	if (hidden) gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // outside the clip volume

	v_color = col;
	v_uv = vec2(mix(uvRect.x, uvRect.z, corner.x), mix(uvRect.w, uvRect.y, corner.y));
	v_textured = params.w;
}
]]

local fsSrc = [[
#version 420

uniform sampler2D atlasTex;

in DataVS {
	vec4 v_color;
	vec2 v_uv;
	float v_textured;
};

out vec4 fragColor;

void main()
{
	vec4 c = v_color;
	if (v_textured > 0.5) {
		c *= texture(atlasTex, v_uv);
	}
	if (c.a < 0.004) discard;
	fragColor = c;
}
]]

local function BuildAtlas()
	local textures = {}
	local seen = {}
	local function want(path)
		if path and not seen[path] then
			seen[path] = true
			textures[#textures + 1] = path
		end
	end
	for _, bitmap in pairs(ICON_TYPE) do
		want(bitmap)
	end
	for _, auraType in ipairs(AURA_ORDER) do
		want(AuraTexture(auraType))
	end

	local sizeX = math.min(2048, Spring.GetConfigInt("MaxTextureAtlasSizeX", 2048))
	local sizeY = math.min(2048, Spring.GetConfigInt("MaxTextureAtlasSizeY", 2048))
	local ok, atlas = pcall(gl.CreateTextureAtlas, sizeX, sizeY)
	if not ok or not atlas then
		Spring.Echo("[MC:L HealthBars] could not create texture atlas: " .. tostring(atlas))
		return false
	end
	local added = {}
	for _, path in ipairs(textures) do
		if VFS.FileExists(path) then
			gl.Texture(0, path) -- make sure the texture is loaded before it is copied into the atlas
			gl.Texture(0, false)
			local okAdd, err = pcall(gl.AddAtlasTexture, atlas, path)
			if okAdd then
				added[#added + 1] = path
			else
				Spring.Echo("[MC:L HealthBars] skipped icon " .. path .. ": " .. tostring(err))
			end
		else
			Spring.Echo("[MC:L HealthBars] missing icon " .. path)
		end
	end
	if not gl.FinalizeTextureAtlas(atlas) then
		Spring.Echo("[MC:L HealthBars] texture atlas did not fit the icons")
		gl.DeleteTextureAtlas(atlas)
		return false
	end
	for _, path in ipairs(added) do
		local x1, x2, y1, y2 = gl.GetAtlasTexture(atlas, path)
		atlasUV[path] = {x1, y1, x2, y2}
	end
	atlasTexture = atlas
	return true
end

local function InitGL4()
	if not (gl.GetVBO and gl.GetVAO and gl.CreateTextureAtlas) then
		return false, "engine lacks GL4 VBO/VAO or texture atlas support"
	end
	VFS.Include("modules/graphics/init.lua").Init(gl)
	LuaShader = gl.LuaShader
	InstanceVBOTable = gl.InstanceVBOTable
	if not (LuaShader and InstanceVBOTable) then
		return false, "modules/graphics helpers not found"
	end

	local engineDefs = LuaShader.GetEngineUniformBufferDefs()
	healthbarShader = LuaShader({
		vertex = vsSrc:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end),
		fragment = fsSrc,
		uniformInt = { atlasTex = 0 },
	}, "MC:L HealthBars GL4")
	if not healthbarShader:Initialize() then
		return false, "shader failed to compile"
	end

	quadVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not quadVBO then return false, "could not create quad VBO" end
	quadVBO:Define(6, {{id = 0, name = "corner", size = 2}})
	quadVBO:Upload({0,0, 1,0, 1,1, 0,0, 1,1, 0,1})

	instanceTable = InstanceVBOTable.makeInstanceVBOTable(INSTANCE_LAYOUT, 2048, "MC:L HealthBars", 7)
	if not instanceTable then return false, "could not create instance VBO" end
	instanceTable.numVertices = 6
	instanceTable.vertexVBO = quadVBO -- so the VAO gets rebuilt if the table ever has to grow
	instanceTable.VAO = InstanceVBOTable.makeVAOandAttach(quadVBO, instanceTable.instanceVBO)

	-- the icon atlas needs gl.Texture, which only works inside a draw call-in,
	-- so it is built on the first DrawGenesis
	return true
end

--------------------------------------------------------------------------------
-- Toggle (F9)
--------------------------------------------------------------------------------

local function hpdisp()
	-- The old toggle called WG.RemoveWidgetCallIn, which does not exist, so F9 never hid the bars.
	active = not active
	dirty = true
end

function widget:Initialize()
	local ok, err = InitGL4()
	if not ok then
		Spring.Echo("[MC:L HealthBars] GL4 init failed (" .. tostring(err) .. "), widget disabled")
		widgetHandler:RemoveWidget(self)
		return
	end

	Spring.SendCommands({"showhealthbars 0"})
	Spring.SendCommands({"showrezbars 0"})
	widgetHandler:AddAction("hpdisp", hpdisp)
	Spring.SendCommands({"unbind f9 showhealthbars"})
	Spring.SendCommands({"bind f9 luaui hpdisp"})

	for udid, ud in pairs(UnitDefs) do
		for i=1, #ud.weapons do
			local weaponDefID = ud.weapons[i].weaponDef
			local weaponDef = WeaponDefs[weaponDefID]

			if not reloadDataList[udid] or weaponDef.reload > reloadDataList[udid][2] then
				reloadDataList[udid] = {i, weaponDef.reload}
			end
		end
	end
end

function widget:Shutdown()
	widgetHandler:RemoveAction("hpdisp", hpdisp)
	Spring.SendCommands({"unbind f9 luaui"})
	Spring.SendCommands({"bind f9 showhealthbars"})
	Spring.SendCommands({"showhealthbars 1"})
	Spring.SendCommands({"showrezbars 1"})

	if healthbarShader then healthbarShader:Delete() end
	if instanceTable and instanceTable.VAO then instanceTable.VAO:Delete() end
	if instanceTable and instanceTable.instanceVBO then instanceTable.instanceVBO:Delete() end
	if quadVBO then quadVBO:Delete() end
	if atlasTexture then gl.DeleteTextureAtlas(atlasTexture) end
end

local function RemoveUnit(unitID)
    unitBars[unitID] = nil
    unitAuras[unitID] = nil
    unitData[unitID] = nil
    dirty = true
end

function widget:GameFrame(n)
	currentFrame = n
	if (n % 300) < 1 then
		local toDelete = {}
		for uid, data in pairs(unitData) do
			if not Spring.ValidUnitID(uid) then
				toDelete[#toDelete + 1] = uid
			end
		end
		for _, uid in pairs(toDelete) do
			RemoveUnit(uid)
		end
	end
end

function widget:GameStart()
	iconDist = Spring.GetConfigInt('UnitIconDist')
end

function widget:UnitTaken(unitID, unitDefID, oldTeam, newTeam)
    if not Spring.AreTeamsAllied(newTeam, oldTeam) then
        RemoveUnit(unitID)
    end
end

function widget:UnitDestroyed(unitID)
    RemoveUnit(unitID)
end

function widget:UnitLeftLos(unitID)
    RemoveUnit(unitID)
end

function widget:SelectionChanged()
	dirty = true
end

--------------------------------------------------------------------------------
-- Unit state (same logic as the immediate-mode widget)
--------------------------------------------------------------------------------

-- Units that repair or resupply the Mech they carry
local SUPPORTERS = {}
for _, name in ipairs({"outpost_mechbay", "savior", "j27"}) do
	if UnitDefNames[name] then SUPPORTERS[UnitDefNames[name].id] = true end
end

-- in a Mech Bay, or on a Savior or J-27
local function IsInSupporter(uid)
	local transporterID = Spring.GetUnitTransporter(uid)
	return transporterID and SUPPORTERS[GetUnitDefID(transporterID)] or false
end

-- Which status icons a unit shows right now: { [auraType] = {value = n} } (an icon
-- shows when value > 0), or nil when none. Shared with the unit card through
-- WG.MCLUnitAuras so both always show the same markers.
local function ComputeAuras(uid)
	local n = Spring.GetGameFrame()
	local friendlyUnit = Spring.AreTeamsAllied(Spring.GetUnitTeam(uid), Spring.GetMyTeamID())
	local heat = (GetUnitRulesParam(uid, "heat") or 0) > 50
	local shutdown = (GetUnitRulesParam(uid, "shutdown") or 0)
	local damage = (GetUnitRulesParam(uid, "limblost") or 0) > 0
	local outofammo = GetUnitRulesParam(uid, "outofammo") or 0
	local running = GetUnitRulesParam(uid, "running") or 0
	local narc = GetUnitRulesParam(uid, "NARC") or 0
	local tag = GetUnitRulesParam(uid, "TAG") or 0
	local ppc = GetUnitRulesParam(uid, "PPC_HIT") or 0
	local missilelock = GetUnitRulesParam(uid, "ENEMY_MISSILE_LOCK") or 0
	local nolock = GetUnitRulesParam(uid, "MISSILE_TARGET_JAMMED") or 0
	local ecm = (GetUnitRulesParam(uid, "FRIENDLY_ECM") or 0) - n + 5
	local eccm = (GetUnitRulesParam(uid, "ENEMY_ECM") or 0) - n + 5
	local friendlyecm = ecm > 0 and friendlyUnit
	local enemyeccm = eccm > 0 and friendlyUnit
	local enemyecm = ecm > 0 and not friendlyUnit
	-- a Militia Repair Yard mends Mechs where they stand and notes the frame, about once a second
	local yardRepair = GetUnitRulesParam(uid, "yard_repair")
	local supported = IsInSupporter(uid) or (yardRepair and n - yardRepair < 45)
	local perk = (GetUnitRulesParam(uid, "perk_xp") or 0) == 100 and not GetUnitRulesParam(uid, "perk_fully")
	if (shutdown + outofammo + running + narc + tag + ppc + missilelock + nolock) > 0 -- numerical
	or (heat or damage or friendlyecm or enemyeccm or enemyecm or supported or perk) then -- bools
		return
		{
			["heat"] = {
				value = heat and 1 or nil,
			},
			["shutdown"] = {
				value = shutdown,
			},
			["damage"] = {
				value = damage and 1 or nil,
			},
			["noammo"] = {
				value = outofammo,
			},
			["run"] = {
				value = running,
			},
			["narc"] = {
				value = narc,
			},
			["tag"] = {
				value = tag - n + 5,
			},
			["ppc"] = {
				value = ppc,
			},
			["missilelock"] = {
				value = missilelock - n + 30 * 3,
			},
			["nolock"] = {
				value = nolock - n + 5,
			},
			["ecmprotection"] = {
				value = friendlyecm and 1 or nil,
			},
			["eccm"] = {
				value = enemyeccm and 1 or nil,
			},
			["ecmprotectionenemy"] = {
				value = enemyecm and 1 or nil,
			},
			["supported"] = {
				value = supported and 1 or nil,
			},
			["xp"] = {
				value = perk and 1 or nil,
			},
		}
	end
	return nil
end
-- shared with the unit card (mcl_gui_unitcard.lua); stays usable even if GL4 init fails
WG.MCLUnitAuras = { order = AURA_ORDER, Compute = ComputeAuras, Texture = AuraTexture }

local function GenerateUnitGraphics(uid, udid, getAuras)

	--General
	local ud = UnitDefs[udid]
	if not unitData[uid] then
        unitData[uid] = {}
    end
    unitData[uid].display = false
    unitData[uid].frame = currentFrame

	-- Don't show transported, except for the status icons of a Mech being repaired or resupplied
	local inSupporter = IsInSupporter(uid)
	unitData[uid].iconsOnly = inSupporter
	if not Spring.ValidUnitID(uid)
	or (Spring.GetUnitTransporter(uid) and not inSupporter)
	or ud.name:find("beacon") -- TODO: cache IDs rather than string comp!
	or ud.name:find("dropzone")
	or ud.name:find("crate")
	or ud.customParams.foundation
	or ud.customParams.invincible then
        return false
	end

	local bars = unitBars[uid]
	if not bars then
		unitBars[uid] = {}
		getAuras = true
		bars = unitBars[uid]
		local _,maxHP = GetUnitHealth(uid)
		if maxHP then
			bars.health = {}
			bars.health.color = {0,0,0,0.8}
		end
			if ud.transportCapacity > 0 and ud.customParams.baseclass == "vehicle" and not ud.customParams.support then -- APC
				bars.apc = {}
				bars.apc.max = 5 -- TODO: read squad size
				bars.apc.color = {0, 0, 1, 0.8}
			end
		if Spring.IsUnitAllied(uid) then
            if ud.customParams.maxammo then
                bars.ammo = {}
                bars.ammo.max = ud.customParams.maxammo
                bars.ammo.color = {1.0, 1.0, 0, 0.8}
            end
            if reloadDataList[udid] and ud.customParams.baseclass == "mech" then
                bars.reload = {}
                bars.reload.max = 1
                bars.reload.color = {0, 0.5, 0.9, 0.8}
            end
			local currSalvage, maxSalvage = Spring.GetUnitHarvestStorage(uid) -- TODO: cache BRVs
			if currSalvage then
				bars.salvage = {}
				bars.salvage.color = {0.77647, 0.88627, 1, 0.8} --198\226\255
			end
			local recovery = GetUnitRulesParam(uid, "recover")
			if recovery then
				bars.recovery = {}
				bars.recovery.color = {1, 0.65, 0, 0.8}
			end
        end
	end

	local display = false



	-- HEALTH
	if bars.health then
		local curHP,maxHP,paradmg = GetUnitHealth(uid)

		curHP = math.max(0, curHP)
		local pct = (curHP / maxHP)
		local health = bars.health
		health.cur = curHP
		health.max = maxHP
		health.pct = pct -- the shader reads live health from the unit uniform buffer
		if (mathFloor(maxHP) ~= mathFloor(curHP)) and (curHP > 0) then
			display = true
		end
	end


	-- AMMO
	if bars.ammo then
		local maxAmmo = ud.customParams.maxammo
		local curAmmo = GetUnitRulesParam(uid, "ammo")
		if(curAmmo) then
			bars.ammo.cur = curAmmo
			bars.ammo.pct = curAmmo / maxAmmo
			if(mathFloor(maxAmmo) ~= mathFloor(curAmmo)) then
				display = true
			end
		end
	end


	-- RELOAD
	if bars.reload then
		local reloadData = reloadDataList[udid]
		local primaryWeapon, reloadTime = reloadData[1], reloadData[2]
		bars.reload.pct = nil
		if reloadTime >= MIN_RELOAD_TIME then
			local _, reloaded, reloadFrame = GetUnitWeaponState(uid, primaryWeapon)
			if not reloaded then
				local percentage = 1 - (((reloadFrame or 0) - currentFrame ) / 30) / reloadTime
				if percentage >= 0 then
					bars.reload.cur = percentage
					bars.reload.pct = percentage
					-- the shader animates the bar from these between rebuilds
					bars.reload.reloadFrame = reloadFrame or 0
					bars.reload.reloadFrames = reloadTime * 30
					display = true
				end
			end
		end
	end

	-- SALVAGE
	if bars.salvage then
		local currSalvage, maxSalvage = Spring.GetUnitHarvestStorage(uid)
		if currSalvage > 0 then
			local percentage = math.min(1, currSalvage/maxSalvage)
			bars.salvage.cur = percentage
			bars.salvage.pct = percentage
			display = true
		else
			bars.salvage.pct = nil
		end
	end

	if bars.recovery then
		local recovery = GetUnitRulesParam(uid, "recover")
		bars.recovery.pct = (tonumber(recovery) or 0)/100
		display = true
	end

	-- APC
	if bars.apc then
		local passengers = Spring.GetUnitIsTransporting(uid)
		local percentage = math.min(1, (passengers and #passengers or 0)/bars.apc.max)
		bars.apc.cur = percentage
		bars.apc.pct = percentage
		display = true
	end

	-- AURAS

	if getAuras and udid ~= MINE_UDID then
		unitAuras[uid] = ComputeAuras(uid)
	end

	unitData[uid].display = unitAuras[uid] or display
	return true
end

--------------------------------------------------------------------------------
-- Instance building
--------------------------------------------------------------------------------

local instanceCache = {}
for i = 1, INSTANCE_STEP do instanceCache[i] = 0 end
local NO_UV = {0, 0, 1, 1}

-- Coordinates are in the unit's billboard plane, origin at the unit's base, y up,
-- like the old gl.Billboard + gl.Translate(0, -radius, 0) setup. Every coordinate is
-- (radius part, baked here) + (multiplier) * h, where h is the camera height scale the
-- shader computes. kind 1 = fill bar; valueMode 0 static, 1 health, 2 reload.
local function PushQuad(uid, rx1, ry1, rx2, ry2, hx1, hy1, hx2, hy2, r, g, b, a, uv, kind, valueMode, alphaMode, d1, d2, d3, d4)
	local c = instanceCache
	c[1], c[2], c[3], c[4] = rx1, ry1, rx2, ry2
	c[5], c[6], c[7], c[8] = hx1, hy1, hx2, hy2
	c[9], c[10], c[11], c[12] = r, g, b, a
	local textured = uv and 1 or 0
	uv = uv or NO_UV
	c[13], c[14], c[15], c[16] = uv[1], uv[2], uv[3], uv[4]
	c[17], c[18], c[19], c[20] = kind, valueMode, alphaMode, textured
	c[21], c[22], c[23], c[24] = d1 or 0, d2 or 0, d3 or 0, d4 or 0
	c[25], c[26], c[27], c[28] = 0, 0, 0, 0
	InstanceVBOTable.pushElementInstance(instanceTable, c, nil, nil, true, uid)
end

local function PushTypeIcon(uid, udid, radius, display)
	local uv = atlasUV[ICON_TYPE[udid]]
	if not uv then return end
	local r, g, b = GetTeamColor(GetUnitTeam(uid))
	if IsUnitSelected(uid) then
		r, g, b = 1, 1, 1
	end
	local scale = ICON_SCALE[udid] or 1
	-- old: TexRect(radius*-0.65 - 16h, -8h, radius*-0.65, 8h)
	PushQuad(uid,
		radius * -0.65, -radius, radius * -0.65, -radius,
		-16 * scale, -8 * scale, 0, 8 * scale,
		r, g, b, 1, uv, 0, 0, 1, 0, 0, display and 1 or 0, 0)
end

local function PushAura(uid, num, auraType, radius)
	local uv = atlasUV[AuraTexture(auraType)]
	if not uv then return end
	-- old: scale = 1.2 * 1.5h = 1.8h, iconwidth = 9h,
	-- TexRect(radius*-0.55 - scale + iconwidth*num, -1.5*scale - iconwidth, ... + iconwidth, -1.5*scale)
	local left = -1.8 + 9 * num
	PushQuad(uid,
		radius * -0.55, -radius, radius * -0.55, -radius,
		left, -11.7, left + 9, -2.7,
		1, 1, 1, 1, uv, 0, 0, 0)
end

local function PushBar(uid, barNum, radius, bardata, valueMode)
	-- old DrawBar: hs = 0.75h, x1 = -0.6R, x2 = R, y1 = (2b-1)h, y2 = (2b+1)h
	-- background (x1 - hs, y1 - (b == 0 and hs or 0), x2 + hs, y2), fill (x1, y1, x1 + 1.6R*pct, y2 - hs)
	local y1 = 2 * barNum - 1
	local y2 = 2 * barNum + 1
	local bgBottom = y1 - ((barNum == 0) and 0.75 or 0)
	PushQuad(uid,
		radius * -0.6, -radius, radius, -radius,
		-0.75, bgBottom, 0.75, y2,
		0, 0, 0, 1, nil, 0, 0, 0)
	local color = bardata.color
	local d1, d2 = bardata.pct or 0, 0
	if valueMode == 2 then
		d1, d2 = bardata.reloadFrame or 0, bardata.reloadFrames or 1
	end
	PushQuad(uid,
		radius * -0.6, -radius, radius, -radius,
		0, y1, 0, y2 - 0.75,
		color[1], color[2], color[3], color[4] or 1, nil, 1, valueMode, 0,
		d1, d2, 0, (valueMode == 1) and 1 or 0)
end

local lastAuraFrame = -AURA_INTERVAL

local function RebuildInstances()
	InstanceVBOTable.clearInstanceTable(instanceTable)

	local newSpectatedTeam = GetLocalTeamID()
	if spectatedTeam ~= newSpectatedTeam then
		-- switching team/perspective: drop cached data (the old widget did this every frame
		-- because spectatedTeam was never stored)
		spectatedTeam = newSpectatedTeam
		unitData = {}
		unitBars = {}
		unitAuras = {}
	end

	local getAuras = false
	if currentFrame - lastAuraFrame >= AURA_INTERVAL then
		getAuras = true
		lastAuraFrame = currentFrame
	end

	-- third-person direct control has its own markers instead of the type icons
	-- (gui_shooter_control.lua), and shows nothing beyond the end of its view
	local shooter = WG.MCLShooterControl
	local thirdPerson = shooter and shooter.IsThirdPerson()

	local visible = GetVisibleUnits(ALL_UNITS, iconDist, false)
	for i = 1, #visible do
		local uid = visible[i]
		local udid = GetUnitDefID(uid)
		if thirdPerson and not shooter.IsInSight(uid) then udid = nil end

		--Verify we can really access information about this unit.
		--This should solve issues when switching spectated team
		if udid then
			local data = unitData[uid]
			if not data or data.frame < currentFrame or getAuras then
				local success = GenerateUnitGraphics(uid, udid, getAuras)
				unitData[uid].valid = success
				data = unitData[uid]
			end

			local display = (data.display or IsUnitSelected(uid)) and data.valid

			if display or SHOW_ICON[udid] then
				local radius = GetUnitRadius(uid) or 0
				if radius <= 4 then radius = radius * 7 end

				if ICON_TYPE[udid] and not thirdPerson then
					PushTypeIcon(uid, udid, radius, display and not data.iconsOnly)
				end

				if display then
					local auras = unitAuras[uid]
					if auras then
						local counter = 0
						for _, auraType in ipairs(AURA_ORDER) do
							local aura = auras[auraType]
							if aura and aura.value and aura.value > 0 then
								PushAura(uid, counter, auraType, radius)
								counter = counter + 1
							end
						end
					end

					local bars = unitBars[uid]
					if bars and not data.iconsOnly then
						local counter = 0
						for _, barName in ipairs(BAR_ORDER) do
							local bardata = bars[barName]
							if bardata and bardata.pct then
								local valueMode = (barName == "health" and 1) or (barName == "reload" and 2) or 0
								PushBar(uid, counter, radius, bardata, valueMode)
								counter = counter + 1
							end
						end
					end
				end
			end
		end
	end

	InstanceVBOTable.uploadAllElements(instanceTable)
end

local atlasState -- nil: not built yet, true: ready, false: failed

function widget:DrawGenesis()
	if atlasState ~= nil then return end
	atlasState = BuildAtlas()
	if not atlasState then
		Spring.Echo("[MC:L HealthBars] icon atlas failed, widget disabled")
		widgetHandler:RemoveWidget(self)
	end
end

function widget:Update()
	if not instanceTable or not atlasState then return end
	local now = GetTimer()
	if dirty or not lastRebuild or DiffTimers(now, lastRebuild) >= REBUILD_INTERVAL then
		dirty = false
		lastRebuild = now
		if active and not IsGUIHidden() then
			RebuildInstances()
		else
			InstanceVBOTable.clearInstanceTable(instanceTable)
		end
	end
end

function widget:DrawWorld()
	if not active or IsGUIHidden() or not atlasState then return end
	if not instanceTable or instanceTable.usedElements == 0 then return end

	gl.DepthTest(false)
	gl.DepthMask(false)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	gl.Culling(false)
	gl.Texture(0, atlasTexture)
	healthbarShader:Activate()
	instanceTable.VAO:DrawArrays(GL.TRIANGLES, instanceTable.numVertices, 0, instanceTable.usedElements, 0)
	healthbarShader:Deactivate()
	gl.Texture(0, false)
end
