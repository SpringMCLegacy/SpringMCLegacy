--------------------------------------------------------------------------------
-- GL4 ribbons: trails behind unit pieces (aero wingtip contrails, dropship fins)
-- and behind projectiles (missile trails, PPC tails, AMS tracers).
--
-- Replaces the LUPS Ribbon class for MC:L. Used by LuaRules/Gadgets/lups_emitLupsSfx.lua
-- (unit ribbons) and lups_projectiles.lua (projectile ribbons), shared as GG.FXRibbons.
--
-- A ribbon keeps its last <size> positions (sampled once per game frame, as LUPS did)
-- and is drawn as <size - 1> quads, one instance each, in a single instanced draw.
-- The newest point follows the piece on the GPU (engine unit transform buffer), or,
-- for projectiles, is moved along the projectile's velocity between game frames, so
-- the ribbon stays glued to what it trails.
--
-- Look follows jK's LUPS Ribbon (2008, GPL v2): camera-facing strip, texture u across,
-- v from the oldest point (0) to the newest (1), colour alpha scaled by speed^2 / 30
-- so slow or landing units show no trail, additive blending.
--------------------------------------------------------------------------------

local Ribbons = {}

local spGetGameFrame          = Spring.GetGameFrame
local spValidUnitID           = Spring.ValidUnitID
local spGetUnitPiecePosDir    = Spring.GetUnitPiecePosDir
local spGetUnitVelocity       = Spring.GetUnitVelocity
local spGetProjectilePosition = Spring.GetProjectilePosition
local spGetProjectileVelocity = Spring.GetProjectileVelocity
local spIsPosInLos            = Spring.IsPosInLos
local spIsPosInAirLos         = Spring.IsPosInAirLos
local spGetLocalAllyTeamID    = Spring.GetLocalAllyTeamID
local spGetSpectatingState    = Spring.GetSpectatingState
local spEcho                  = Spring.Echo

local NO_PIECE = 65535
local MAX_SIZE = 32 -- LUPS limit

local DEFAULTS = { -- LUPS Ribbon.Default, the parts used here
	width    = 1,
	size     = 24,
	color    = {0.9, 0.9, 1, 1},
	texture1 = ":c:bitmaps/GPL/Lups/jet.bmp",
}

-- ribbon textures (the LUPS texture1 option); each ribbon picks one by index
local MAX_TEX = 4
local textures = { DEFAULTS.texture1 }
local texIndex = { [DEFAULTS.texture1:lower()] = 0 }

local function TexIndexFor(tex)
	if not tex then return 0 end
	local key = tex:lower()
	local idx = texIndex[key]
	if idx then return idx end
	if #textures >= MAX_TEX then
		spEcho("fx_ribbons_gl4: too many ribbon textures, using the default for " .. tex)
		return 0
	end
	textures[#textures + 1] = tex
	texIndex[key] = #textures - 1
	return #textures - 1
end

--------------------------------------------------------------------------------
-- Shaders
--------------------------------------------------------------------------------

local vsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shader_storage_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 10000

layout (location = 0) in vec4 corner;    // x: side (-1, 1), y: end (0 = A, 1 = B), z: texture u
layout (location = 1) in vec4 pA;        // segment start (world), its texture v
layout (location = 2) in vec4 pB;        // segment end (world), its texture v
layout (location = 3) in vec4 pC;        // point after B (world), w: head slot (0 none, 1 = B, 2 = C)
layout (location = 4) in vec4 color;     // rgba, alpha already scaled by speed
layout (location = 5) in vec4 params;    // width, piece index, texture index, unused
layout (location = 6) in vec4 headVel;   // projectile velocity per frame (head runs ahead between frames)
layout (location = 7) in uvec4 instData; // engine-filled for unit ribbons

uniform int attached = 0;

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

#if USEQUATERNIONS == 0
	layout(std140, binding=0) readonly buffer MatrixBuffer {
		mat4 UnitPieces[];
	};
#else
	//__QUATERNIONDEFS__
#endif

vec3 HeadPos(vec3 cpuPos) {
	if (attached == 0) return cpuPos + headVel.xyz * timeInfo.w;
	uint pieceIndex = uint(params.y + 0.5);
	#if USEQUATERNIONS == 0
		mat4 modelMatrix = UnitPieces[instData.x];
		if (pieceIndex == 65535u) return modelMatrix[3].xyz;
		mat4 pieceMatrix = mat4mix(mat4(1.0), UnitPieces[instData.x + pieceIndex + 1u], modelMatrix[3][3]);
		return (modelMatrix * pieceMatrix)[3].xyz;
	#else
		if (pieceIndex == 65535u) return TransformToMatrix(GetModelWorldTransform(instData.x))[3].xyz;
		return TransformToMatrix(GetPieceWorldTransform(instData.x, pieceIndex))[3].xyz;
	#endif
}

out DataVS {
	vec2 texCoord;
	vec4 ribbonColor;
	flat int texIdx;
};

void main()
{
	if (color.a <= 0.0 || (attached == 1 && (uni[instData.y].composite & 0x00000001u) == 0u)) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // outside the clip volume: no fragments
		return;
	}

	vec3 A = pA.xyz;
	vec3 B = pB.xyz;
	vec3 C = pC.xyz;
	int slot = int(pC.w + 0.5);
	if (slot == 1) B = HeadPos(B);
	if (slot == 2) C = HeadPos(C);

	// LUPS: each point's strip direction runs to the next point; the newest uses the one before
	vec3 P, dir;
	if (corner.y < 0.5) {
		P = A;
		dir = B - A;
	} else {
		P = B;
		dir = (slot == 1) ? (B - A) : (C - B);
	}

	vec4 viewPos = cameraView * vec4(P, 1.0);
	vec3 viewDir = mat3(cameraView) * dir;
	vec3 across = cross(viewDir, viewPos.xyz);
	float len = length(across);
	across = (len > 1e-6) ? across / len : vec3(0.0); // still points: no strip yet
	viewPos.xyz += across * corner.x * params.x;
	gl_Position = cameraProj * viewPos;

	texCoord = vec2(corner.z, (corner.y < 0.5) ? pA.w : pB.w);
	ribbonColor = color;
	texIdx = int(params.z + 0.5);
}
]]

local fsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 20000

uniform sampler2D tex0;
uniform sampler2D tex1;
uniform sampler2D tex2;
uniform sampler2D tex3;

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec2 texCoord;
	vec4 ribbonColor;
	flat int texIdx;
};

out vec4 fragColor;

vec4 TexAt(vec2 uv) {
	if (texIdx == 1) return texture(tex1, uv);
	if (texIdx == 2) return texture(tex2, uv);
	if (texIdx == 3) return texture(tex3, uv);
	return texture(tex0, uv);
}

void main()
{
	fragColor = TexAt(texCoord) * ribbonColor;
}
]]

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local IVT -- gl.InstanceVBOTable
local shader
local quadVBO
local unitTable, projTable
local attachedLoc

local ribbons = {}      -- key -> ribbon
local unitRibbons = {}  -- unitID -> {key = true}
local nextKey = 0       -- ribbon keys
local nextSegKey = 0    -- instance keys


--------------------------------------------------------------------------------
-- Init
--------------------------------------------------------------------------------

local function MakeTable(name, unitAttrib)
	local layout = {
		{ id = 1, name = "pA", size = 4 },
		{ id = 2, name = "pB", size = 4 },
		{ id = 3, name = "pC", size = 4 },
		{ id = 4, name = "color", size = 4 },
		{ id = 5, name = "params", size = 4 },
		{ id = 6, name = "headVel", size = 4 },
		{ id = 7, name = "instData", type = GL.UNSIGNED_INT, size = 4 },
	}
	local t = IVT.makeInstanceVBOTable(layout, 256, name, unitAttrib)
	if not t then return nil end
	t.numVertices = 6
	t.primitiveType = GL.TRIANGLES
	t.vertexVBO = quadVBO -- so a resize rebuilds the VAO with the quad attached
	t.VAO = IVT.makeVAOandAttach(quadVBO, t.instanceVBO)
	return t
end

function Ribbons.Init()
	if not (gl.CreateShader and gl.GetVBO and gl.GetVAO) then
		spEcho("fx_ribbons_gl4: no GL4 support, ribbons disabled")
		return false
	end
	if not (gl.LuaShader and gl.InstanceVBOTable) then
		VFS.Include("modules/graphics/init.lua").Init(gl)
	end
	IVT = gl.InstanceVBOTable

	-- Build the shader directly: LuaShader.CheckShaderUpdates needs string.lines,
	-- which only LuaUI defines, and fails in LuaRules.
	local LuaShader = gl.LuaShader
	local engineDefs = LuaShader.GetEngineUniformBufferDefs()
	local useQuat = (Engine.FeatureSupport and Engine.FeatureSupport.transformsInGL4) and "1" or "0"
	local defines = LuaShader.CreateShaderDefinesString({ USEQUATERNIONS = useQuat })
	local quatDefs = (useQuat == "1") and LuaShader.GetQuaternionDefs() or ""
	local function Fill(src)
		src = src:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end)
		src = src:gsub("//__DEFINES__", function() return defines end)
		src = src:gsub("//__QUATERNIONDEFS__", function() return quatDefs end)
		return src
	end
	shader = LuaShader({
		vertex = Fill(vsSrc),
		fragment = Fill(fsSrc),
		uniformInt = { tex0 = 0, tex1 = 1, tex2 = 2, tex3 = 3 },
	}, "MCL Ribbons GL4")
	if not shader:Initialize() then
		spEcho("fx_ribbons_gl4: failed to compile the ribbon shader, ribbons disabled")
		shader = nil
		return false
	end
	attachedLoc = gl.GetUniformLocation(shader.shaderObj, "attached")

	-- two triangles; corner = side (-1, 1), end (0 = A, 1 = B), texture u (LUPS: 0 at -1)
	quadVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not quadVBO then
		spEcho("fx_ribbons_gl4: failed to create the quad VBO, ribbons disabled")
		return false
	end
	quadVBO:Define(6, { { id = 0, name = "corner", size = 4 } })
	quadVBO:Upload({
		-1, 0, 0, 0,
		 1, 0, 1, 0,
		 1, 1, 1, 0,
		 1, 1, 1, 0,
		-1, 1, 0, 0,
		-1, 0, 0, 0,
	})

	unitTable = MakeTable("MCL unit ribbons GL4", 7)
	projTable = MakeTable("MCL projectile ribbons GL4", nil)
	if not (unitTable and projTable) then
		spEcho("fx_ribbons_gl4: failed to create the instance tables, ribbons disabled")
		return false
	end
	return true
end

--------------------------------------------------------------------------------
-- Ribbon data
--------------------------------------------------------------------------------

local function InSight(x, y, z)
	local _, fullView = spGetSpectatingState()
	if fullView then return true end
	local allyTeam = spGetLocalAllyTeamID()
	return spIsPosInLos(x, y, z, allyTeam) or spIsPosInAirLos(x, y, z, allyTeam)
end

-- Current position and velocity of what the ribbon trails (nil when it is gone).
local function Sample(r)
	if r.unitID then
		local x, y, z = spGetUnitPiecePosDir(r.unitID, r.pieceNum)
		if not x then return nil end
		local vx, vy, vz = spGetUnitVelocity(r.unitID)
		return x, y, z, vx or 0, vy or 0, vz or 0
	end
	local x, y, z = spGetProjectilePosition(r.proID)
	if not x then return nil end
	local vx, vy, vz = spGetProjectileVelocity(r.proID)
	return x, y, z, vx or 0, vy or 0, vz or 0
end

-- Writes all of a ribbon's quads into its table's Lua copy (uploaded once per frame).
-- Points P0..P(q-1) are the stored samples, oldest first, without the newest one;
-- Pq, the head, is the live position (as LUPS).
local function WriteRibbon(r)
	local tbl = r.tbl
	local data = tbl.instanceData
	local q = r.size - 1
	local hist, size, idx = r.hist, r.size, r.idx -- idx: slot of the newest sample
	local function Point(k) -- k = 0..q; q = head (newest sample, moved on the GPU)
		local slot = (idx + 1 + k - 1) % size + 1 -- k = 0: oldest
		if k == q then slot = idx end
		return hist[slot]
	end
	local c = r.color
	local alpha = c[4] * math.min(r.blend, 1)
	if r.proID and not r.visible then alpha = 0 end
	for k = 0, q - 1 do
		local index = tbl.instanceIDtoIndex[r.keys[k + 1]]
		if index then
			local o = (index - 1) * tbl.instanceStep
			local A, B = Point(k), Point(k + 1)
			local C, headSlot
			if k == q - 1 then
				C, headSlot = B, 1
			elseif k == q - 2 then
				C, headSlot = Point(q), 2
			else
				C, headSlot = Point(k + 2), 0
			end
			data[o + 1], data[o + 2], data[o + 3], data[o + 4] = A[1], A[2], A[3], k / q
			data[o + 5], data[o + 6], data[o + 7], data[o + 8] = B[1], B[2], B[3], (k + 1) / q
			data[o + 9], data[o + 10], data[o + 11], data[o + 12] = C[1], C[2], C[3], headSlot
			data[o + 13], data[o + 14], data[o + 15], data[o + 16] = c[1], c[2], c[3], alpha
			data[o + 17], data[o + 18], data[o + 19], data[o + 20] = r.width, r.pieceIndex, r.texIdx, 0
			data[o + 21], data[o + 22], data[o + 23], data[o + 24] = r.vel[1], r.vel[2], r.vel[3], 0
		end
	end
	tbl.dirty = true
end

local function Create(opts, place)
	opts = opts or {}
	local size = opts.size or DEFAULTS.size
	if size > MAX_SIZE then size = MAX_SIZE elseif size < 2 then size = 2 end
	local r = {
		unitID = place.unitID,
		pieceNum = place.pieceNum,
		proID = place.proID,
		tbl = place.unitID and unitTable or projTable,
		size = size,
		width = opts.width or DEFAULTS.width,
		color = opts.color or DEFAULTS.color,
		texIdx = TexIndexFor(opts.texture1),
		pieceIndex = (place.unitID and place.pieceNum) and (place.pieceNum - 1) or NO_PIECE,
		blend = 1,
		vel = { 0, 0, 0 },
		keys = {},
		visible = true,
	}
	local x, y, z, vx, vy, vz = Sample(r)
	if not x then return nil end
	r.hist = {}
	for i = 1, size do r.hist[i] = { x, y, z } end
	r.idx = size
	r.vel[1], r.vel[2], r.vel[3] = vx, vy, vz
	if r.proID then r.visible = InSight(x, y, z) end

	-- unit tables leave the engine-filled instData out of the Lua copy, others keep it
	local blank = {}
	for i = 1, r.tbl.instanceStep do blank[i] = 0 end
	for k = 1, size - 1 do
		nextSegKey = nextSegKey + 1
		r.keys[k] = nextSegKey
		IVT.pushElementInstance(r.tbl, blank, nextSegKey, true, true, r.unitID)
	end
	WriteRibbon(r)
	IVT.uploadAllElements(r.tbl)

	nextKey = nextKey + 1
	ribbons[nextKey] = r
	if r.unitID then
		local ur = unitRibbons[r.unitID]
		if not ur then ur = {}; unitRibbons[r.unitID] = ur end
		ur[nextKey] = true
	end
	return nextKey
end

--------------------------------------------------------------------------------
-- API
--------------------------------------------------------------------------------

-- Ribbon behind unitID's piece (1-based LUPS piecenum, nil = unit origin).
-- opts are LUPS Ribbon options (width, size, color, texture1). Returns a key or nil.
function Ribbons.AddUnit(unitID, pieceNum, opts)
	if not unitTable or (not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID)) then return nil end
	return Create(opts, { unitID = unitID, pieceNum = pieceNum })
end

-- Ribbon behind a projectile. Returns a key or nil.
function Ribbons.AddProjectile(proID, opts)
	if not projTable then return nil end
	return Create(opts, { proID = proID })
end

-- Drops the given instance keys from tbl in one pass and re-uploads it. Used instead
-- of InstanceVBOTable's popElementInstance, whose swap-with-last bookkeeping got out
-- of step on big unit-attached tables (nil element errors, 2026-12-20).
local function Compact(tbl, removed)
	local step = tbl.instanceStep
	local data = tbl.instanceData
	local oldI2K, oldUnits = tbl.indextoInstanceID, tbl.indextoUnitID
	local i2k, k2i = {}, {}
	local units = oldUnits and {} or nil
	local n = 0
	for i = 1, tbl.usedElements do
		local key = oldI2K[i]
		if key ~= nil and not removed[key] and not (oldUnits and not Spring.ValidUnitID(oldUnits[i])) then
			n = n + 1
			if n ~= i then
				local src, dst = (i - 1) * step, (n - 1) * step
				for j = 1, step do data[dst + j] = data[src + j] end
			end
			i2k[n] = key
			k2i[key] = n
			if units then units[n] = oldUnits[i] end
		end
	end
	tbl.usedElements = n
	tbl.indextoInstanceID = i2k
	tbl.instanceIDtoIndex = k2i
	if units then tbl.indextoUnitID = units end
	IVT.uploadAllElements(tbl)
end

local function Forget(key, set)
	local r = ribbons[key]
	if not r then return end
	ribbons[key] = nil
	if r.unitID then
		local ur = unitRibbons[r.unitID]
		if ur then
			ur[key] = nil
			if not next(ur) then unitRibbons[r.unitID] = nil end
		end
	end
	local s = set[r.tbl]
	if not s then s = {}; set[r.tbl] = s end
	for i = 1, #r.keys do s[r.keys[i]] = true end
end

function Ribbons.Remove(key)
	local set = {}
	Forget(key, set)
	for tbl, s in pairs(set) do Compact(tbl, s) end
end

-- Call before the unit ID becomes invalid (UnitDestroyed).
function Ribbons.RemoveUnit(unitID)
	local ur = unitRibbons[unitID]
	if not ur then return end
	local keys = {}
	for key in pairs(ur) do keys[#keys + 1] = key end
	local set = {}
	for i = 1, #keys do Forget(keys[i], set) end
	for tbl, s in pairs(set) do Compact(tbl, s) end
end

-- Once per game frame: store each ribbon's new position, as LUPS Ribbon:Update.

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

function Ribbons.Update(frame)
	if not unitTable then return end
	SweepDead(frame, unitRibbons, Ribbons.RemoveUnit)
	for key, r in pairs(ribbons) do
		local x, y, z, vx, vy, vz = Sample(r)
		if x then
			r.idx = r.idx % r.size + 1
			local p = r.hist[r.idx] -- reuse the oldest sample's table
			p[1], p[2], p[3] = x, y, z
			r.vel[1], r.vel[2], r.vel[3] = vx, vy, vz
			r.blend = (vx * vx + vy * vy + vz * vz) / 30
			if r.proID then r.visible = InSight(x, y, z) end
			WriteRibbon(r)
		end
	end
	if unitTable.dirty then IVT.uploadAllElements(unitTable) end
	if projTable.dirty then IVT.uploadAllElements(projTable) end
end

function Ribbons.Draw()
	if not shader then return end
	local hasUnit = unitTable.usedElements > 0
	local hasProj = projTable.usedElements > 0
	if not (hasUnit or hasProj) then return end
	gl.Culling(false)
	gl.DepthTest(true)
	gl.DepthMask(false)
	gl.Blending(GL.SRC_ALPHA, GL.ONE)
	for i = 1, MAX_TEX do
		gl.Texture(i - 1, textures[i] or textures[1])
	end
	shader:Activate()
	if hasUnit then
		gl.UniformInt(attachedLoc, 1)
		IVT.drawInstanceVBO(unitTable)
	end
	if hasProj then
		gl.UniformInt(attachedLoc, 0)
		IVT.drawInstanceVBO(projTable)
	end
	shader:Deactivate()
	for i = 0, MAX_TEX - 1 do gl.Texture(i, false) end
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	gl.DepthTest(false)
end

function Ribbons.Shutdown()
	for _, tbl in ipairs({ unitTable, projTable }) do
		if tbl then
			if tbl.VAO then tbl.VAO:Delete() end
			if tbl.instanceVBO then tbl.instanceVBO:Delete() end
		end
	end
	unitTable, projTable = nil, nil
	if quadVBO then quadVBO:Delete(); quadVBO = nil end
	if shader then shader:Finalize(); shader = nil end
	ribbons, unitRibbons = {}, {}
end

return Ribbons
