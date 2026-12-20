--------------------------------------------------------------------------------
-- GL4 ECM bubbles: a translucent sphere around a unit with a red rim, plus a faint
-- heat-haze style warp of the image behind it.
--
-- Replaces the LUPS ShieldSphere and ShieldJitter classes, which MC:L drew from LuaUI
-- (gfx_lups_manager + LuaUI/Configs/lupsUnitFXs.lua) for every unit with
-- customParams.ecm. Used by LuaRules/Gadgets/lups_emitLupsSfx.lua (unsynced); the warp
-- is drawn by fx_distortion_gl4.lua's pass through Shields.DrawDistortion.
--
-- Every bubble is one instance of a sphere mesh. Its centre follows the unit on the
-- GPU (engine unit transform buffer) and it hides itself when the unit isn't drawn.
-- "onActive" bubbles are switched on and off here from the unit's active state.
--
-- Look follows jK's LUPS ShieldSphere / ShieldJitter (GPL v2): colour = mix(colour1,
-- colour2, |cos(view angle)| ^ margin), so the rim shows colour1 and the middle colour2;
-- warp offset = (noise.yz - 0.5) * strength * |cos(view angle)|, noise scrolling with
-- game seconds * 0.1.
--------------------------------------------------------------------------------

local Shields = {}

local spValidUnitID      = Spring.ValidUnitID
local spGetUnitIsActive  = Spring.GetUnitIsActive
local spGetGameSeconds   = Spring.GetGameSeconds
local spEcho             = Spring.Echo

local NOISE_TEXTURE = "bitmaps/GPL/Lups/grass5.png" -- LUPS ShieldJitter default
local ACTIVE_CHECK = 8 -- frames between onActive checks

local DEFAULTS = {
	size      = 500,
	margin    = 1,
	colormap1 = { {0.9, 0.2, 0.2, 0.15} },
	colormap2 = { {0, 0, 0, 0} },
	jitter    = 0.002, -- LUPS ShieldJitter strength; 0 = no warp
	jitterSizeAdd = 12, -- the LUPS jitter sphere was 12 elmos bigger than the bubble
}

--------------------------------------------------------------------------------
-- Shaders
--------------------------------------------------------------------------------

local vsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shader_storage_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 10000

layout (location = 0) in vec4 sphere;    // xyz: unit sphere point (= normal), w: unused
layout (location = 1) in vec2 sphereUV;
layout (location = 2) in vec4 posSize;   // offset from the unit centre, radius
layout (location = 3) in vec4 color1;    // rim colour
layout (location = 4) in vec4 color2;    // middle colour
layout (location = 5) in vec4 params;    // margin, warp strength, warp radius, on (0/1)
layout (location = 6) in uvec4 instData; // engine-filled

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

struct SUniformsBuffer {
	uint composite; //     u8 drawFlag; u8 unused1; u16 id;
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

uniform float timer;

out DataVS {
	vec4 col;
	vec2 texCoord;
	flat float warp;
};

void main()
{
	bool drawn = (uni[instData.y].composite & 0x00000001u) != 0u;
	#if WARP == 1
		bool on = params.w > 0.5 && params.y > 0.0;
		float radius = params.z;
	#else
		bool on = params.w > 0.5;
		float radius = posSize.w;
	#endif
	if (!drawn || !on) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // outside the clip volume: no fragments
		return;
	}
	// LUPS bubbles sit at the unit's position, not rotated with it
	vec3 centre = uni[instData.y].drawPos.xyz + posSize.xyz;
	vec3 worldPos = centre + sphere.xyz * radius;
	vec4 viewPos = cameraView * vec4(worldPos, 1.0);
	gl_Position = cameraProj * viewPos;

	vec3 n = normalize(mat3(cameraView) * sphere.xyz);
	vec3 v = normalize(viewPos.xyz);
	float facing = abs(dot(n, v));
	#if WARP == 1
		warp = params.y * facing;
		texCoord = sphereUV + timer;
		col = vec4(0.0);
	#else
		col = mix(color1, color2, pow(facing, params.x));
		texCoord = sphereUV;
		warp = 0.0;
	#endif
}
]]

local fsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 20000

uniform sampler2D noiseMap;

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 col;
	vec2 texCoord;
	flat float warp;
};

out vec4 fragColor;

void main()
{
	#if WARP == 1
		vec2 offset = (texture(noiseMap, texCoord).yz - 0.5) * warp;
		fragColor = vec4(offset, 0.0, 1.0); // summed into the distortion buffer
	#else
		fragColor = col;
	#endif
}
]]

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local IVT
local shader, warpShader
local sphereVBO
local shieldTable
local shields = {}     -- key -> {unitID = , onActive = , on = }
local unitShields = {} -- unitID -> {key = true}
local nextKey = 0
local warpCount = 0    -- bubbles with a warp

local function MakeSphere(rings, sectors)
	local verts = {}
	local function Vertex(r, s)
		local theta = math.pi * r / rings          -- 0 (top) .. pi
		local phi = 2 * math.pi * s / sectors
		local x = math.sin(theta) * math.cos(phi)
		local y = math.cos(theta)
		local z = math.sin(theta) * math.sin(phi)
		local n = #verts
		verts[n + 1], verts[n + 2], verts[n + 3], verts[n + 4] = x, y, z, 0
		verts[n + 5], verts[n + 6] = s / sectors, r / rings
	end
	for r = 0, rings - 1 do
		for s = 0, sectors - 1 do
			Vertex(r, s); Vertex(r + 1, s); Vertex(r + 1, s + 1)
			Vertex(r + 1, s + 1); Vertex(r, s + 1); Vertex(r, s)
		end
	end
	return verts, rings * sectors * 6
end

function Shields.Init()
	if not (gl.CreateShader and gl.GetVBO and gl.GetVAO) then
		spEcho("fx_shields_gl4: no GL4 support, ECM bubbles disabled")
		return false
	end
	if not (gl.LuaShader and gl.InstanceVBOTable) then
		VFS.Include("modules/graphics/init.lua").Init(gl)
	end
	IVT = gl.InstanceVBOTable

	-- Build the shaders directly: LuaShader.CheckShaderUpdates needs string.lines,
	-- which only LuaUI defines, and fails in LuaRules.
	local LuaShader = gl.LuaShader
	local engineDefs = LuaShader.GetEngineUniformBufferDefs()
	local function Fill(src, warp)
		local defines = LuaShader.CreateShaderDefinesString({ WARP = warp })
		src = src:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end)
		src = src:gsub("//__DEFINES__", function() return defines end)
		return src
	end
	shader = LuaShader({ vertex = Fill(vsSrc, 0), fragment = Fill(fsSrc, 0) }, "MCL ECM Bubbles GL4")
	if not shader:Initialize() then
		spEcho("fx_shields_gl4: failed to compile the bubble shader, ECM bubbles disabled")
		shader = nil
		return false
	end
	warpShader = LuaShader({
		vertex = Fill(vsSrc, 1),
		fragment = Fill(fsSrc, 1),
		uniformInt = { noiseMap = 0 },
	}, "MCL ECM Bubble Warp GL4")
	if not warpShader:Initialize() then
		spEcho("fx_shields_gl4: failed to compile the bubble warp shader, no warp")
		warpShader = nil
	end

	local verts, count = MakeSphere(24, 32)
	sphereVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not sphereVBO then
		spEcho("fx_shields_gl4: failed to create the sphere VBO, ECM bubbles disabled")
		return false
	end
	sphereVBO:Define(count, {
		{ id = 0, name = "sphere", size = 4 },
		{ id = 1, name = "sphereUV", size = 2 },
	})
	sphereVBO:Upload(verts)

	local layout = {
		{ id = 2, name = "posSize", size = 4 },
		{ id = 3, name = "color1", size = 4 },
		{ id = 4, name = "color2", size = 4 },
		{ id = 5, name = "params", size = 4 },
		{ id = 6, name = "instData", type = GL.UNSIGNED_INT, size = 4 },
	}
	shieldTable = IVT.makeInstanceVBOTable(layout, 64, "MCL ECM bubbles GL4", 6)
	if not shieldTable then
		spEcho("fx_shields_gl4: failed to create the instance table, ECM bubbles disabled")
		return false
	end
	shieldTable.numVertices = count
	shieldTable.primitiveType = GL.TRIANGLES
	shieldTable.vertexVBO = sphereVBO -- so a resize rebuilds the VAO with the sphere attached
	shieldTable.VAO = IVT.makeVAOandAttach(sphereVBO, shieldTable.instanceVBO)
	return true
end

--------------------------------------------------------------------------------
-- Adding and removing
--------------------------------------------------------------------------------

local function Opt(opts, name)
	local v = opts[name]
	if v == nil then return DEFAULTS[name] end
	return v
end

local function IsActive(unitID)
	local active = spGetUnitIsActive(unitID)
	return active == nil or active
end

-- Writes a bubble's on/off flag into the Lua copy of its instance (params.w).
local function SetOn(key, on)
	local s = shields[key]
	if s.on == on then return false end
	s.on = on
	local index = shieldTable.instanceIDtoIndex[key]
	if index then
		shieldTable.instanceData[(index - 1) * shieldTable.instanceStep + 16] = on and 1 or 0
	end
	return true
end

-- Adds an ECM bubble around unitID. opts: LUPS ShieldSphere options (size, margin,
-- colormap1, colormap2, pos, onActive) plus jitter (warp strength, LUPS ShieldJitter
-- strength). Returns a key for Shields.Remove, or nil.
function Shields.AddUnit(unitID, opts)
	if not shieldTable or (not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID)) then return nil end
	opts = opts or {}
	local pos = opts.pos or {0, 0, 0}
	local size = Opt(opts, "size")
	local c1 = Opt(opts, "colormap1")[1]
	local c2 = Opt(opts, "colormap2")[1]
	local jitter = Opt(opts, "jitter")
	local on = (not opts.onActive) or IsActive(unitID)
	local data = {
		pos[1], pos[2], pos[3], size,
		c1[1], c1[2], c1[3], c1[4] or 1,
		c2[1], c2[2], c2[3], c2[4] or 1,
		Opt(opts, "margin"), jitter, size + Opt(opts, "jitterSizeAdd"), on and 1 or 0,
	}
	for i = #data + 1, shieldTable.instanceStep do data[i] = 0 end -- instData, if the table keeps it
	nextKey = nextKey + 1
	IVT.pushElementInstance(shieldTable, data, nextKey, true, false, unitID)
	shields[nextKey] = { unitID = unitID, onActive = opts.onActive, on = on, warp = jitter > 0 }
	if jitter > 0 then warpCount = warpCount + 1 end
	local us = unitShields[unitID]
	if not us then us = {}; unitShields[unitID] = us end
	us[nextKey] = true
	return nextKey
end

-- Drops the given keys in one pass (no popElementInstance; see fx_distortion_gl4 Compact).
local function Compact(removed)
	local tbl = shieldTable
	local step = tbl.instanceStep
	local data = tbl.instanceData
	local oldI2K, oldUnits = tbl.indextoInstanceID, tbl.indextoUnitID
	local i2k, k2i, units = {}, {}, {}
	local n = 0
	for i = 1, tbl.usedElements do
		local key = oldI2K[i]
		if key ~= nil and not removed[key] and Spring.ValidUnitID(oldUnits[i]) then
			n = n + 1
			if n ~= i then
				local src, dst = (i - 1) * step, (n - 1) * step
				for j = 1, step do data[dst + j] = data[src + j] end
			end
			i2k[n], k2i[key], units[n] = key, n, oldUnits[i]
		end
	end
	tbl.usedElements = n
	tbl.indextoInstanceID, tbl.instanceIDtoIndex, tbl.indextoUnitID = i2k, k2i, units
	IVT.uploadAllElements(tbl)
end

local function Forget(key, set)
	local s = shields[key]
	if not s then return end
	shields[key] = nil
	if s.warp then warpCount = warpCount - 1 end
	local us = unitShields[s.unitID]
	if us then
		us[key] = nil
		if not next(us) then unitShields[s.unitID] = nil end
	end
	set[key] = true
end

function Shields.Remove(key)
	local set = {}
	Forget(key, set)
	if next(set) then Compact(set) end
end

-- Call before the unit ID becomes invalid (UnitDestroyed).
function Shields.RemoveUnit(unitID)
	local us = unitShields[unitID]
	if not us then return end
	local set = {}
	local keys = {}
	for key in pairs(us) do keys[#keys + 1] = key end
	for i = 1, #keys do Forget(keys[i], set) end
	Compact(set)
end

-- Once per game frame: switches onActive bubbles with their unit (every 8 frames).

-- Units that died without our RemoveUnit (an effect added during the death animation,
-- after UnitDestroyed) would make the next upload fail: drop them every second.
local function SweepDead(frame, byUnit, removeUnit)
	if frame % 30 ~= 0 then return end
	local dead
	for unitID in pairs(byUnit) do
		if not Spring.ValidUnitID(unitID) then dead = dead or {}; dead[#dead + 1] = unitID end
	end
	if dead then for i = 1, #dead do removeUnit(dead[i]) end end
end

function Shields.Update(frame)
	if not shieldTable then return end
	SweepDead(frame, unitShields, Shields.RemoveUnit)
	if frame % ACTIVE_CHECK ~= 0 then return end
	local changed = false
	for key, s in pairs(shields) do
		if s.onActive and spValidUnitID(s.unitID) then
			if SetOn(key, IsActive(s.unitID)) then changed = true end
		end
	end
	if changed then IVT.uploadAllElements(shieldTable) end
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

function Shields.Draw()
	if not shader or shieldTable.usedElements == 0 then return end
	gl.DepthTest(true)
	gl.DepthMask(false)
	gl.Culling(GL.FRONT) -- LUPS: the far side only, so it reads as a bubble from inside too
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	shader:Activate()
	IVT.drawInstanceVBO(shieldTable)
	shader:Deactivate()
	gl.Culling(false)
	gl.DepthTest(false)
end

function Shields.HasWarp()
	return warpShader ~= nil and warpCount > 0
end

-- The warp, called by fx_distortion_gl4 while its offset buffer is bound.
function Shields.DrawDistortion()
	if not warpShader or warpCount <= 0 then return end
	gl.Culling(GL.FRONT)
	gl.Texture(0, NOISE_TEXTURE)
	warpShader:Activate()
	warpShader:SetUniform("timer", spGetGameSeconds() * 0.1)
	IVT.drawInstanceVBO(shieldTable)
	warpShader:Deactivate()
	gl.Texture(0, false)
	gl.Culling(false)
end

function Shields.Shutdown()
	if shieldTable then
		if shieldTable.VAO then shieldTable.VAO:Delete() end
		if shieldTable.instanceVBO then shieldTable.instanceVBO:Delete() end
		shieldTable = nil
	end
	if sphereVBO then sphereVBO:Delete(); sphereVBO = nil end
	if shader then shader:Finalize(); shader = nil end
	if warpShader then warpShader:Finalize(); warpShader = nil end
	shields, unitShields, warpCount = {}, {}, 0
end

return Shields
