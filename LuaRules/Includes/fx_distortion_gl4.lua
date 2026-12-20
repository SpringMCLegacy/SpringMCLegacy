--------------------------------------------------------------------------------
-- GL4 screen distortion (heat haze, ground wash, vents, hover skirts, flamer heat,
-- mech overheat, explosion shockwaves).
--
-- Replaces the LUPS JitterParticles2 and ShockWave classes and their
-- distortionFBO post pass for MC:L. Used from LuaRules unsynced through
-- GG.FXDistortion, which LuaRules/Gadgets/lups_emitLupsSfx.lua sets up and draws.
--
-- How it draws (as LUPS did): each frame anything distorts, the depth buffer is
-- copied and every distortion sprite adds its screen offset into a float buffer,
-- depth-tested against the scene so units and terrain in front hide it.
-- Overlapping sprites add up, which is what makes dense effects (ground wash,
-- exhaust haze) visible. Then one full-screen pass redraws the screen through
-- those offsets.
--
-- Every LUPS particle becomes one GPU instance holding the same random start
-- values LUPS rolled; age, repeat cycles, growth and fade are worked out in the
-- vertex shader from the game frame, so Lua does nothing per frame except move
-- projectile-attached effects.
--
-- Particle and shockwave maths follow jK's LUPS classes (2008, GPL v2).
--------------------------------------------------------------------------------

local Distortion = {}

local spGetGameFrame          = Spring.GetGameFrame
local spValidUnitID           = Spring.ValidUnitID
local spGetProjectilePosition = Spring.GetProjectilePosition
local spGetViewGeometry       = Spring.GetViewGeometry
local spEcho                  = Spring.Echo

local rand  = math.random
local cos   = math.cos
local sin   = math.sin
local sqrt  = math.sqrt
local twopi = 2 * math.pi
local degreeToPI = math.pi / 180

local spIsPosInLos            = Spring.IsPosInLos
local spIsPosInAirLos         = Spring.IsPosInAirLos
local spGetLocalAllyTeamID    = Spring.GetLocalAllyTeamID
local spGetSpectatingState    = Spring.GetSpectatingState

local INFINITE = 1e9
local NO_PIECE = 65535

local PARTICLE_DEFAULTS = { -- LUPS JitterParticles2.Default
	emitVector    = {0, 1, 0},
	pos           = {0, 0, 0},
	partpos       = "0,0,0",
	count         = 1,
	life          = 0,
	lifeSpread    = 0,
	delaySpread   = 0,
	emitRot       = 0,
	emitRotSpread = 0,
	force         = {0, 0, 0},
	forceExp      = 1,
	speed         = 0,
	speedSpread   = 0,
	speedExp      = 1,
	size          = 0,
	sizeSpread    = 0,
	sizeGrowth    = 0,
	sizeExp       = 1,
	texture       = "bitmaps/GPL/Lups/mynoise.png",
	strength      = 1,
	scale         = 1,
	animSpeed     = 1,
	heat          = 0,
	repeatEffect  = false,
}

-- noise textures (the LUPS "texture" option); each effect picks one by index
local MAX_NOISE = 4
local noiseTextures = { "bitmaps/GPL/Lups/mynoise.png" }
local noiseIndex = { [noiseTextures[1]:lower()] = 0 }

local function NoiseIndexFor(tex)
	if not tex then return 0 end
	local key = tex:lower()
	local idx = noiseIndex[key]
	if idx then return idx end
	if #noiseTextures >= MAX_NOISE then
		spEcho("fx_distortion_gl4: too many noise textures, using the default for " .. tex)
		return 0
	end
	noiseTextures[#noiseTextures + 1] = tex
	noiseIndex[key] = #noiseTextures - 1
	return #noiseTextures - 1
end

--------------------------------------------------------------------------------
-- Shaders
--------------------------------------------------------------------------------

local unitBufferDefs = [[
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

mat4 AttachMatrix(uvec4 inst, uint pieceIndex) {
	#if USEQUATERNIONS == 0
		mat4 modelMatrix = UnitPieces[inst.x];
		if (pieceIndex == 65535u) return modelMatrix;
		mat4 pieceMatrix = mat4mix(mat4(1.0), UnitPieces[inst.x + pieceIndex + 1u], modelMatrix[3][3]);
		return modelMatrix * pieceMatrix;
	#else
		if (pieceIndex == 65535u) return TransformToMatrix(GetModelWorldTransform(inst.x));
		return TransformToMatrix(GetPieceWorldTransform(inst.x, pieceIndex));
	#endif
}
]]

local particleVS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shader_storage_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 10000

layout (location = 0) in vec4 corner;      // xy: 0..1 quad corner
layout (location = 1) in vec4 posLife;     // start pos (effect space), particle life (frames)
layout (location = 2) in vec4 dirDelay;    // travel vector (speed * life), delay (frames)
layout (location = 3) in vec4 sizeAnim;    // sizeStart, sizeEnd, animDir.xy
layout (location = 4) in vec4 forceExp;    // force * effect life, forceExp
layout (location = 5) in vec4 expsPeriod;  // speedExp, sizeExp, repeat period (0 = none), animSpeed
layout (location = 6) in vec4 distParams;  // strength, scale, heat, noise index
layout (location = 7) in vec4 timing;      // first frame, end frame, piece index, z sign
layout (location = 8) in vec4 origin;      // world origin (unattached effects)
layout (location = 9) in uvec4 instData;   // engine-filled for unit-attached effects

uniform int attached = 0;

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__
//__UNITBUFFERDEFS__

out DataVS {
	vec4 texCoords;
	flat float strength;
	flat float heat;
	flat int noiseIdx;
};

void Hide() { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); }

void main()
{
	float frameNow = timeInfo.x + timeInfo.w;
	float t = frameNow - timing.x;
	if (t < 0.0 || timeInfo.x >= timing.y) { Hide(); return; }
	if (expsPeriod.z > 0.0) t = mod(t, expsPeriod.z);

	float life = (t - dirDelay.w) / posLife.w; // 0..1 over the particle's life
	if (life <= 0.0 || life > 1.0) { Hide(); return; }

	mat4 worldMat = mat4(1.0);
	if (attached == 1) {
		if ((uni[instData.y].composite & 0x00000001u) == 0u) { Hide(); return; }
		worldMat = AttachMatrix(instData, uint(timing.z + 0.5));
	} else {
		worldMat[3].xyz = origin.xyz;
	}

	// LUPS JitterParticles2 vertex maths
	vec2 attrib = vec2(1.0) - pow(vec2(1.0 - life), abs(expsPeriod.xy));
	if (expsPeriod.y < 0.0) attrib.y = 1.0 - attrib.y;
	attrib.y = sizeAnim.x + attrib.y * sizeAnim.y;

	vec3 forceV = (1.0 - pow(1.0 - life, abs(forceExp.w))) * forceExp.xyz;
	vec3 local = posLife.xyz + attrib.x * dirDelay.xyz + forceV;
	local.z *= timing.w; // LUPS draws piece effects with z mirrored

	vec4 viewPos = cameraView * (worldMat * vec4(local, 1.0));
	viewPos.xy += (corner.xy - 0.5) * attrib.y;
	gl_Position = cameraProj * viewPos;

	float animTime = timeInfo.x * 0.01 * expsPeriod.w;
	texCoords.st = (corner.xy + sizeAnim.zw * animTime) * distParams.y;
	texCoords.pq = (corner.xy - 0.5) * 2.0;
	strength = (1.0 - life) * distParams.x;
	heat = distParams.z;
	noiseIdx = int(distParams.w + 0.5);
}
]]

local particleFS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 20000

uniform sampler2D noise0;
uniform sampler2D noise1;
uniform sampler2D noise2;
uniform sampler2D noise3;
//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 texCoords;
	flat float strength;
	flat float heat;
	flat int noiseIdx;
};

out vec4 fragColor;

vec4 NoiseAt(vec2 uv) {
	if (noiseIdx == 1) return texture(noise1, uv);
	if (noiseIdx == 2) return texture(noise2, uv);
	if (noiseIdx == 3) return texture(noise3, uv);
	return texture(noise0, uv);
}

void main()
{
	float r2 = dot(texCoords.pq, texCoords.pq);
	if (r2 >= 1.0) discard;
	float fade = smoothstep(1.0, 0.0, r2);

	vec2 offset = (NoiseAt(texCoords.st).xy - 0.5) * strength * fade;
	fragColor = vec4(offset, length(offset) * heat, 1.0); // summed into the distortion buffer
}
]]

local shockVS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 30000

layout (location = 0) in vec4 corner;     // xy: 0..1 quad corner
layout (location = 1) in vec4 posStart;   // world pos, first frame
layout (location = 2) in vec4 params;     // growth per frame, life (frames)

uniform vec4 screenInfo; // vpx, vpy, 1/vsx, 1/vsy

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

out DataVS {
	vec2 texCoord;
	flat vec2 center;
	flat float lifeLeft;
};

void main()
{
	float t = timeInfo.x + timeInfo.w - posStart.w;
	if (t < 0.0 || t >= params.y) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }

	float radius = params.x * t;
	lifeLeft = 1.0 - t / params.y;

	vec4 viewPos = cameraView * vec4(posStart.xyz, 1.0);
	// LUPS pulled the ring ~30 elmos towards the camera so the ground doesn't cut it
	viewPos.xyz += normalize(-viewPos.xyz) * 30.0;
	texCoord = (corner.xy - 0.5) * 2.0;
	viewPos.xy += texCoord * radius;
	gl_Position = cameraProj * viewPos;

	vec4 c = cameraViewProj * vec4(posStart.xyz, 1.0);
	center = (c.xy / c.w * 0.5 + 0.5) / screenInfo.zw + screenInfo.xy;
}
]]

local shockFS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 40000

uniform vec4 screenInfo; // vpx, vpy, 1/vsx, 1/vsy

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec2 texCoord;
	flat vec2 center;
	flat float lifeLeft;
};

out vec4 fragColor;

void main()
{
	// LUPS ShockWave: a gaussian ring pushing the image outwards
	float dist = (length(texCoord) - 0.6) * 2.5;
	if (dist > 1.0) discard;
	float distortion = exp(-0.5 * pow(-dist * 8.0 + 4.0, 2.0)) * 0.15;
	if (distortion < 0.0005) discard;
	float safeDist = (dist < 0.0) ? min(dist, -0.05) : max(dist, 0.05);

	vec2 d = gl_FragCoord.xy - center;
	vec2 offset = (d / safeDist) * screenInfo.zw * distortion * lifeLeft;
	fragColor = vec4(offset, 0.0, 1.0); // summed into the distortion buffer
}
]]

-- full-screen pass: redraw the screen copy through the summed offsets (LUPS distortionFBO)
local compositeVS = [[
#version 420
#line 50000
layout (location = 0) in vec4 corner; // xy: 0..1
out vec2 uv;
void main() {
	uv = corner.xy;
	gl_Position = vec4(corner.xy * 2.0 - 1.0, 0.0, 1.0);
}
]]

local compositeFS = [[
#version 420
#line 60000
uniform sampler2D offsetTex;
uniform sampler2D screenTex;
uniform int debugView = 0; // 1: tint every distortion sprite (/luarules fxdebug)
in vec2 uv;
out vec4 fragColor;
void main() {
	vec4 offset = texture(offsetTex, uv);
	if (offset.a < 0.5) discard; // nothing distorts this pixel
	fragColor = texture(screenTex, uv + offset.xy);
	fragColor.rgb += offset.z; // heat brightening
	fragColor.a = 1.0;
	if (debugView == 1) {
		// green: sprite coverage, red: offset strength, blue: heat
		vec3 tint = vec3(clamp(length(offset.xy) * 300.0, 0.0, 1.0), 0.35, clamp(abs(offset.z) * 5.0, 0.0, 1.0));
		fragColor.rgb = mix(fragColor.rgb, tint, 0.5);
	}
}
]]

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local IVT
local particleShader, shockShader
local quadVBO
local unitTable, worldTable, shockTable
local screenTex, depthTex, offsetTex, offsetFBO
local compositeShader
local fullQuadVAO -- full-screen quad for the composite pass
local vsx, vsy, vpx, vpy = 1, 1, 0, 0
local attachedLoc
local debugView = false -- tint distortion sprites, toggled with /luarules fxdebug

local effects = {}       -- handle -> {kind, keys, unitID, endFrame, projectile, origin}
local unitEffects = {}   -- unitID -> {handle = true}
local projectileEffects = {} -- handle -> true for effects following a projectile
local nextHandle = 0
local nextKey = 0
local instanceData = {}

local function MakeShader(vs, fs, uniformInt, name)
	local LuaShader = gl.LuaShader
	local engineDefs = LuaShader.GetEngineUniformBufferDefs()
	local useQuat = (Engine.FeatureSupport and Engine.FeatureSupport.transformsInGL4) and "1" or "0"
	local defines = LuaShader.CreateShaderDefinesString({ USEQUATERNIONS = useQuat })
	local quatDefs = (useQuat == "1") and LuaShader.GetQuaternionDefs() or ""
	local function Fill(src)
		src = src:gsub("//__UNITBUFFERDEFS__", function() return unitBufferDefs end)
		src = src:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end)
		src = src:gsub("//__DEFINES__", function() return defines end)
		src = src:gsub("//__QUATERNIONDEFS__", function() return quatDefs end)
		return src
	end
	local shader = LuaShader({ vertex = Fill(vs), fragment = Fill(fs), uniformInt = uniformInt }, name)
	if not shader:Initialize() then return nil end
	return shader
end

local PARTICLE_LAYOUT = {
	{ id = 1, name = "posLife", size = 4 },
	{ id = 2, name = "dirDelay", size = 4 },
	{ id = 3, name = "sizeAnim", size = 4 },
	{ id = 4, name = "forceExp", size = 4 },
	{ id = 5, name = "expsPeriod", size = 4 },
	{ id = 6, name = "distParams", size = 4 },
	{ id = 7, name = "timing", size = 4 },
	{ id = 8, name = "origin", size = 4 },
	{ id = 9, name = "instData", type = GL.UNSIGNED_INT, size = 4 },
}

local function MakeTable(layout, name, unitAttrib)
	local t = IVT.makeInstanceVBOTable(layout, 256, name, unitAttrib)
	if not t then return nil end
	t.numVertices = 6
	t.primitiveType = GL.TRIANGLES
	t.vertexVBO = quadVBO -- so a resize rebuilds the VAO with the quad attached
	t.VAO = IVT.makeVAOandAttach(quadVBO, t.instanceVBO)
	return t
end

local GL_RGBA16F = 0x881A
local GL_DEPTH_COMPONENT = 0x1902
local GL_COLOR_ATTACHMENT0 = 0x8CE0

local function FreeScreenTextures()
	if offsetFBO then gl.DeleteFBO(offsetFBO); offsetFBO = nil end
	if screenTex then gl.DeleteTexture(screenTex); screenTex = nil end
	if depthTex then gl.DeleteTexture(depthTex); depthTex = nil end
	if offsetTex then gl.DeleteTexture(offsetTex); offsetTex = nil end
end

local function MakeScreenTex()
	FreeScreenTextures()
	vsx, vsy, vpx, vpy = spGetViewGeometry()
	screenTex = gl.CreateTexture(vsx, vsy, {
		min_filter = GL.LINEAR,
		mag_filter = GL.LINEAR,
		wrap_s = GL.CLAMP_TO_EDGE,
		wrap_t = GL.CLAMP_TO_EDGE,
	})
	depthTex = gl.CreateTexture(vsx, vsy, {
		format = GL_DEPTH_COMPONENT,
		min_filter = GL.NEAREST,
		mag_filter = GL.NEAREST,
		wrap_s = GL.CLAMP_TO_EDGE,
		wrap_t = GL.CLAMP_TO_EDGE,
	})
	offsetTex = gl.CreateTexture(vsx, vsy, {
		format = GL_RGBA16F,
		min_filter = GL.NEAREST,
		mag_filter = GL.NEAREST,
		wrap_s = GL.CLAMP_TO_EDGE,
		wrap_t = GL.CLAMP_TO_EDGE,
	})
	offsetFBO = gl.CreateFBO({
		color0 = offsetTex,
		depth = depthTex,
		drawbuffers = GL_COLOR_ATTACHMENT0,
	})
	return screenTex and depthTex and offsetTex and offsetFBO and gl.IsValidFBO(offsetFBO)
end

function Distortion.Init()
	if not (gl.CreateShader and gl.GetVBO and gl.GetVAO and gl.CopyToTexture) then
		spEcho("fx_distortion_gl4: no GL4 support, distortion disabled")
		return false
	end
	if not (gl.LuaShader and gl.InstanceVBOTable) then
		VFS.Include("modules/graphics/init.lua").Init(gl)
	end
	IVT = gl.InstanceVBOTable

	particleShader = MakeShader(particleVS, particleFS,
		{ noise0 = 1, noise1 = 2, noise2 = 3, noise3 = 4 }, "MCL Distortion Particles GL4")
	shockShader = MakeShader(shockVS, shockFS, {}, "MCL Shockwaves GL4")
	compositeShader = MakeShader(compositeVS, compositeFS, { offsetTex = 0, screenTex = 1 }, "MCL Distortion Composite GL4")
	if not (particleShader and shockShader and compositeShader) then
		spEcho("fx_distortion_gl4: shader compile failed, distortion disabled")
		return false
	end
	attachedLoc = gl.GetUniformLocation(particleShader.shaderObj, "attached")

	quadVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not quadVBO then return false end
	quadVBO:Define(6, { { id = 0, name = "corner", size = 4 } })
	quadVBO:Upload({
		0, 0, 0, 0,
		1, 0, 0, 0,
		1, 1, 0, 0,
		1, 1, 0, 0,
		0, 1, 0, 0,
		0, 0, 0, 0,
	})

	fullQuadVAO = gl.GetVAO()
	if not fullQuadVAO then return false end
	fullQuadVAO:AttachVertexBuffer(quadVBO)

	unitTable = MakeTable(PARTICLE_LAYOUT, "MCL distortion unit", 9)
	worldTable = MakeTable(PARTICLE_LAYOUT, "MCL distortion world", nil)
	shockTable = MakeTable({
		{ id = 1, name = "posStart", size = 4 },
		{ id = 2, name = "params", size = 4 },
	}, "MCL shockwaves", nil)
	if not (unitTable and worldTable and shockTable) then return false end

	if not MakeScreenTex() then
		spEcho("fx_distortion_gl4: could not create the distortion buffer, distortion disabled")
		return false
	end
	return true
end

function Distortion.ViewResize()
	if offsetFBO then MakeScreenTex() end
end

-- Unattached effects are only spawned where the local player can see (LUPS checked
-- LOS / air LOS every frame; unit-attached ones hide with their unit instead).
local function InSight(x, y, z)
	local _, fullView = spGetSpectatingState()
	if fullView then return true end
	local allyTeam = spGetLocalAllyTeamID()
	return spIsPosInLos(x, y, z, allyTeam) or spIsPosInAirLos(x, y, z, allyTeam)
end

--------------------------------------------------------------------------------
-- Particles (LUPS JitterParticles2)
--------------------------------------------------------------------------------

local function Vcross(a, b)
	return { a[2]*b[3] - a[3]*b[2], a[3]*b[1] - a[1]*b[3], a[1]*b[2] - a[2]*b[1] }
end

local function EndFrameFor(start, period, rep)
	if rep == true then return INFINITE end
	if type(rep) == "number" and rep > 1 then return start + period * rep end
	return start + period
end

local function Opt(opts, name)
	local v = opts[name]
	if v == nil then return PARTICLE_DEFAULTS[name] end
	return v
end

-- Rolls the particles of one LUPS JitterParticles2 effect into the instance table.
-- place: {unitID =, pieceNum =} for unit-attached, or {origin = {x,y,z}} for world space.
local function AddParticleEffect(opts, place)
	local frame = spGetGameFrame()
	local life        = Opt(opts, "life")
	local lifeSpread  = Opt(opts, "lifeSpread")
	local delaySpread = Opt(opts, "delaySpread")
	local period = life + lifeSpread + delaySpread
	if period <= 0 then return nil end

	local start = frame + (opts.delay or 0)
	local rep = opts.repeatEffect
	if rep == nil then rep = PARTICLE_DEFAULTS.repeatEffect end
	local endFrame = EndFrameFor(start, period, rep)
	local repeatPeriod = (rep == true or (type(rep) == "number" and rep > 1)) and period or 0

	if opts.partpos and opts.partpos ~= "0,0,0" then
		spEcho("fx_distortion_gl4: partpos code is not supported, ignoring: " .. tostring(opts.partpos))
	end

	-- LUPS: emit basis from the emit vector, plus its emit matrix
	local ev = Opt(opts, "emitVector")
	local up = ev
	local right = Vcross(up, { up[2], up[3], -up[1] })
	local forward = Vcross(up, right)
	local x, y, z = ev[1], ev[2], ev[3]
	local m = { x*x, x*y - z, x*z + y,  x*y + z, y*y, y*z - x,  x*z - y, y*z + x, z*z }

	local force = Opt(opts, "force")
	local forceScale = life + lifeSpread
	local pos = Opt(opts, "pos")
	local emitRot, emitRotSpread = Opt(opts, "emitRot"), Opt(opts, "emitRotSpread")
	local speed, speedSpread = Opt(opts, "speed"), Opt(opts, "speedSpread")
	local size, sizeSpread, sizeGrowth = Opt(opts, "size"), Opt(opts, "sizeSpread"), Opt(opts, "sizeGrowth")
	local strength = Opt(opts, "strength")
	local heat = Opt(opts, "heat")
	local noise = NoiseIndexFor(opts.texture)

	local unitID = place.unitID
	local tbl = unitID and unitTable or worldTable
	local pieceIndex = (unitID and place.pieceNum) and (place.pieceNum - 1) or NO_PIECE
	local zSign = (unitID and place.pieceNum) and -1 or 1
	local origin = place.origin or { 0, 0, 0 }

	local keys = {}
	for i = 1, Opt(opts, "count") do
		local az = rand() * twopi
		local ay = (emitRot + rand() * emitRotSpread) * degreeToPI
		local a, b, c = cos(ay), cos(az) * sin(ay), sin(az) * sin(ay)
		local pLife = life + rand() * lifeSpread
		local s = (speed + rand() * speedSpread) * pLife
		local dx = (up[1]*a - right[1]*b + forward[1]*c) * s
		local dy = (up[2]*a - right[2]*b + forward[2]*c) * s
		local dz = (up[3]*a - right[3]*b + forward[3]*c) * s
		dx, dy, dz = m[1]*dx + m[2]*dy + m[3]*dz, m[4]*dx + m[5]*dy + m[6]*dz, m[7]*dx + m[8]*dy + m[9]*dz
		local delay = rand() * delaySpread
		local sizeStart = size + rand() * sizeSpread
		local sizeEnd = sizeStart + sizeGrowth * pLife

		instanceData[1]  = pos[1]
		instanceData[2]  = pos[2]
		instanceData[3]  = pos[3]
		instanceData[4]  = pLife
		instanceData[5]  = dx
		instanceData[6]  = dy
		instanceData[7]  = dz
		instanceData[8]  = delay
		instanceData[9]  = sizeStart
		instanceData[10] = sizeEnd
		instanceData[11] = math.floor((rand() - 0.5) * 2)
		instanceData[12] = math.floor((rand() - 0.5) * 2)
		instanceData[13] = force[1] * forceScale
		instanceData[14] = force[2] * forceScale
		instanceData[15] = force[3] * forceScale
		instanceData[16] = Opt(opts, "forceExp")
		instanceData[17] = Opt(opts, "speedExp")
		instanceData[18] = Opt(opts, "sizeExp")
		instanceData[19] = repeatPeriod
		instanceData[20] = Opt(opts, "animSpeed")
		instanceData[21] = strength * 0.01
		instanceData[22] = Opt(opts, "scale")
		instanceData[23] = (strength ~= 0) and (heat / strength) or 0
		instanceData[24] = noise
		instanceData[25] = start
		instanceData[26] = math.min(endFrame, INFINITE)
		instanceData[27] = pieceIndex
		instanceData[28] = zSign
		instanceData[29] = origin[1]
		instanceData[30] = origin[2]
		instanceData[31] = origin[3]
		instanceData[32] = 0
		instanceData[33] = 0
		instanceData[34] = 0
		instanceData[35] = 0
		instanceData[36] = 0

		nextKey = nextKey + 1
		keys[#keys + 1] = nextKey
		IVT.pushElementInstance(tbl, instanceData, nextKey, true, true, unitID)
	end
	IVT.uploadAllElements(tbl)

	nextHandle = nextHandle + 1
	effects[nextHandle] = { tbl = tbl, keys = keys, unitID = unitID, endFrame = endFrame }
	if unitID then
		local ue = unitEffects[unitID]
		if not ue then ue = {}; unitEffects[unitID] = ue end
		ue[nextHandle] = true
	end
	return nextHandle
end

-- LUPS JitterParticles2 on a unit piece (pieceNum 1-based, nil = unit origin).
function Distortion.AddUnitParticles(unitID, pieceNum, opts)
	if not unitTable or (not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID)) then return nil end
	return AddParticleEffect(opts or {}, { unitID = unitID, pieceNum = pieceNum })
end

-- LUPS JitterParticles2 at a world position.
function Distortion.AddWorldParticles(x, y, z, opts)
	if not worldTable or not InSight(x, y, z) then return nil end
	return AddParticleEffect(opts or {}, { origin = { x, y, z } })
end

-- LUPS JitterParticles2 following a projectile; removed with Distortion.Remove.
function Distortion.AddProjectileParticles(proID, opts)
	if not worldTable then return nil end
	local x, y, z = spGetProjectilePosition(proID)
	if not x or not InSight(x, y, z) then return nil end
	local handle = AddParticleEffect(opts or {}, { origin = { x, y, z } })
	if handle then
		effects[handle].projectile = proID
		projectileEffects[handle] = true
	end
	return handle
end

--------------------------------------------------------------------------------
-- Shockwaves (LUPS ShockWave)
--------------------------------------------------------------------------------

-- No LOS check, as in LUPS ShockWave (artillery mostly lands outside own LOS).
function Distortion.AddShockwave(x, y, z, growth, life)
	if not shockTable then return nil end
	growth = growth or 4.5
	life = life or 23
	local start = spGetGameFrame()
	nextKey = nextKey + 1
	IVT.pushElementInstance(shockTable, { x, y, z, start, growth, life, 0, 0 }, nextKey, true, false)
	nextHandle = nextHandle + 1
	effects[nextHandle] = { tbl = shockTable, keys = { nextKey }, endFrame = start + life }
	return nextHandle
end

--------------------------------------------------------------------------------
-- Removing and updating
--------------------------------------------------------------------------------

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

local pending = {} -- tbl -> {key = true} waiting for Compact

local function Forget(handle)
	local fx = effects[handle]
	if not fx then return end
	effects[handle] = nil
	projectileEffects[handle] = nil
	if fx.unitID then
		local ue = unitEffects[fx.unitID]
		if ue then
			ue[handle] = nil
			if not next(ue) then unitEffects[fx.unitID] = nil end
		end
	end
	local set = pending[fx.tbl]
	if not set then set = {}; pending[fx.tbl] = set end
	for i = 1, #fx.keys do set[fx.keys[i]] = true end
end

local function Flush()
	for tbl, set in pairs(pending) do Compact(tbl, set) end
	pending = {}
end

function Distortion.Remove(handle)
	Forget(handle)
	Flush()
end

-- Call before the unit ID becomes invalid (UnitDestroyed).
function Distortion.RemoveUnit(unitID)
	local ue = unitEffects[unitID]
	if not ue then return end
	local handles = {}
	for handle in pairs(ue) do handles[#handles + 1] = handle end
	for i = 1, #handles do Forget(handles[i]) end
	Flush()
end

local function MoveProjectileEffects()
	local dirty
	for handle in pairs(projectileEffects) do
		local fx = effects[handle]
		local x, y, z = spGetProjectilePosition(fx.projectile)
		if x then
			local tbl = fx.tbl
			local data = tbl.instanceData
			local step = tbl.instanceStep
			for i = 1, #fx.keys do
				local index = tbl.instanceIDtoIndex[fx.keys[i]]
				if index then
					local o = (index - 1) * step + 28 -- origin.xyz are floats 29..31
					data[o + 1], data[o + 2], data[o + 3] = x, y, z
				end
			end
			dirty = true
		end
	end
	if dirty then IVT.uploadAllElements(worldTable) end
end

-- Once per game frame: drops finished effects (the shader already hides them).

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

function Distortion.Update(frame)
	if not unitTable then return end
	SweepDead(frame, unitEffects, Distortion.RemoveUnit)
	local expired
	for handle, fx in pairs(effects) do
		if fx.endFrame <= frame then
			expired = expired or {}
			expired[#expired + 1] = handle
		end
	end
	if expired then
		for i = 1, #expired do Forget(expired[i]) end
		Flush()
	end
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

local function Used(tbl) return tbl and tbl.usedElements > 0 end

-- Anything to draw this frame? (extraUsers: e.g. jets with shimmer)
function Distortion.HasWork(extra)
	return extra or Used(unitTable) or Used(worldTable) or Used(shockTable)
end

-- Sums every sprite's screen offset into the distortion buffer, then redraws the
-- screen through it. drawExtra() lets other renderers (jet shimmer) add offsets.
local function DrawOffsets(drawExtra, ivsx, ivsy)
	gl.Clear(GL.COLOR_BUFFER_BIT, 0, 0, 0, 0)
	gl.Culling(false)
	gl.DepthTest(true)
	gl.DepthMask(false)
	gl.Blending(GL.ONE, GL.ONE)

	if Used(unitTable) or Used(worldTable) then
		for i = 1, MAX_NOISE do
			gl.Texture(i, noiseTextures[i] or noiseTextures[1])
		end
		particleShader:Activate()
		if Used(unitTable) then
			gl.UniformInt(attachedLoc, 1)
			IVT.drawInstanceVBO(unitTable)
		end
		if Used(worldTable) then
			gl.UniformInt(attachedLoc, 0)
			IVT.drawInstanceVBO(worldTable)
		end
		particleShader:Deactivate()
		for i = 1, MAX_NOISE do gl.Texture(i, false) end
	end

	if Used(shockTable) then
		shockShader:Activate()
		shockShader:SetUniform("screenInfo", vpx, vpy, ivsx, ivsy)
		IVT.drawInstanceVBO(shockTable)
		shockShader:Deactivate()
	end

	if drawExtra then drawExtra() end
end

function Distortion.Draw(drawExtra)
	if not offsetFBO then return end
	local hasOwn = Used(unitTable) or Used(worldTable) or Used(shockTable)
	if not (hasOwn or drawExtra) then return end

	if next(projectileEffects) then MoveProjectileEffects() end

	-- scene depth for the sprites' depth test, and the image to redraw
	gl.CopyToTexture(depthTex, 0, 0, vpx, vpy, vsx, vsy)
	gl.CopyToTexture(screenTex, 0, 0, vpx, vpy, vsx, vsy)

	gl.ActiveFBO(offsetFBO, DrawOffsets, drawExtra, 1 / vsx, 1 / vsy)

	-- composite
	gl.DepthTest(false)
	gl.Blending(GL.ONE, GL.ZERO)
	gl.Texture(0, offsetTex)
	gl.Texture(1, screenTex)
	compositeShader:Activate()
	compositeShader:SetUniformInt("debugView", debugView and 1 or 0)
	fullQuadVAO:DrawArrays(GL.TRIANGLES, 6)
	compositeShader:Deactivate()
	gl.Texture(0, false)
	gl.Texture(1, false)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end

-- Debug view: tints every distortion sprite so its coverage shows. Returns the new state.
function Distortion.ToggleDebugView()
	debugView = not debugView
	return debugView
end

function Distortion.Shutdown()
	for _, tbl in ipairs({ unitTable, worldTable, shockTable }) do
		if tbl then
			if tbl.VAO then tbl.VAO:Delete() end
			if tbl.instanceVBO then tbl.instanceVBO:Delete() end
		end
	end
	unitTable, worldTable, shockTable = nil, nil, nil
	if quadVBO then quadVBO:Delete(); quadVBO = nil end
	if particleShader then particleShader:Finalize(); particleShader = nil end
	if shockShader then shockShader:Finalize(); shockShader = nil end
	if compositeShader then compositeShader:Finalize(); compositeShader = nil end
	if fullQuadVAO then fullQuadVAO:Delete(); fullQuadVAO = nil end
	FreeScreenTextures()
	effects, unitEffects, projectileEffects = {}, {}, {}
end

return Distortion
