--------------------------------------------------------------------------------
-- GL4 jets: camera-facing thruster flames attached to unit pieces.
--
-- Replaces the LUPS AirJet class for MC:L (dropship thrusters, aerofighter
-- exhausts). Used by LuaRules/Gadgets/lups_emitLupsSfx.lua (unsynced).
--
-- Every jet is one instance in a single instanced draw. The piece transform comes
-- from the engine's unit transform buffer on the GPU, so Lua does no per-frame
-- work for a jet. Each instance carries its first and last visible game frame,
-- which keeps the LUPS "delay", "life" and "repeatEffect" options working without
-- Lua timers: the shader hides a jet outside its window, Lua only removes
-- expired instances now and then.
--
-- Look follows jK's LUPS AirJet (2008, GPL v2): same quad, mask texture, noise
-- wobble and white core. Instancing approach after BAR's gfx_airjets_gl4.lua
-- (GoogleFrog, jK, Floris, Beherith, GPL v2).
--
-- Rocket engines (options with rocket = true, the dropships) are drawn by the same
-- instances but shaped in the shader: white core with shock diamonds, a turbulent
-- sheath that cools into tailColor, a halo at the nozzle (so an engine seen end-on
-- still glows) and light on the ground below. They have a throttle that the shader
-- ramps between game frames (Jets.SetThrottle), so one instance lasts from ignition
-- to shutdown. Plumes spread out in thin air and splash when they reach the ground.
-- For rockets width is the nozzle radius and length the flame at full throttle.
--
-- The same rocket flames also fly on projectiles (Cruise Missile, Arrow IV): Jets.SetMotor.
-- The engine has no transform buffer for those, so they are drawn from their own instance
-- table, rebuilt every game frame, and run ahead along their velocity between frames.
--
-- Not done (LUPS AirJet drew these): water reflections.
--------------------------------------------------------------------------------

local Jets = {}

local spGetGameFrame = Spring.GetGameFrame
local spValidUnitID  = Spring.ValidUnitID
local spEcho         = Spring.Echo
local spGetUnitPiecePosDir = Spring.GetUnitPiecePosDir
local spGetUnitPieceMatrix = Spring.GetUnitPieceMatrix
local spGetUnitVectors     = Spring.GetUnitVectors
local spGetUnitVelocity    = Spring.GetUnitVelocity
local spGetGroundHeight    = Spring.GetGroundHeight
local spIsUnitVisible      = Spring.IsUnitVisible

local INFINITE   = 1e9  -- "never ends" frame; floats hold it fine for comparisons
local NO_PIECE   = 65535 -- jet attached to the unit origin instead of a piece

local DEFAULTS = { -- LUPS AirJet.Default, the parts the GL4 jet uses
	emitVector = {0, 0, -1},
	width      = 4,
	length     = 50,
	color      = {0, 0, 0.5},
	distortion = 0.02,
	animSpeed  = 1,
	jitterWidthScale  = 3,
	jitterLengthScale = 3,
	texture2   = ":c:bitmaps/GPL/Lups/jet.bmp",
	life       = math.huge,
	-- rocket = true only
	tailColor    = {0.9, 0.4, 0.12},
	diamonds     = 6,  -- shock diamonds along the flame
	nozzleOffset = 0,  -- moves the flame along the emit vector, for pieces that are off the nozzle
}

local NOISE_TEXTURE = "bitmaps/GPL/Lups/perlin_noise.jpg"

-- Shape masks (the LUPS texture2 option). Each jet picks one by index; up to 4.
local MAX_MASKS = 4
local masks = { ":c:bitmaps/GPL/Lups/jet.bmp", ":c:bitmaps/GPL/Lups/shot.tga" }
local maskIndex = {}
for i, tex in ipairs(masks) do maskIndex[tex:lower()] = i - 1 end

local function MaskIndexFor(tex)
	if not tex then return 0 end
	local key = tex:lower()
	if not key:find("^:") then key = ":c:" .. key end
	local idx = maskIndex[key]
	if idx then return idx end
	if #masks >= MAX_MASKS then
		spEcho("fx_jets_gl4: too many jet mask textures, using the default for " .. tex)
		return 0
	end
	masks[#masks + 1] = key
	maskIndex[key] = #masks - 1
	return #masks - 1
end

--------------------------------------------------------------------------------
-- Shaders
--------------------------------------------------------------------------------

local vsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shader_storage_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 10000

layout (location = 0) in vec4 position_xy_uv; // x: across (-1..1), y: along (0 nozzle .. -1 tail), uv
                                              // y 2..3: nozzle halo, 4..5: ground light (rockets only)
layout (location = 1) in vec4 sizeTime;       // width (half), length, first frame, end frame
layout (location = 2) in vec4 emitDist;       // emit vector (piece space), distortion
layout (location = 3) in vec4 colorAnim;      // rgb, animSpeed
layout (location = 4) in uint pieceIndex;     // 0-based piece, 65535 = unit origin
#if PROJECTILE == 1
layout (location = 5) in vec4 motorPos;       // nozzle at the last game frame, random seed
layout (location = 9) in vec4 motorVel;       // velocity per game frame
#else
layout (location = 5) in uvec4 instData;      // filled by the engine: transform offset, unit uniform index
#endif
layout (location = 6) in vec4 jetParams;      // x: mask index, y/z: shimmer width/length scale, w: shimmer mask
layout (location = 7) in vec4 throttle;       // from, to, first frame and length of the ramp
layout (location = 8) in vec4 rocketTail;     // tail colour, shock diamonds; w < 0: not a rocket

uniform sampler2D heightMap;

//__ENGINEUNIFORMBUFFERDEFS__

#if PROJECTILE == 0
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
#endif

out DataVS {
	vec4 texCoords;
	vec3 jetColor;
	flat float distortion;
	flat int maskIdx;
	flat int kind;      // 0 LUPS jet, 1 rocket flame, 2 nozzle halo, 3 ground light
	flat vec4 plume;    // throttle, thin air (0..1), ground splash (0..1), length / radius
	flat vec4 tail;     // tail colour, shock diamonds
	flat vec2 look;     // random offset, halo or ground light strength
};

void main()
{
	float frame = timeInfo.x;
	bool rocket = rocketTail.w >= 0.0;
	kind = rocket ? 1 : 0;
	if (position_xy_uv.y > 1.5) kind = (position_xy_uv.y > 3.5) ? 3 : 2;
	plume = vec4(0.0);
	tail = rocketTail;
	look = vec2(0.0);
	bool alive = (frame >= sizeTime.z) && (frame < sizeTime.w);
	#if PROJECTILE == 1
		bool drawn = true; // Lua only lists motors this player can see
	#else
		bool drawn = (uni[instData.y].composite & 0x00000001u) != 0u;
	#endif
	#if SHIMMER == 1
		if (emitDist.w <= 0.0) alive = false; // no heat shimmer on this jet
	#endif
	float power = 1.0;
	if (rocket) {
		power = mix(throttle.x, throttle.y, clamp((frame + timeInfo.w - throttle.z) / max(throttle.w, 1.0), 0.0, 1.0));
		if (power < 0.01) alive = false;
	} else if (kind != 0) {
		alive = false; // halo and ground light are for rockets
	}
	if (!alive || !drawn) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // outside the clip volume: no fragments
		return;
	}

	#if PROJECTILE == 1
		vec3 nozzle = motorPos.xyz + motorVel.xyz * timeInfo.w;
		vec3 jetAxis = normalize(emitDist.xyz); // world space
	#else
	#if USEQUATERNIONS == 0
		mat4 modelMatrix = UnitPieces[instData.x];
		mat4 worldMat = modelMatrix;
		if (pieceIndex != 65535u) {
			mat4 pieceMatrix = mat4mix(mat4(1.0), UnitPieces[instData.x + pieceIndex + 1u], modelMatrix[3][3]);
			worldMat = modelMatrix * pieceMatrix;
		}
	#else
		mat4 worldMat;
		if (pieceIndex != 65535u) {
			worldMat = TransformToMatrix(GetPieceWorldTransform(instData.x, pieceIndex));
		} else {
			worldMat = TransformToMatrix(GetModelWorldTransform(instData.x));
		}
	#endif

	vec3 nozzle = worldMat[3].xyz;
	vec3 jetAxis = normalize((worldMat * vec4(emitDist.xyz, 0.0)).xyz);
	#endif

	// LUPS AirJet: the flame runs from the nozzle along the emit vector, and its
	// width turns about the jet axis to face the camera.
	vec3 toCam = cameraViewInv[3].xyz - nozzle;
	vec3 widthAxis = cross(toCam, jetAxis);
	float wl = length(widthAxis);
	widthAxis = (wl > 0.0001) ? widthAxis / wl : vec3(0.0);

	#if SHIMMER == 0
	if (rocket) {
		nozzle += jetAxis * jetParams.y;
		toCam = cameraViewInv[3].xyz - nozzle;
		#if PROJECTILE == 1
			float seed = motorPos.w;
		#else
			float seed = fract(float(instData.x) * 0.137 + float(pieceIndex) * 0.381);
		#endif
		float ground = max(textureLod(heightMap, heightmapUVatWorldPos(nozzle.xz), 0.0).x, 0.0); // or the sea
		float height = max(nozzle.y - ground, 0.0);
		float thin = smoothstep(1500.0, 9000.0, height);
		float flicker = 1.0 + 0.035 * sin(timeInfo.z * 61.0 + seed * 40.0) + 0.025 * sin(timeInfo.z * 97.0 + seed * 90.0);
		float radius = sizeTime.x * (0.75 + 0.25 * power);
		float len = sizeTime.y * (0.18 + 0.82 * power) * flicker * (1.0 + 0.5 * thin);
		float down = -jetAxis.y;
		float reach = (down > 0.25) ? height / down : 1e6; // along the flame to the ground
		float splash = clamp(1.0 - reach / len, 0.0, 1.0);
		plume = vec4(power, thin, splash, len / radius);
		look.x = seed;
		texCoords = position_xy_uv.zwzw;
		jetColor = colorAnim.rgb;
		distortion = 0.0;
		maskIdx = 0;

		vec3 pos;
		if (kind == 1) {
			float spread = ROCKET_QUAD * (1.0 + thin);
			float along = -position_xy_uv.y;
			texCoords.xy = vec2(position_xy_uv.x * spread, along); // across in nozzle radii
			pos = nozzle + position_xy_uv.x * radius * spread * widthAxis + along * len * jetAxis;
		} else if (kind == 2) {
			// brightest when looking up the nozzle
			look.y = 0.3 + 0.7 * smoothstep(0.2, 1.0, dot(normalize(toCam), jetAxis));
			float r = radius * (2.5 + 2.0 * power);
			texCoords.xy = vec2(position_xy_uv.x, (position_xy_uv.y - 2.5) * 2.0);
			pos = nozzle + jetAxis * radius * 0.5
				+ (cameraViewInv[0].xyz * texCoords.x + cameraViewInv[1].xyz * texCoords.y) * r;
		} else {
			look.y = power * (1.0 - smoothstep(len * 0.6, len * 2.2, reach));
			if (look.y <= 0.01) {
				gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
				return;
			}
			vec3 hit = nozzle + jetAxis * reach;
			float r = radius * (4.0 + 6.0 * splash) + 0.25 * min(reach, len);
			texCoords.xy = vec2(position_xy_uv.x, (position_xy_uv.y - 4.5) * 2.0);
			pos = vec3(hit.x + texCoords.x * r, 0.0, hit.z + texCoords.y * r);
			pos.y = max(textureLod(heightMap, heightmapUVatWorldPos(pos.xz), 0.0).x, 0.0);
			pos += normalize(cameraViewInv[3].xyz - pos) * 8.0; // lift it off the terrain
		}
		gl_Position = cameraViewProj * vec4(pos, 1.0);
		return;
	}
	#endif

	vec2 size = sizeTime.xy;
	#if SHIMMER == 1
		size *= jetParams.yz; // LUPS: the shimmer quad is jitterWidth/LengthScale times the flame
	#endif
	vec3 worldPos = nozzle
		+ position_xy_uv.x * size.x * widthAxis
		- position_xy_uv.y * size.y * jetAxis; // y runs 0..-1, so the tail sits at +emitVector * length (checked in game)

	gl_Position = cameraViewProj * vec4(worldPos, 1.0);

	texCoords.st = position_xy_uv.zw;
	#if SHIMMER == 1
		// LUPS AirJet jitter shader
		texCoords.pq = position_xy_uv.zw * 0.8;
		texCoords.p *= (sizeTime.x + 0.001) / (sizeTime.y + 1.0);
		texCoords.pq += 0.2 * timeInfo.z * colorAnim.w;
		maskIdx = int(jetParams.w + 0.5);
	#else
		texCoords.pq = position_xy_uv.zw;
		texCoords.q += timeInfo.z * colorAnim.w; // LUPS: game seconds * animSpeed
		maskIdx = int(jetParams.x + 0.5);
	#endif
	jetColor = colorAnim.rgb;
	distortion = emitDist.w;
	#if SHIMMER == 1
		// the offset is in screen units, so a far jet would bend as much screen as a near one:
		// fade it with camera distance (full strength within 500 elmos)
		distortion *= clamp(500.0 / max(length(toCam), 1.0), 0.0, 1.0);
	#endif
}
]]

local fsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 20000

uniform sampler2D noiseMap;
uniform sampler2D mask0;
uniform sampler2D mask1;
uniform sampler2D mask2;
uniform sampler2D mask3;

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 texCoords;
	vec3 jetColor;
	flat float distortion;
	flat int maskIdx;
	flat int kind;
	flat vec4 plume;
	flat vec4 tail;
	flat vec2 look;
};

out vec4 fragColor;

// x: across in nozzle radii, v: 0 nozzle .. 1 tail
vec3 RocketFlame(float x, float v)
{
	float power = plume.x, thin = plume.y, splash = plume.z;
	float t = timeInfo.z;
	float y = v * plume.w; // along in nozzle radii

	// turbulence carried down the flame, growing away from the nozzle
	// (the noise does not tile, so across the flame it stays clear of the texture edge)
	float n1 = texture(noiseMap, vec2(x * 0.020 + 0.2 + 0.6 * look.x, y * 0.012 - t * 1.3)).x - 0.5;
	float n2 = texture(noiseMap, vec2(x * 0.055 + 0.45 + 0.1 * look.x, y * 0.034 - t * 2.3)).y - 0.5;
	float turb = n1 * 1.4 + n2 * 0.9;
	float ragged = smoothstep(0.02, 0.6, v);
	float sx = abs(x + turb * 1.1 * ragged);
	float sv = clamp(v + turb * 0.35 * ragged, 0.0, 1.0);

	// sheath: swells out of the nozzle, more in thin air, then burns out towards the tail
	float edge = 1.0 + (0.55 + 1.6 * thin) * (1.0 - exp(-7.0 * v)) + splash * 1.2 * smoothstep(0.5, 1.0, v / max(1.0 - splash, 0.05));
	float r = sx / edge;
	float sheath = exp(-2.0 * r * r) * pow(1.0 - sv, 1.25) * smoothstep(0.0, 0.015, v);

	// core, pinched between shock diamonds that wash out in thin air and at low power
	float shocks = (1.0 - thin) * smoothstep(0.15, 0.6, power) * exp(-3.0 * v);
	float cell = cos(6.2832 * (v * tail.w * 1.6 - 0.25));
	float cw = 0.66 * (1.0 - 0.45 * v) * (1.0 + 0.8 * thin) * (1.0 - 0.42 * shocks * cell);
	float c = abs(x + turb * 0.25 * ragged) / max(cw, 0.05);
	float core = exp(-2.2 * c * c) * (1.0 - smoothstep(0.05, 0.70, sv)) * (1.0 - 0.55 * thin);
	core *= 0.72 + 0.75 * shocks * cell;

	vec3 cool = mix(jetColor, tail.rgb, smoothstep(0.10, 0.50, sv)) * mix(0.55, 1.0, max(power, 1.0 - sv));
	vec3 col = cool * sheath * 0.95 + mix(jetColor, vec3(1.0), 0.8) * core * 0.95;
	return col * (0.45 + 0.55 * power) * (1.0 - 0.35 * thin);
}

float MaskAt(vec2 uv) {
	if (maskIdx == 1) return texture(mask1, uv).r;
	if (maskIdx == 2) return texture(mask2, uv).r;
	if (maskIdx == 3) return texture(mask3, uv).r;
	return texture(mask0, uv).r;
}

void main(void)
{
	if (kind == 1) {
		fragColor = vec4(RocketFlame(texCoords.x, texCoords.y), 1.0);
		return;
	}
	if (kind == 2) { // nozzle halo
		float d = length(texCoords.xy);
		float glow = pow(max(1.0 - d, 0.0), 2.5);
		float hot = pow(max(1.0 - d * 2.2, 0.0), 1.5);
		fragColor = vec4((jetColor * glow * 0.8 + vec3(hot * 0.8)) * look.y * (0.25 + 0.75 * plume.x), 1.0);
		return;
	}
	if (kind == 3) { // light and splashed flame on the ground
		float d = length(texCoords.xy);
		float n = texture(noiseMap, texCoords.xy * 0.18 / max(d, 0.15) - vec2(0.0, timeInfo.z * 0.9) + look.x).x;
		float light = pow(max(1.0 - d, 0.0), 2.0) * 0.35;
		float fire = pow(max(1.0 - d * (1.1 + 0.9 * n), 0.0), 1.5) * plume.z;
		fragColor = vec4((mix(tail.rgb, jetColor, 0.35) * light + mix(tail.rgb, vec3(1.0), 0.3) * fire * 0.7) * look.y, 1.0);
		return;
	}

	// same maths as the LUPS AirJet fragment shader
	vec2 displacement = texCoords.pq;
	vec2 txCoord = texCoords.st;
	txCoord.s += (texture(noiseMap, displacement * distortion * 20.0).y - 0.5) * 40.0 * distortion;
	txCoord.t +=  texture(noiseMap, displacement).x * (1.0 - texCoords.t) * 15.0 * distortion;
	float opac = MaskAt(txCoord);
	if (opac <= 0.0) discard;

	float opac2 = opac * opac;
	fragColor.rgb  = opac * jetColor;      // colour
	fragColor.rgb += opac2 * opac2 * opac; // white flame, pow(opac, 5.0)
	fragColor.a    = opac * 1.5;
}
]]

local fsShimmerSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 30000

uniform sampler2D noiseMap;
uniform sampler2D mask0;
uniform sampler2D mask1;
uniform sampler2D mask2;
uniform sampler2D mask3;

//__DEFINES__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 texCoords;
	vec3 jetColor;
	flat float distortion;
	flat int maskIdx;
	flat int kind;
	flat vec4 plume;
	flat vec4 tail;
	flat vec2 look;
};

out vec4 fragColor;

float MaskAt(vec2 uv) {
	if (maskIdx == 1) return texture(mask1, uv).r;
	if (maskIdx == 2) return texture(mask2, uv).r;
	if (maskIdx == 3) return texture(mask3, uv).r;
	return texture(mask0, uv).r;
}

void main(void)
{
	// LUPS AirJet jitter: shift the image behind the flame by noise * mask
	float opac = MaskAt(texCoords.st);
	if (opac <= 0.0) discard;
	vec2 offset = (texture(noiseMap, texCoords.pq).st - 0.5) * distortion * opac;
	fragColor = vec4(offset, 0.0, 1.0); // summed into the distortion buffer
}
]]

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local jetShader
local quadVBO
local jetTable
local IVT -- gl.InstanceVBOTable

local motorShader
local motorTable
local MAX_MOTORS = 256 -- projectiles with a flame drawn at once
local motors = {}      -- proID -> {opts = , throttle = , last = throttle a frame ago, frame = , pos, dir, vel}

local jets = {}      -- key -> {unitID = , endFrame = , shimmer = , data = instance values (rockets), light = , ...}
local shimmerCount = 0 -- jets with a distortion (heat shimmer) part
local shimmerShader
local unitJets = {}  -- unitID -> {key = true}
local nextKey = 0
local instanceData = {}

function Jets.Init()
	if not (gl.CreateShader and gl.GetVBO and gl.GetVAO) then
		spEcho("fx_jets_gl4: no GL4 support, jets disabled")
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
	local defines = LuaShader.CreateShaderDefinesString({ USEQUATERNIONS = useQuat, SHIMMER = 0, ROCKET_QUAD = "3.6", PROJECTILE = 0 })
	local motorDefines = LuaShader.CreateShaderDefinesString({ USEQUATERNIONS = useQuat, SHIMMER = 0, ROCKET_QUAD = "3.6", PROJECTILE = 1 })
	local shimmerDefines = LuaShader.CreateShaderDefinesString({ USEQUATERNIONS = useQuat, SHIMMER = 1, ROCKET_QUAD = "3.6", PROJECTILE = 0 })
	local quatDefs = (useQuat == "1") and LuaShader.GetQuaternionDefs() or ""
	local function Fill(src, defs)
		src = src:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end)
		src = src:gsub("//__DEFINES__", function() return defs or defines end)
		src = src:gsub("//__QUATERNIONDEFS__", function() return quatDefs end)
		return src
	end
	local jetUniforms = {
		noiseMap = 0,
		mask0 = 1,
		mask1 = 2,
		mask2 = 3,
		mask3 = 4,
		heightMap = 6,
	}
	jetShader = LuaShader({
		vertex = Fill(vsSrc),
		fragment = Fill(fsSrc),
		uniformInt = jetUniforms,
	}, "MCL Jets GL4")
	if not jetShader:Initialize() then
		spEcho("fx_jets_gl4: failed to compile the jet shader, jets disabled")
		jetShader = nil
		return false
	end
	-- heat shimmer (drawn in the distortion pass); jets still work without it
	shimmerShader = LuaShader({
		vertex = Fill(vsSrc, shimmerDefines),
		fragment = Fill(fsShimmerSrc, shimmerDefines),
		uniformInt = {
			noiseMap = 5,
			mask0 = 1,
			mask1 = 2,
			mask2 = 3,
			mask3 = 4,
		},
	}, "MCL Jet Shimmer GL4")
	if not shimmerShader:Initialize() then
		spEcho("fx_jets_gl4: failed to compile the jet shimmer shader, no heat shimmer")
		shimmerShader = nil
	end

	-- two triangles: x across the jet (-1..1), y from 0 (nozzle) to -1 (tail), then uv
	-- (uv as LUPS: s = 1 at x = -1, t = 1 at the nozzle, 0 at the tail)
	quadVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not quadVBO then
		spEcho("fx_jets_gl4: failed to create the quad VBO, jets disabled")
		return false
	end
	-- then the same two triangles again for the rocket nozzle halo (y 2..3) and ground light (y 4..5)
	quadVBO:Define(18, { { id = 0, name = "position_xy_uv", size = 4 } })
	quadVBO:Upload({
		-1,  0, 1, 1,
		-1, -1, 1, 0,
		 1, -1, 0, 0,
		 1, -1, 0, 0,
		 1,  0, 0, 1,
		-1,  0, 1, 1,

		-1,  2, 0, 0,
		-1,  3, 0, 1,
		 1,  3, 1, 1,
		 1,  3, 1, 1,
		 1,  2, 1, 0,
		-1,  2, 0, 0,

		-1,  4, 0, 0,
		-1,  5, 0, 1,
		 1,  5, 1, 1,
		 1,  5, 1, 1,
		 1,  4, 1, 0,
		-1,  4, 0, 0,
	})

	local layout = {
		{ id = 1, name = "sizeTime", size = 4 },
		{ id = 2, name = "emitDist", size = 4 },
		{ id = 3, name = "colorAnim", size = 4 },
		{ id = 4, name = "pieceIndex", type = GL.UNSIGNED_INT, size = 1 },
		{ id = 5, name = "instData", type = GL.UNSIGNED_INT, size = 4 },
		{ id = 6, name = "jetParams", size = 4 },
		{ id = 7, name = "throttle", size = 4 },
		{ id = 8, name = "rocketTail", size = 4 },
	}
	jetTable = IVT.makeInstanceVBOTable(layout, 256, "MCL jets GL4", 5)
	if not jetTable then
		spEcho("fx_jets_gl4: failed to create the instance table, jets disabled")
		return false
	end
	jetTable.numVertices = 18
	jetTable.primitiveType = GL.TRIANGLES
	jetTable.vertexVBO = quadVBO -- so a resize rebuilds the VAO with the quad attached
	jetTable.VAO = IVT.makeVAOandAttach(quadVBO, jetTable.instanceVBO)

	-- flames on projectiles; unit jets still work without them
	motorShader = LuaShader({
		vertex = Fill(vsSrc, motorDefines),
		fragment = Fill(fsSrc, motorDefines),
		uniformInt = jetUniforms,
	}, "MCL Missile Motors GL4")
	if not motorShader:Initialize() then
		spEcho("fx_jets_gl4: failed to compile the missile motor shader, no missile flames")
		motorShader = nil
		return true
	end
	local motorLayout = {}
	for i, attrib in ipairs(layout) do motorLayout[i] = attrib end
	motorLayout[5] = { id = 5, name = "motorPos", size = 4 }
	motorLayout[9] = { id = 9, name = "motorVel", size = 4 }
	motorTable = IVT.makeInstanceVBOTable(motorLayout, MAX_MOTORS, "MCL missile motors GL4")
	if motorTable then
		motorTable.numVertices = 18
		motorTable.primitiveType = GL.TRIANGLES
		motorTable.vertexVBO = quadVBO
		motorTable.VAO = IVT.makeVAOandAttach(quadVBO, motorTable.instanceVBO)
	end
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

local function Register(key, jet)
	jets[key] = jet
	if jet.shimmer then shimmerCount = shimmerCount + 1 end
	local uj = unitJets[jet.unitID]
	if not uj then uj = {}; unitJets[jet.unitID] = uj end
	uj[key] = true
end

-- Adds a jet on unitID's piece (1-based LUPS piecenum, or nil for the unit origin).
-- opts are LUPS AirJet options. Returns a key for Jets.Remove, or nil.
function Jets.Add(unitID, pieceNum, opts)
	if not jetTable or (not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID)) then return nil end
	opts = opts or {}
	local frame = spGetGameFrame()

	local start = frame + (opts.delay or 0)
	local life = Opt(opts, "life")
	local rep = opts.repeatEffect
	local endFrame
	if rep == true or life == math.huge or life >= INFINITE then
		endFrame = INFINITE
	elseif type(rep) == "number" and rep > 1 then
		endFrame = start + life * rep
	else
		endFrame = start + life
	end

	local ev = Opt(opts, "emitVector")
	local color = Opt(opts, "color")
	instanceData[1]  = Opt(opts, "width")
	instanceData[2]  = Opt(opts, "length")
	instanceData[3]  = start
	instanceData[4]  = math.min(endFrame, INFINITE)
	instanceData[5]  = ev[1]
	instanceData[6]  = ev[2]
	instanceData[7]  = ev[3]
	instanceData[8]  = Opt(opts, "distortion")
	instanceData[9]  = color[1]
	instanceData[10] = color[2]
	instanceData[11] = color[3]
	instanceData[12] = Opt(opts, "animSpeed")
	instanceData[13] = pieceNum and (pieceNum - 1) or NO_PIECE
	instanceData[14] = 0 -- instData, filled by the engine
	instanceData[15] = 0
	instanceData[16] = 0
	instanceData[17] = 0
	instanceData[18] = MaskIndexFor(opts.texture2)
	instanceData[19] = Opt(opts, "jitterWidthScale")
	instanceData[20] = Opt(opts, "jitterLengthScale")
	instanceData[21] = MaskIndexFor(opts.texture3 or opts.texture2)
	local tail = Opt(opts, "tailColor")
	instanceData[22] = opts.throttle or 1 -- throttle ramp: from, to, first frame, frames
	instanceData[23] = instanceData[22]
	instanceData[24] = start
	instanceData[25] = 1
	instanceData[26] = tail[1]
	instanceData[27] = tail[2]
	instanceData[28] = tail[3]
	instanceData[29] = opts.rocket and Opt(opts, "diamonds") or -1
	if opts.rocket then
		instanceData[8] = 0 -- the dropships carry their own shimmer effects
		instanceData[19] = Opt(opts, "nozzleOffset")
	end

	nextKey = nextKey + 1
	local key = nextKey
	IVT.pushElementInstance(jetTable, instanceData, key, true, false, unitID)
	local shimmer = instanceData[8] > 0
	local data
	if opts.rocket then
		data = {}
		for i = 1, #instanceData do data[i] = instanceData[i] end
	end
	Register(key, { unitID = unitID, endFrame = endFrame, shimmer = shimmer, data = data,
		start = start, piece = pieceNum, light = opts.light, length = instanceData[2], emitZ = ev[3] })
	return key
end

-- Only the light of a jet, for flames that are drawn some other way (the mechs' jump jets are
-- a CEG). Lasts until Jets.Remove; pieceNum and the returned key are as for Jets.Add.
function Jets.AddLight(unitID, pieceNum, opts)
	if not jetTable or (not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID)) then return nil end
	nextKey = nextKey + 1
	Register(nextKey, { unitID = unitID, endFrame = INFINITE, start = 0, piece = pieceNum,
		light = opts.light, length = opts.length or 0, emitZ = 1 })
	return nextKey
end

-- Adds the lights of all burning jets in view to rows, once per game frame. light (an entry of
-- exhausts in LuaRules/Configs/fx_light_fxs.lua) is set by fx_emitSfx.lua; Row is LightRow of
-- fx_explosions_gl4.lua. The light sits partway down the flame and follows its throttle.
function Jets.CollectLights(rows, Row)
	local frame = spGetGameFrame()
	for unitID, keys in pairs(unitJets) do
		local vx, vy, vz, front, up, right
		local lit = nil -- light settings -> how many jets of the unit share them
		for key in pairs(keys) do
			local jet = jets[key]
			if jet.light and jet.piece and jet.start <= frame and jet.endFrame > frame then
				local power = 1
				local d = jet.data
				if d then power = d[22] + (d[23] - d[22]) * math.max(0, math.min(1, (frame - d[24]) / d[25])) end
				jet.power = power
				if power > 0.02 then
					lit = lit or {}
					lit[jet.light] = (lit[jet.light] or 0) + 1
				end
			else
				jet.power = 0
			end
		end
		if lit and spValidUnitID(unitID) and spIsUnitVisible(unitID, 500, true) then
			vx, vy, vz = spGetUnitVelocity(unitID)
			front, up, right = spGetUnitVectors(unitID)
			for key in pairs(keys) do
				local jet = jets[key]
				local light, power = jet.light, jet.power
				local x, y, z
				if power > 0.02 then x, y, z = spGetUnitPiecePosDir(unitID, jet.piece) end
				if x then
					-- the flame runs along the piece's z axis; model x is minus the unit's right
					local _, _, _, _, _, _, _, _, mx, my, mz = spGetUnitPieceMatrix(unitID, jet.piece)
					local down = jet.length * jet.emitZ * (0.1 + 0.3 * power)
					mx, my, mz = -mx * down, my * down, mz * down
					x = x + mx * right[1] + my * up[1] + mz * front[1]
					y = y + mx * right[2] + my * up[2] + mz * front[2]
					z = z + mx * right[3] + my * up[3] + mz * front[3]
					local radius = (light.radius + jet.length * (light.flame or 0)) * (0.5 + 0.5 * power)
					-- a flame that reaches the ground splashes over it, it does not shine from below
					y = math.max(y, math.max(spGetGroundHeight(x, z), 0) + radius * 0.3)
					-- many nozzles are brighter than one, but not many times
					local k = light.light * power / lit[light] ^ 0.6 * (1 + 0.07 * math.sin(frame * 1.9 + key * 2.4))
					local c = light.color
					-- the engine draws a unit on its way from its last place to this one, so start there
					rows[#rows + 1] = Row(x - vx, y - vy, z - vz, c[1] * k, c[2] * k, c[3] * k, radius, 0, vx, vy, vz, true)
				end
			end
		end
	end
end

-- Runs a rocket jet from its present throttle to target (0..1) over a number of frames.
-- At 0 the engine is out and the jet goes away. Returns false if the jet is gone.
function Jets.SetThrottle(key, target, frames)
	local jet = jets[key]
	if not (jet and jet.data) or not spValidUnitID(jet.unitID) then return false end
	local d = jet.data
	local frame = spGetGameFrame()
	frames = math.max(frames or 1, 1)
	local s = math.max(0, math.min(1, (frame - d[24]) / d[25]))
	d[22] = d[22] + (d[23] - d[22]) * s
	d[23], d[24], d[25] = target, frame, frames
	jet.endFrame = (target > 0) and INFINITE or (frame + frames)
	IVT.pushElementInstance(jetTable, d, key, true, false, jet.unitID)
	return true
end

-- Rocket flame on a projectile (opts as for Jets.Add with rocket = true). Has to be called
-- every game frame the flame is to be seen: position and unit direction of the missile,
-- its velocity per frame, and the throttle. A motor that gets no call goes out.
function Jets.SetMotor(proID, opts, x, y, z, dx, dy, dz, vx, vy, vz, throttle)
	if not motorTable then return end
	local m = motors[proID]
	if not m then
		m = { throttle = 0 }
		motors[proID] = m
	end
	m.opts, m.frame = opts, spGetGameFrame()
	m.last, m.throttle = m.throttle, throttle
	m.x, m.y, m.z, m.dx, m.dy, m.dz, m.vx, m.vy, m.vz = x, y, z, dx, dy, dz, vx, vy, vz
end

local function UpdateMotors(frame)
	if not motorTable then return end
	local data = motorTable.instanceData
	local step = motorTable.instanceStep
	local n = 0
	for proID, m in pairs(motors) do
		if m.frame ~= frame then
			motors[proID] = nil
		elseif n < MAX_MOTORS then
			local o = n * step
			n = n + 1
			local opts = m.opts
			local color, tail = Opt(opts, "color"), Opt(opts, "tailColor")
			data[o + 1], data[o + 2] = Opt(opts, "width"), Opt(opts, "length")
			data[o + 3], data[o + 4] = 0, INFINITE
			data[o + 5], data[o + 6], data[o + 7], data[o + 8] = -m.dx, -m.dy, -m.dz, 0
			data[o + 9], data[o + 10], data[o + 11], data[o + 12] = color[1], color[2], color[3], 1
			data[o + 13] = NO_PIECE
			data[o + 14], data[o + 15], data[o + 16], data[o + 17] = m.x, m.y, m.z, (proID * 0.381) % 1
			data[o + 18], data[o + 19], data[o + 20], data[o + 21] = 0, Opt(opts, "nozzleOffset"), 1, 0
			data[o + 22], data[o + 23], data[o + 24], data[o + 25] = m.last, m.throttle, frame, 1
			data[o + 26], data[o + 27], data[o + 28], data[o + 29] = tail[1], tail[2], tail[3], Opt(opts, "diamonds")
			data[o + 30], data[o + 31], data[o + 32], data[o + 33] = m.vx, m.vy, m.vz, 0
		end
	end
	motorTable.usedElements = n
	if n > 0 then IVT.uploadAllElements(motorTable) end
end

function Jets.Remove(key)
	local jet = jets[key]
	if not jet then return end
	jets[key] = nil
	if jet.shimmer then shimmerCount = shimmerCount - 1 end
	local uj = unitJets[jet.unitID]
	if uj then
		uj[key] = nil
		if not next(uj) then unitJets[jet.unitID] = nil end
	end
	if jetTable.instanceIDtoIndex[key] then
		IVT.popElementInstance(jetTable, key)
	end
end

-- Call before the unit ID becomes invalid (UnitDestroyed).
function Jets.RemoveUnit(unitID)
	local uj = unitJets[unitID]
	if not uj then return end
	for key in pairs(uj) do
		if jets[key] and jets[key].shimmer then shimmerCount = shimmerCount - 1 end
		jets[key] = nil
		if jetTable.instanceIDtoIndex[key] then
			IVT.popElementInstance(jetTable, key)
		end
	end
	unitJets[unitID] = nil
end

-- Drops jets whose time is up. The shader already hides them; this only keeps the
-- instance buffer small.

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

function Jets.Update(frame)
	if not jetTable then return end
	SweepDead(frame, unitJets, Jets.RemoveUnit)
	UpdateMotors(frame)
	local expired
	for key, jet in pairs(jets) do
		if jet.endFrame <= frame then
			expired = expired or {}
			expired[#expired + 1] = key
		end
	end
	if expired then
		for i = 1, #expired do Jets.Remove(expired[i]) end
	end
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

function Jets.Draw()
	local hasMotors = motorTable and motorTable.usedElements > 0
	if not jetTable or (jetTable.usedElements == 0 and not hasMotors) then return end
	gl.Culling(false)
	gl.DepthTest(true)
	gl.DepthMask(false)
	gl.Blending(GL.ONE, GL.ONE)
	gl.Texture(0, NOISE_TEXTURE)
	for i = 1, MAX_MASKS do
		gl.Texture(i, masks[i] or masks[1])
	end
	gl.Texture(6, "$heightmap")
	jetShader:Activate()
	IVT.drawInstanceVBO(jetTable)
	jetShader:Deactivate()
	if hasMotors then
		motorShader:Activate()
		IVT.drawInstanceVBO(motorTable)
		motorShader:Deactivate()
	end
	gl.Texture(6, false)
	for i = 0, MAX_MASKS do
		gl.Texture(i, false)
	end
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	gl.DepthTest(false)
end

function Jets.HasShimmer()
	return shimmerShader ~= nil and shimmerCount > 0
end

-- Heat shimmer behind the jets: writes screen offsets into the distortion buffer
-- (called by fx_distortion_gl4 while that buffer is bound).
function Jets.DrawDistortion()
	if not (shimmerShader and jetTable) or shimmerCount <= 0 then return end
	gl.Texture(5, NOISE_TEXTURE)
	for i = 1, MAX_MASKS do
		gl.Texture(i, masks[i] or masks[1])
	end
	shimmerShader:Activate()
	IVT.drawInstanceVBO(jetTable)
	shimmerShader:Deactivate()
	for i = 1, 5 do gl.Texture(i, false) end
end

function Jets.Shutdown()
	if jetTable then
		if jetTable.VAO then jetTable.VAO:Delete() end
		if jetTable.instanceVBO then jetTable.instanceVBO:Delete() end
		jetTable = nil
	end
	if motorTable then
		if motorTable.VAO then motorTable.VAO:Delete() end
		if motorTable.instanceVBO then motorTable.instanceVBO:Delete() end
		motorTable = nil
	end
	if motorShader then motorShader:Finalize(); motorShader = nil end
	motors = {}
	if quadVBO then quadVBO:Delete(); quadVBO = nil end
	if jetShader then jetShader:Finalize(); jetShader = nil end
	if shimmerShader then shimmerShader:Finalize(); shimmerShader = nil end
	jets, unitJets = {}, {}
	shimmerCount = 0
end

return Jets
