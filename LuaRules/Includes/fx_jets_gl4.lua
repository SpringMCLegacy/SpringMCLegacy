--------------------------------------------------------------------------------
-- GL4 jets: camera-facing thruster flames attached to unit pieces.
--
-- Replaces the LUPS AirJet class for MC:L (dropship thrusters, aerofighter
-- exhausts). Used by LuaRules/Gadgets/lups_emitLupsSfx.lua (unsynced).
--
-- Every jet is one instance in a single instanced draw. The piece transform comes
-- from the engine's unit transform buffer on the GPU, so Lua does no per-frame
-- work for a jet. Each instance carries its first and last visible game frame,
-- which keeps the LUPS "delay", "life" and "repeatEffect" options (and so the
-- many short, delayed jets GG.BlendJet builds thrust ramps from) working without
-- Lua timers: the shader hides a jet outside its window, Lua only removes
-- expired instances now and then.
--
-- Look follows jK's LUPS AirJet (2008, GPL v2): same quad, mask texture, noise
-- wobble and white core. Instancing approach after BAR's gfx_airjets_gl4.lua
-- (GoogleFrog, jK, Floris, Beherith, GPL v2).
--
-- Not done yet (LUPS AirJet drew these): the screen distortion pass (comes with
-- the GL4 distortion renderer) and water reflections.
--------------------------------------------------------------------------------

local Jets = {}

local spGetGameFrame = Spring.GetGameFrame
local spValidUnitID  = Spring.ValidUnitID
local spEcho         = Spring.Echo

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
#line 10000

layout (location = 0) in vec4 position_xy_uv; // x: across (-1..1), y: along (0 nozzle .. -1 tail), uv
layout (location = 1) in vec4 sizeTime;       // width (half), length, first frame, end frame
layout (location = 2) in vec4 emitDist;       // emit vector (piece space), distortion
layout (location = 3) in vec4 colorAnim;      // rgb, animSpeed
layout (location = 4) in uint pieceIndex;     // 0-based piece, 65535 = unit origin
layout (location = 5) in uvec4 instData;      // filled by the engine: transform offset, unit uniform index
layout (location = 6) in vec4 jetParams;      // x: mask index, y/z: shimmer width/length scale, w: shimmer mask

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

out DataVS {
	vec4 texCoords;
	vec3 jetColor;
	flat float distortion;
	flat int maskIdx;
};

void main()
{
	float frame = timeInfo.x;
	bool alive = (frame >= sizeTime.z) && (frame < sizeTime.w);
	bool drawn = (uni[instData.y].composite & 0x00000001u) != 0u;
	#if SHIMMER == 1
		if (emitDist.w <= 0.0) alive = false; // no heat shimmer on this jet
	#endif
	if (!alive || !drawn) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // outside the clip volume: no fragments
		return;
	}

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

	// LUPS AirJet: the flame runs from the nozzle along the emit vector, and its
	// width turns about the jet axis to face the camera.
	vec3 toCam = cameraViewInv[3].xyz - nozzle;
	vec3 widthAxis = cross(toCam, jetAxis);
	float wl = length(widthAxis);
	widthAxis = (wl > 0.0001) ? widthAxis / wl : vec3(0.0);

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

local jets = {}      -- key -> {unitID = , endFrame = , shimmer = }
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
	local defines = LuaShader.CreateShaderDefinesString({ USEQUATERNIONS = useQuat, SHIMMER = 0 })
	local shimmerDefines = LuaShader.CreateShaderDefinesString({ USEQUATERNIONS = useQuat, SHIMMER = 1 })
	local quatDefs = (useQuat == "1") and LuaShader.GetQuaternionDefs() or ""
	local function Fill(src, defs)
		src = src:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end)
		src = src:gsub("//__DEFINES__", function() return defs or defines end)
		src = src:gsub("//__QUATERNIONDEFS__", function() return quatDefs end)
		return src
	end
	jetShader = LuaShader({
		vertex = Fill(vsSrc),
		fragment = Fill(fsSrc),
		uniformInt = {
			noiseMap = 0,
			mask0 = 1,
			mask1 = 2,
			mask2 = 3,
			mask3 = 4,
		},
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
	quadVBO:Define(6, { { id = 0, name = "position_xy_uv", size = 4 } })
	quadVBO:Upload({
		-1,  0, 1, 1,
		-1, -1, 1, 0,
		 1, -1, 0, 0,
		 1, -1, 0, 0,
		 1,  0, 0, 1,
		-1,  0, 1, 1,
	})

	local layout = {
		{ id = 1, name = "sizeTime", size = 4 },
		{ id = 2, name = "emitDist", size = 4 },
		{ id = 3, name = "colorAnim", size = 4 },
		{ id = 4, name = "pieceIndex", type = GL.UNSIGNED_INT, size = 1 },
		{ id = 5, name = "instData", type = GL.UNSIGNED_INT, size = 4 },
		{ id = 6, name = "jetParams", size = 4 },
	}
	jetTable = IVT.makeInstanceVBOTable(layout, 256, "MCL jets GL4", 5)
	if not jetTable then
		spEcho("fx_jets_gl4: failed to create the instance table, jets disabled")
		return false
	end
	jetTable.numVertices = 6
	jetTable.primitiveType = GL.TRIANGLES
	jetTable.vertexVBO = quadVBO -- so a resize rebuilds the VAO with the quad attached
	jetTable.VAO = IVT.makeVAOandAttach(quadVBO, jetTable.instanceVBO)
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

	nextKey = nextKey + 1
	local key = nextKey
	IVT.pushElementInstance(jetTable, instanceData, key, true, false, unitID)
	local shimmer = instanceData[8] > 0
	jets[key] = { unitID = unitID, endFrame = endFrame, shimmer = shimmer }
	if shimmer then shimmerCount = shimmerCount + 1 end
	local uj = unitJets[unitID]
	if not uj then uj = {}; unitJets[unitID] = uj end
	uj[key] = true
	return key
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
	if not jetTable or jetTable.usedElements == 0 then return end
	gl.Culling(false)
	gl.DepthTest(true)
	gl.DepthMask(false)
	gl.Blending(GL.ONE, GL.ONE)
	gl.Texture(0, NOISE_TEXTURE)
	for i = 1, MAX_MASKS do
		gl.Texture(i, masks[i] or masks[1])
	end
	jetShader:Activate()
	IVT.drawInstanceVBO(jetTable)
	jetShader:Deactivate()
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
	if quadVBO then quadVBO:Delete(); quadVBO = nil end
	if jetShader then jetShader:Finalize(); jetShader = nil end
	if shimmerShader then shimmerShader:Finalize(); shimmerShader = nil end
	jets, unitJets = {}, {}
	shimmerCount = 0
end

return Jets
