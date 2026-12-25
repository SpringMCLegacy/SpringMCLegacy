--------------------------------------------------------------------------------
-- GL4 explosions: fireballs, smoke, sparks, dust, glow and the light they cast.
--
-- Used from LuaRules unsynced through GG.FXExplosions, which LuaRules/Gadgets/fx_emitSfx.lua
-- sets up and draws; LuaRules/Gadgets/fx_shockwaves.lua feeds it every explosion whose
-- effect is listed in LuaRules/Configs/fx_explosion_fxs.lua (sizes and colours live there).
--
-- One explosion is one GPU instance. The shader works out everything from the game frame and
-- a random seed (where each spark, dust puff and clod is), so Lua only adds and drops rows.
--
-- The fire and smoke come from 3D fluid simulations baked to 8x8 sheets
-- (bitmaps/fx_explosions/*). Two sheets go together:
--   _a: light arriving from the right, from above and from behind, and the opacity
--   _b: light arriving from the left, from below and from the front, and the glow of the fire
-- so smoke is shaded by the map's real sun, and the fire gets its colour here.
--
-- Drawn in two passes over a copy of the screen and its depth:
--   1. light: brightens ground, units and buildings around the blast
--   2. dust haze, fireball, clods, sparks, glow; all fade out softly where they meet the ground
--
-- An effect with a beam entry (the orbital laser) is a burn that goes on for as long as its weapon
-- keeps hitting: the beam down from the sky, the glare where it lands and embers rising round it.
-- It is one instance of a second table, moved along by every hit, drawn over everything else.
--------------------------------------------------------------------------------

local Explosions = {}

local spGetGameFrame       = Spring.GetGameFrame
local spGetViewGeometry    = Spring.GetViewGeometry
local spGetGroundHeight    = Spring.GetGroundHeight
local spEcho               = Spring.Echo
local rand = math.random

local MAX_EXPLOSIONS = 400 -- at once; past this the oldest go first
local RING, CLODS, SPARKS = 44, 14, 48 -- quads per explosion for each part
local MAX_BEAMS, EMBERS = 8, 56 -- burning at once, embers for each
local CRISP = 0.5 -- edges and contrast of fire and smoke, 0 to 1: 0 is soft, as baked, 1 is hard
local AIRBURST = 20 -- elmos above ground from which a blast counts as in the air

local SHEETS = { ground1 = 0, ground2 = 1, air = 2 }
local TEXTURES = {
	"bitmaps/fx_explosions/ground1_a.png", "bitmaps/fx_explosions/ground1_b.png",
	"bitmaps/fx_explosions/ground2_a.png", "bitmaps/fx_explosions/ground2_b.png",
	"bitmaps/fx_explosions/air_a.png", "bitmaps/fx_explosions/air_b.png",
}

--------------------------------------------------------------------------------
-- Shaders
--------------------------------------------------------------------------------

local vsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 10000

layout (location = 0) in vec4 corner;   // xy: -1..1 quad corner, z: number within its part, w: part
layout (location = 1) in vec4 posStart; // world pos, first frame
layout (location = 2) in vec4 shape;    // fireball radius, life (frames), seed 0..1, sheet
layout (location = 3) in vec4 light;    // colour * strength, radius
layout (location = 4) in vec4 amounts;  // light life, number of sparks, spark speed, dust ring radius
layout (location = 5) in vec4 extra;    // number of clods, smoke brightness, heat, glow size
layout (location = 6) in vec4 misc;     // 1 on the ground, 0 in the air or on water; spark colour

uniform sampler2D heightMap;
uniform sampler2D miniMap;

//__ENGINEUNIFORMBUFFERDEFS__

out DataVS {
	vec4 uv;          // xy: 0..1 across the quad, z: sheet frame, w: view depth
	vec4 tint;        // rgb, opacity
	vec3 sunLocal;    // direction to the sun in the quad's own axes
	float blastLight; // strength of the blast's light here
	flat vec3 blastColor;
	flat vec4 look;   // part, sheet, age 0..1, heat
	flat float softness;
};
#if LIGHT == 1
out LightVS {
	flat vec4 lightPos; // centre, radius
	flat vec3 lightColor;
};
#endif

float hash(float n) { return fract(sin((n + shape.z * 91.7) * 12.9898) * 43758.5453); }
float GroundAt(vec2 xz) { return max(textureLod(heightMap, heightmapUVatWorldPos(xz), 0.0).x, 0.0); }
void Hide() { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); }

// strength of the blast's own light, 1 at the start
float Burn(float age) {
	float u = clamp(age / max(amounts.x, 1.0), 0.0, 1.0);
	return (1.0 - u) * (1.0 - u) * (0.45 + 0.55 * exp(-u * 9.0)) * (1.0 + 0.10 * sin(age * 2.7 + shape.z * 40.0));
}

// Where a thrown bit is after t frames, with air drag k; vel is its velocity then.
vec3 Throw(vec3 v0, float k, float g, float t, out vec3 vel) {
	vec3 fall = vec3(0.0, -g / k, 0.0);
	float e = exp(-k * t);
	vel = fall + (v0 - fall) * e;
	return fall * t + (v0 - fall) * (1.0 - e) / k;
}

// the baked frames bunch up early in the blast, where it moves fast
float SheetFrame(float a) { return (sqrt(0.1225 + 2.6 * a) - 0.35) / 1.3 * 63.0; }

void main()
{
	uv = vec4(corner.xy * 0.5 + 0.5, 0.0, 0.0);
	tint = vec4(1.0);
	sunLocal = vec3(0.0, 1.0, 0.0);
	blastLight = 0.0;
	blastColor = light.rgb;
	look = vec4(corner.w, shape.w, 0.0, extra.z);
	softness = 1.0;

	float age = timeInfo.x + timeInfo.w - posStart.w;
	float R = shape.x;
	int part = int(corner.w + 0.5);
	float n = corner.z;
	if (age < 0.0) { Hide(); return; }

	#if LIGHT == 1
		lightPos = vec4(posStart.xyz + vec3(0.0, R * 0.55 * misc.x, 0.0), light.w);
		lightColor = light.rgb * Burn(age);
		if (age >= amounts.x) { Hide(); return; }
		vec4 c = cameraViewProj * vec4(lightPos.xyz, 1.0);
		if (c.w < -light.w) { Hide(); return; }
		vec2 ndc = corner.xy;
		if (c.w > light.w * 1.2) { // screen area the light can reach; the whole screen when the camera is inside it
			vec2 ext = light.w * vec2(cameraProj[0][0], cameraProj[1][1]) / sqrt(c.w * c.w - light.w * light.w);
			ndc = clamp(c.xy / c.w + corner.xy * ext * 1.15, -1.0, 1.0);
		}
		gl_Position = vec4(ndc, 0.0, 1.0);
		return;
	#endif

	vec3 camPos = cameraViewInv[3].xyz;
	vec3 camRight = cameraViewInv[0].xyz, camUp = cameraViewInv[1].xyz, camBack = cameraViewInv[2].xyz;
	vec3 center = posStart.xyz;
	vec2 size = vec2(R);
	float roll = 0.0, flip = 1.0, push = 0.0;
	vec3 ax = camRight, ay = camUp;

	vec3 earth = textureLod(miniMap, clamp(center.xz / mapSize.xy, 0.0, 1.0), 3.0).rgb;

	if (part == 1) { // ---- dust rolling out along the ground: many big, faint sprites, so no single one shows
		float reach = amounts.w;
		float life = (40.0 + shape.y * 0.75) * (0.55 + 0.45 * hash(n + 3.1));
		float a = age / life;
		if (reach <= 0.0 || a >= 1.0 || n >= 14.0 + reach * 0.3) { Hide(); return; }
		float ang = 2.39996 * n + 6.2832 * hash(0.0) + 0.7 * hash(n); // golden angle: even all round
		float d = reach * (0.15 + 1.10 * hash(n + 7.0)) * (1.0 - exp(-4.5 * a)); // from standing still to the full reach
		float s = reach * (0.24 + 0.26 * hash(n + 11.0)) * (0.5 + 1.0 * sqrt(a));
		size = vec2(s, s * 0.68); // it hugs the ground
		center.xz += vec2(cos(ang), sin(ang)) * d;
		center.y = GroundAt(center.xz) + size.y * (0.25 + 0.35 * a);
		roll = (hash(n + 5.0) - 0.5) * 0.7;
		tint.rgb = mix(earth * 1.22 + 0.04, vec3(0.76, 0.66, 0.56), 0.35);
		tint.a = 0.40 * smoothstep(0.0, 0.14, a) * pow(1.0 - a, 1.3);
		push = s * 0.6;
		softness = s * 0.8;
		look.y = hash(n + 13.0) * 40.0;
		look.z = a;
	} else if (part == 2) { // ---- fireball and smoke
		float a = age / shape.y;
		if (R <= 0.0 || a >= 1.0) { Hide(); return; }
		float h = R * 1.55;
		size = vec2(h);
		roll = (hash(1.0) - 0.5) * 0.24;
		flip = hash(2.0) > 0.5 ? 1.0 : -1.0;
		if (shape.w > 1.5) roll = 6.2832 * hash(1.0) * (1.0 - misc.x);
		ax = camRight * cos(roll) + camUp * sin(roll);
		ay = camUp * cos(roll) - camRight * sin(roll);
		if (shape.w < 1.5) center += ay * h * 0.56; // ground zero sits this far below the middle of the sheet
		uv.z = SheetFrame(a);
		tint = vec4(extra.y * mix(vec3(1.0), earth * 2.2 + 0.15, 0.35 * misc.x), mix(0.68, 1.0, smoothstep(8.0, 60.0, R))); // blasts on the ground carry some of it up
		push = h * 0.85;
		softness = h * (0.30 - 0.10 * CRISP);
		look.z = a;
	} else if (part == 3) { // ---- clods of earth
		float life = 26.0 + 2.2 * sqrt(R) * (0.6 + 0.8 * hash(n + 20.0));
		if (n >= extra.x || age >= life) { Hide(); return; }
		float ang = 6.2832 * hash(n + 21.0), up = mix(0.45, 0.95, hash(n + 22.0));
		vec3 dir = vec3(cos(ang) * sqrt(1.0 - up * up), up, sin(ang) * sqrt(1.0 - up * up));
		vec3 vel;
		center += Throw(dir * (0.9 + 0.55 * sqrt(R)) * (0.4 + 0.9 * hash(n + 23.0)), 0.035, 0.17, age, vel);
		if (center.y < GroundAt(center.xz)) { Hide(); return; }
		size = vec2((0.35 + 0.11 * sqrt(R)) * (0.5 + hash(n + 24.0)));
		roll = age * (hash(n + 25.0) - 0.5) * 0.9;
		tint.rgb = earth * 0.7 + light.rgb * Burn(age) * 0.12;
		tint.a = 1.0 - smoothstep(0.7, 1.0, age / life);
		look.z = hash(n + 26.0);
	} else if (part == 4) { // ---- sparks: streaks that cool as they fly
		float life = (9.0 + 3.0 * sqrt(max(R, 1.0))) * (0.35 + 0.9 * hash(n + 30.0));
		if (n >= amounts.y || age >= life) { Hide(); return; }
		float ang = 6.2832 * hash(n + 31.0), up = mix(misc.x > 0.5 ? 0.05 : -1.0, 1.0, hash(n + 32.0));
		vec3 dir = vec3(cos(ang) * sqrt(1.0 - up * up), up, sin(ang) * sqrt(1.0 - up * up));
		vec3 vel;
		center += Throw(dir * amounts.z * (0.25 + 0.95 * hash(n + 33.0)), 0.075, 0.13, age, vel);
		center.y = max(center.y, GroundAt(center.xz) + 0.5);
		float a = age / life;
		float dist = length(camPos - center);
		float w = max((0.28 + 0.035 * sqrt(R)) * (0.6 + 0.8 * hash(n + 34.0)), dist * 0.0012); // never thinner than about a pixel
		vec3 along = vel * 2.0;
		vec3 side = cross(along, camPos - center);
		float sl = length(side);
		side = sl > 0.0001 ? side / sl : camRight;
		vec3 pos = center + side * corner.x * w + along * (corner.y * 0.5 - 0.5) + normalize(vel + 0.0001) * corner.y * w;
		tint = vec4(misc.yzw * mix(vec3(2.6, 2.2, 1.6), vec3(1.3, 0.42, 0.10), smoothstep(0.0, 0.8, a)), 1.0);
		tint.rgb *= (1.0 - a * a) * (0.6 + 0.4 * sin(age * 3.1 + n * 7.0));
		gl_Position = cameraViewProj * vec4(pos, 1.0);
		uv.w = -(cameraView * vec4(pos, 1.0)).z;
		softness = 1.0;
		return;
	} else { // ---- glow in the air around the fire
		float flash = exp(-age / (1.2 + 0.16 * sqrt(max(R, 1.0))));
		float glow = flash + 0.34 * Burn(age);
		if (extra.w <= 0.0 || glow < 0.012) { Hide(); return; }
		if (misc.x > 0.5) center.y += R * 0.45;
		size = vec2(extra.w * (0.8 + 0.35 * (1.0 - flash)));
		tint = vec4(light.rgb / max(max(light.r, light.g), max(light.b, 0.001)) * glow, flash);
		push = extra.w * 0.45;
		softness = extra.w * 0.25;
	}

	if (part != 2) {
		ax = camRight * cos(roll) + camUp * sin(roll);
		ay = camUp * cos(roll) - camRight * sin(roll);
	}
	sunLocal = vec3(dot(sunDir.xyz, ax) * flip, dot(sunDir.xyz, ay), dot(sunDir.xyz, camBack));
	if (part == 1) {
		float fall = clamp(1.0 - distance(posStart.xyz, center) / max(light.w, 1.0), 0.0, 1.0);
		blastLight = Burn(age) * fall * fall;
	}

	// Sprites are flat, blasts are not: draw them nearer the camera (same place and size on
	// screen) so the ground they stand on does not slice through them.
	vec3 toCam = camPos - center;
	float dist = length(toCam);
	push = min(push, dist * 0.5);
	center += toCam / dist * push;
	size *= (dist - push) / dist;

	vec3 pos = center + ax * corner.x * size.x + ay * corner.y * size.y;
	uv.x = corner.x * flip * 0.5 + 0.5;
	uv.w = -(cameraView * vec4(pos, 1.0)).z;
	gl_Position = cameraViewProj * vec4(pos, 1.0);
}
]]

local depthDefs = [[
uniform sampler2D depthTex;
float SceneNDC(ivec2 p) {
	float d = texelFetch(depthTex, clamp(p, ivec2(0), textureSize(depthTex, 0) - 1), 0).x;
	#if DEPTH_CLIP01 == 1
		return d;
	#else
		return d * 2.0 - 1.0;
	#endif
}
]]

local fsLightSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 20000

uniform sampler2D screenTex;
//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

in LightVS {
	flat vec4 lightPos;
	flat vec3 lightColor;
};
out vec4 fragColor;

vec3 WorldAt(ivec2 p) {
	vec2 ndc = (vec2(p) + 0.5) / vec2(textureSize(depthTex, 0)) * 2.0 - 1.0;
	vec4 w = cameraViewProjInv * vec4(ndc, SceneNDC(p), 1.0);
	return w.xyz / w.w;
}

void main()
{
	ivec2 p = ivec2(gl_FragCoord.xy - viewGeometry.zw);
	vec3 P = WorldAt(p);
	vec3 toLight = lightPos.xyz - P;
	float d = length(toLight);
	if (d >= lightPos.w) discard;

	// surface direction from the depth, taking the nearer neighbour on each side so edges stay clean
	vec3 r = WorldAt(p + ivec2(1, 0)) - P, l = P - WorldAt(p - ivec2(1, 0));
	vec3 u = WorldAt(p + ivec2(0, 1)) - P, b = P - WorldAt(p - ivec2(0, 1));
	vec3 N = cross(dot(r, r) < dot(l, l) ? r : l, dot(u, u) < dot(b, b) ? u : b);
	N = normalize(N + 1e-9);
	if (dot(N, cameraViewInv[3].xyz - P) < 0.0) N = -N;

	float ndl = max(dot(N, toLight / max(d, 0.001)) * 0.8 + 0.2, 0.0);
	float x = d / lightPos.w;
	float fall = (1.0 - x * x);
	fall = fall * fall / (1.0 + 9.0 * x * x);
	vec3 scene = texelFetch(screenTex, p, 0).rgb;
	vec3 lit = lightColor * ndl * fall;
	fragColor = vec4(lit * (scene * 2.4 + 0.035), 0.0);
}
]]

local fsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 30000

uniform sampler2D ground1A;
uniform sampler2D ground1B;
uniform sampler2D ground2A;
uniform sampler2D ground2B;
uniform sampler2D airA;
uniform sampler2D airB;
//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 uv;
	vec4 tint;
	vec3 sunLocal;
	float blastLight;
	flat vec3 blastColor;
	flat vec4 look;
	flat float softness;
};
out vec4 fragColor; // premultiplied: alpha 0 adds light, alpha 1 covers

vec4 Cell(sampler2D tex, vec2 p, float frame) { // two neighbouring frames, blended
	float f = clamp(frame, 0.0, 62.999), i = floor(f);
	p = clamp(p, 0.004, 0.996);
	vec2 c0 = vec2(mod(i, 8.0), floor(i / 8.0)), c1 = vec2(mod(i + 1.0, 8.0), floor((i + 1.0) / 8.0));
	vec2 dx = dFdx(p) / 8.0, dy = dFdy(p) / 8.0;
	p.y = 1.0 - p.y; // row 0 of the image is its top
	vec4 here = mix(textureGrad(tex, (c0 + p) / 8.0, dx, dy), textureGrad(tex, (c1 + p) / 8.0, dx, dy), f - i);
	// crisper: push every texel away from the average of what is around it
	vec2 size = vec2(textureSize(tex, 0));
	float lod = max(0.5 * log2(max(dot(dx * size, dx * size), dot(dy * size, dy * size))), 0.0) + 2.6;
	vec4 around = mix(textureLod(tex, (c0 + p) / 8.0, lod), textureLod(tex, (c1 + p) / 8.0, lod), f - i);
	return clamp(here + (here - around) * 0.45 * CRISP, 0.0, 1.0);
}

float Rand(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float Noise(vec2 p) {
	vec2 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(Rand(i), Rand(i + vec2(1, 0)), f.x), mix(Rand(i + vec2(0, 1)), Rand(i + vec2(1, 1)), f.x), f.y);
}

// light reaching the eye from one direction, from the six baked ones
float SixWay(vec4 a, vec4 b, vec3 L) {
	vec3 w = L * L;
	float s = w.x * (L.x > 0.0 ? a.r : b.r) + w.y * (L.y > 0.0 ? a.g : b.g) + w.z * (L.z > 0.0 ? b.b : a.b);
	float full = s / max(a.a, 0.01);
	full = mix(full, min(full, 1.0) * mix(0.62, 1.0, smoothstep(0.05, 0.55, a.a)), CRISP); // no bright rim where it is thin
	return a.a * pow(full, 1.5 + 0.35 * CRISP) * (1.55 + 0.20 * CRISP); // deepen the folds
}

vec3 FireColor(float i) { // deep red, orange, yellow, white with rising heat
	return vec3(1.0) - exp(-vec3(3.4 * i, 1.75 * pow(i, 1.45), 0.50 * pow(i, 2.2)));
}

void main()
{
	int part = int(look.x + 0.5);
	ivec2 p = ivec2(gl_FragCoord.xy - viewGeometry.zw);
	float sceneDepth = cameraProj[3][2] / (SceneNDC(p) + cameraProj[2][2]);
	float soft = clamp((sceneDepth - uv.w) / softness, 0.0, 1.0);
	vec2 q = uv.xy * 2.0 - 1.0;

	if (part == 1) {
		// soft all the way to its edge, with slowly churning wisps instead of an outline
		float body = 1.0 - smoothstep(0.0, 1.0, length(q));
		if (body <= 0.0) discard;
		vec2 w = q * 1.5 + look.y;
		float wisps = Noise(w + look.z * 0.8) * 0.6 + Noise(w * 2.3 - look.z * 1.3) * 0.4;
		float al = tint.a * soft * body * (0.35 + 1.3 * wisps);
		vec3 lit = tint.rgb * (sunDiffuseMap.rgb * (0.35 + 0.65 * max(sunDir.y, 0.0)) + sunAmbientMap.rgb * 0.8);
		lit += tint.rgb * blastColor * blastLight * 0.35;
		fragColor = vec4(lit * al, al);
	} else if (part == 2) {
		vec4 a, b;
		if (look.y < 0.5)         { a = Cell(ground1A, uv.xy, uv.z); b = Cell(ground1B, uv.xy, uv.z); }
		else if (look.y < 1.5)    { a = Cell(ground2A, uv.xy, uv.z); b = Cell(ground2B, uv.xy, uv.z); }
		else                      { a = Cell(airA, uv.xy, uv.z);     b = Cell(airB, uv.xy, uv.z); }
		if (a.a < 0.004 && b.a < 0.004) discard;

		// Detail finer than the sheets have, drifting outward with the smoke: it frays the thin
		// edges and leaves the thick middle alone.
		vec2 w = q * (9.0 - 3.0 * look.z) + look.w * 0.01 + vec2(0.0, -look.z * 3.0);
		w += (vec2(Noise(w * 0.7 + 3.1), Noise(w * 0.7 + 17.3)) - 0.5) * 1.6;
		float grain = Noise(w) * 0.5 + Noise(w * 2.1 + 5.0) * 0.3 + Noise(w * 4.3 + 9.0) * 0.2 - 0.5;
		float whole = max(a.a, 0.004);
		float cut = clamp(whole + grain * 0.75 * (1.0 - whole), 0.0, 1.0);
		cut = smoothstep(0.04, 0.86, cut) * smoothstep(0.0, 0.10, whole); // a tighter edge
		cut = mix(whole, cut, CRISP);
		grain *= CRISP;
		a *= cut / whole;
		b.rgb *= cut / whole;
		a.rgb *= 1.0 + grain * 0.5;
		b.rgb *= 1.0 + grain * 0.5;

		vec3 sun = sunDiffuseMap.rgb * SixWay(a, b, normalize(sunLocal));
		float open = (a.r + a.b + b.r + b.b) * 0.17 + a.g * 0.32 + b.g * 0.0;
		vec3 smoke = tint.rgb * (sun * 1.5 + sunAmbientMap.rgb * open * 0.75);

		// smoke thins from its edges inward as it ages
		float keep = tint.a * soft;
		float thin = smoothstep(0.25, 0.9, look.z);
		keep *= mix(1.0, smoothstep(0.0, 0.9, a.a), thin) * (1.0 - smoothstep(0.38, 1.0, look.z));
		float heat = -log(max(1.0 - b.a, 0.004)) / 1.5;
		heat *= mix(1.0, mix(0.74, 1.12, smoothstep(0.03, 0.6, heat + grain * 0.35)), CRISP); // dark creases between bright billows
		vec3 fire = FireColor(heat * look.w);
		fragColor = vec4(smoke * keep + fire * min(soft * 1.5, 1.0), a.a * keep);
	} else if (part == 3) {
		float ang = atan(q.y, q.x);
		float edge = 0.62 + 0.16 * sin(ang * 3.0 + look.z * 20.0) + 0.12 * sin(ang * 5.0 + look.z * 50.0);
		float al = smoothstep(edge, edge - 0.25, length(q)) * tint.a;
		fragColor = vec4(tint.rgb * (0.7 + 0.5 * q.y) * al, al);
	} else if (part == 4) {
		float across = 1.0 - q.x * q.x;
		float tail = smoothstep(-1.0, 0.7, q.y) * smoothstep(1.0, 0.75, q.y);
		fragColor = vec4(tint.rgb * across * across * tail, 0.0);
	} else {
		float d = length(q);
		if (d >= 1.0) discard;
		float halo = pow(1.0 - d, 2.6);
		float core = exp(-d * d * 26.0) * tint.a;
		fragColor = vec4((tint.rgb * halo * 0.50 + vec3(1.0, 0.92, 0.80) * core * 0.9) * soft, 0.0);
	}
}
]]

-- The beam: glare at the impact, the column of light, embers. Blended so that it saturates
-- softly to white instead of clipping.
local vsBeamSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 40000

layout (location = 0) in vec4 corner;   // xy: -1..1 quad corner, z: number within its part, w: part
layout (location = 1) in vec4 hitStart; // where it lands, first frame
layout (location = 2) in vec4 topEnd;   // where it comes from, frame it went out
layout (location = 3) in vec4 velSeed;  // movement of the impact per frame, seed 0..1
layout (location = 4) in vec4 colWidth; // colour, radius of the white core
layout (location = 5) in vec4 sizes;    // radius of the glow round the column, radius of the glare, brightness

//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

out DataVS {
	vec4 uv;          // xy: position in the quad (column: elmos from the axis, elmos above the impact)
	flat vec4 look;   // part, time in frames, seed, strength
	flat vec4 color;  // colour, core radius
	flat float reach; // radius the quad covers
};

float hash(float n) { return fract(sin((n + velSeed.w * 91.7) * 12.9898) * 43758.5453); }
void Hide() { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); }

// how much of the impact the camera can see, so hills and buildings hide the glare
float Visible(vec3 c) {
	float seen = 0.0;
	ivec2 res = textureSize(depthTex, 0);
	for (int i = 0; i < 9; i++) {
		vec3 q = c + (cameraViewInv[0].xyz * (float(i % 3) - 1.0) + cameraViewInv[1].xyz * (float(i / 3) - 1.0)) * colWidth.w * 1.6;
		vec4 clip = cameraViewProj * vec4(q, 1.0);
		vec2 ndc = clip.xy / clip.w;
		float d = -(cameraView * vec4(q, 1.0)).z;
		float scene = cameraProj[3][2] / (SceneNDC(ivec2((ndc * 0.5 + 0.5) * vec2(res))) + cameraProj[2][2]);
		seen += (any(greaterThan(abs(ndc), vec2(1.0))) || scene > d - colWidth.w * 4.0) ? 1.0 : 0.0;
	}
	return smoothstep(0.0, 0.7, seen / 9.0);
}

void main()
{
	float now = timeInfo.x + timeInfo.w;
	float age = now - hitStart.w, gone = max(now - topEnd.w, 0.0);
	int part = int(corner.w + 0.5);
	vec3 camPos = cameraViewInv[3].xyz;
	vec3 hit = hitStart.xyz + velSeed.xyz * timeInfo.w * (gone > 0.0 ? 0.0 : 1.0);
	uv = vec4(0.0);
	look = vec4(corner.w, now, velSeed.w, 0.0);
	color = colWidth;
	reach = 1.0;
	float power = smoothstep(-0.5, 3.0, age) * (1.0 + 0.9 * exp(-max(age, 0.0) / 6.0)) * sizes.z;
	power *= 1.0 + 0.05 * sin(now * 2.9) + 0.04 * sin(now * 4.7 + 1.0); // alive, not flickering

	if (part == 0) { // ---- glare
		float fade = clamp(1.0 - gone / 24.0, 0.0, 1.0);
		vec3 c = hit + vec3(0.0, colWidth.w * 0.6, 0.0);
		if (fade <= 0.0 || (cameraViewProj * vec4(c, 1.0)).w <= 1.0) { Hide(); return; }
		look.w = power * fade * fade * Visible(c);
		if (look.w <= 0.004) { Hide(); return; }
		reach = max(sizes.y, length(camPos - c) * 0.16) * mix(0.6, 1.0, fade);
		color.w = colWidth.w / reach;
		uv.xy = corner.xy;
		gl_Position = cameraViewProj * vec4(c + (cameraViewInv[0].xyz * corner.x + cameraViewInv[1].xyz * corner.y) * reach, 1.0);
	} else if (part == 1) { // ---- the column of light, turned to face the camera
		float fade = clamp(1.0 - gone / 12.0, 0.0, 1.0);
		if (fade <= 0.0) { Hide(); return; }
		vec3 up = topEnd.xyz - hitStart.xyz;
		float len = length(up);
		up /= len;
		vec3 side = cross(up, camPos - hit);
		float sl = length(side); // distance from the camera to the beam's axis
		side /= max(sl, 0.001);
		look.w = power * fade * fade * smoothstep(20.0, 160.0, sl);
		color.w = colWidth.w * (0.25 + 0.75 * fade) * smoothstep(-1.0, 5.0, age);
		reach = sizes.x;
		uv.xy = vec2(corner.x * reach, mix(-colWidth.w * 2.0, len, corner.y * 0.5 + 0.5));
		gl_Position = cameraViewProj * vec4(hit + side * uv.x + up * uv.y, 1.0);
	} else { // ---- embers drawn up round the beam
		float n = corner.z;
		float life = mix(22.0, 50.0, hash(n + 1.0));
		float t = (now + hash(n + 2.0) * life) / life;
		float born = floor(t);
		t -= born;
		float bornAt = now - t * life;
		if (bornAt < hitStart.w || bornAt > topEnd.w) { Hide(); return; } // only while it burns
		float r1 = hash(n + born * 7.3), r2 = hash(n + born * 3.1 + 40.0);
		float ang = 6.2832 * r1 + t * mix(2.0, 5.0, r2);
		float d = mix(colWidth.w * 1.2, sizes.x * 0.75, r2) * (0.35 + 0.65 * sqrt(t));
		// each stays where it was thrown up, so a moving beam leaves them behind it
		vec3 c = hit - velSeed.xyz * t * life + vec3(cos(ang) * d, 4.0 + sizes.x * (0.6 + 1.5 * r1) * t * (0.5 + 0.5 * t), sin(ang) * d);
		float s = max(mix(1.3, 2.8, r2) * (1.0 - 0.6 * t), length(camPos - c) * 0.0018);
		look.w = min(power, 1.4) * smoothstep(0.0, 0.1, t) * (1.0 - t);
		uv.xy = corner.xy;
		gl_Position = cameraViewProj * vec4(c + cameraViewInv[0].xyz * corner.x * s + cameraViewInv[1].xyz * corner.y * s * 2.2, 1.0);
	}
}
]]

local fsBeamSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 50000

in DataVS {
	vec4 uv;
	flat vec4 look;
	flat vec4 color;
	flat float reach;
};
out vec4 fragColor;

float Rand(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float Noise(vec2 p) {
	vec2 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(Rand(i), Rand(i + vec2(1, 0)), f.x), mix(Rand(i + vec2(0, 1)), Rand(i + vec2(1, 1)), f.x), f.y);
}
// noise round a circle, without a seam
float Around(float ang, float n, float t) {
	return Noise(vec2(cos(ang), sin(ang)) * n + vec2(t, look.z * 60.0 - t * 0.6));
}

void main()
{
	const vec3 WHITE = vec3(1.0, 0.97, 0.90);
	float t = look.y;
	vec3 c;
	if (look.x < 0.5) { // glare: a white heart, a warm bloom, fine shifting rays, a long thin streak
		vec2 q = uv.xy;
		float d = length(q);
		if (d >= 1.0) discard;
		float edge = (1.0 - d) * (1.0 - d);
		float core = color.w; // radius of the beam as a share of the quad
		float ang = atan(q.y, q.x);
		float x = d / core;
		float heart = 8.0 * exp(-x * x * 0.085);
		float bloom = 3.2 / (1.0 + x * x * 0.040) + 0.45 * edge;
		float rays = pow(Around(ang, 7.0, t * 0.012), 3.0) * 1.6 + pow(Around(ang, 19.0, -t * 0.020), 4.0) * 1.8;
		rays *= exp(-d * 4.2) * smoothstep(core * 0.5, core * 4.0, d);
		float streak = exp(-abs(q.y) / (core * 0.32)) * exp(-abs(q.x) * 4.5) * 0.8;
		c = WHITE * (heart + streak * 0.6) + mix(color.rgb, WHITE, 0.35 * exp(-x * 0.12)) * (bloom + rays + streak * 0.5) * edge;
	} else if (look.x < 1.5) { // column
		float h = uv.y, d = abs(uv.x);
		float wob = Noise(vec2(h * 0.012 + t * 0.55, look.z * 50.0));      // surges running down it
		float fine = Noise(vec2(h * 0.05 + t * 1.3, uv.x * 0.10 + 7.0));   // filaments
		float foot = exp(-max(h, 0.0) / (color.w * 6.0));                  // it swells where it lands
		float w = color.w * (0.86 + 0.28 * wob) * (1.0 + 0.9 * foot);
		float x = d / w;
		float core = 4.0 * exp(-x * x * x * x * 1.6);
		float sheath = 1.35 * exp(-x * x * 0.30) * (0.65 + 0.7 * fine);
		float edge = max(1.0 - d / reach, 0.0);
		float glow = (0.95 / (1.0 + x * x * 0.07) + 0.16) * edge * edge * (0.8 + 0.4 * wob);
		glow *= smoothstep(-color.w, color.w * 5.0, h); // the glare takes over near the ground
		c = WHITE * core + color.rgb * (sheath + glow);
	} else { // ember
		float d = length(uv.xy);
		float a = max(1.0 - d, 0.0);
		c = mix(color.rgb * vec3(1.0, 0.75, 0.5), WHITE, a * a) * a * a * 5.0;
	}
	fragColor = vec4(1.0 - exp(-c * look.w), 0.0);
}
]]

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local IVT
local lightShader, shader
local quadVBO, instances
local beamShader, beamVBO, beamInstances
local screenTex, depthTex
local vsx, vsy, vpx, vpy = 1, 1, 0, 0
local numVertices = 0

local configs = {}
local live = {}    -- list of {endFrame =, [1..24] instance values}, oldest first
local pending = {} -- secondary blasts waiting for their frame
local beams = {}   -- key -> a burning beam: {x, y, z, ... instance values, light = its row for the light pass}
local lastHit = {} -- key -> frame, so a beam that hits every frame doesn't pile up
local dirty = false

local function MakeShader(fs, light, uniformInt, name, vs)
	local LuaShader = gl.LuaShader
	local engineDefs = LuaShader.GetEngineUniformBufferDefs()
	local clip01 = (not Platform or Platform.glSupportClipSpaceControl) and "1" or "0"
	local defines = LuaShader.CreateShaderDefinesString({ LIGHT = light, CRISP = string.format("%.3f", CRISP), DEPTH_CLIP01 = clip01, RING = RING })
	local function Fill(src)
		src = src:gsub("//__DEPTHDEFS__", function() return depthDefs end)
		src = src:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end)
		src = src:gsub("//__DEFINES__", function() return defines end)
		return src
	end
	local s = LuaShader({ vertex = Fill(vs or vsSrc), fragment = Fill(fs), uniformInt = uniformInt }, name)
	return s:Initialize() and s or nil
end

local function FreeScreenTextures()
	if screenTex then gl.DeleteTexture(screenTex); screenTex = nil end
	if depthTex then gl.DeleteTexture(depthTex); depthTex = nil end
end

local function MakeScreenTextures()
	FreeScreenTextures()
	vsx, vsy, vpx, vpy = spGetViewGeometry()
	local opts = { min_filter = GL.NEAREST, mag_filter = GL.NEAREST, wrap_s = GL.CLAMP_TO_EDGE, wrap_t = GL.CLAMP_TO_EDGE }
	screenTex = gl.CreateTexture(vsx, vsy, opts)
	opts.format = 0x1902 -- GL_DEPTH_COMPONENT
	depthTex = gl.CreateTexture(vsx, vsy, opts)
	return screenTex and depthTex
end

function Explosions.Init(fxConfigs)
	configs = fxConfigs
	if not (gl.CreateShader and gl.GetVBO and gl.GetVAO and gl.CopyToTexture) then
		spEcho("fx_explosions_gl4: no GL4 support, explosions disabled")
		return false
	end
	if not (gl.LuaShader and gl.InstanceVBOTable) then
		VFS.Include("modules/graphics/init.lua").Init(gl)
	end
	IVT = gl.InstanceVBOTable

	lightShader = MakeShader(fsLightSrc, 1, { screenTex = 8, depthTex = 9 }, "MCL Explosion Light GL4")
	shader = MakeShader(fsSrc, 0, {
		ground1A = 0, ground1B = 1, ground2A = 2, ground2B = 3, airA = 4, airB = 5,
		depthTex = 9, heightMap = 10, miniMap = 11,
	}, "MCL Explosions GL4")
	beamShader = MakeShader(fsBeamSrc, 0, { depthTex = 9 }, "MCL Orbital Beam GL4", vsBeamSrc)
	if not (lightShader and shader and beamShader) then
		spEcho("fx_explosions_gl4: shader compile failed, explosions disabled")
		return false
	end

	-- the light's quad first, then the parts in the order they are drawn
	local verts = {}
	local function Quads(part, count)
		for i = 0, count - 1 do
			for _, c in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { 1, 1 }, { -1, 1 }, { -1, -1 } }) do
				verts[#verts + 1] = c[1]
				verts[#verts + 1] = c[2]
				verts[#verts + 1] = i
				verts[#verts + 1] = part
			end
		end
	end
	Quads(0, 1)
	Quads(1, RING)
	Quads(3, CLODS)
	Quads(2, 1)
	Quads(4, SPARKS)
	Quads(5, 1)
	numVertices = #verts / 4
	quadVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not quadVBO then return false end
	quadVBO:Define(numVertices, { { id = 0, name = "corner", size = 4 } })
	quadVBO:Upload(verts)

	verts = {}
	Quads(0, 1)
	Quads(1, 1)
	Quads(2, EMBERS)
	beamVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not beamVBO then return false end
	beamVBO:Define(#verts / 4, { { id = 0, name = "corner", size = 4 } })
	beamVBO:Upload(verts)
	beamInstances = IVT.makeInstanceVBOTable({
		{ id = 1, name = "hitStart", size = 4 },
		{ id = 2, name = "topEnd", size = 4 },
		{ id = 3, name = "velSeed", size = 4 },
		{ id = 4, name = "colWidth", size = 4 },
		{ id = 5, name = "sizes", size = 4 },
	}, MAX_BEAMS, "MCL orbital beams GL4")
	if not beamInstances then return false end
	beamInstances.VAO = IVT.makeVAOandAttach(beamVBO, beamInstances.instanceVBO)

	instances = IVT.makeInstanceVBOTable({
		{ id = 1, name = "posStart", size = 4 },
		{ id = 2, name = "shape", size = 4 },
		{ id = 3, name = "light", size = 4 },
		{ id = 4, name = "amounts", size = 4 },
		{ id = 5, name = "extra", size = 4 },
		{ id = 6, name = "misc", size = 4 },
	}, MAX_EXPLOSIONS + MAX_BEAMS, "MCL explosions GL4")
	if not instances then return false end
	instances.numVertices = numVertices
	instances.primitiveType = GL.TRIANGLES
	instances.vertexVBO = quadVBO
	instances.VAO = IVT.makeVAOandAttach(quadVBO, instances.instanceVBO)
	return MakeScreenTextures() and true or false
end

function Explosions.ViewResize()
	if instances then MakeScreenTextures() end
end

--------------------------------------------------------------------------------
-- Adding and dropping
--------------------------------------------------------------------------------

local WHITE = { 1, 1, 1 }

-- Shows the effect called name (an entry of fx_explosion_fxs.lua) at a world position, for
-- everyone: explosions are seen outside sight and radar range too.
-- key: hits that share one within 4 frames count as the same hit (a beam on its target).
function Explosions.Add(name, x, y, z, key)
	local fx = configs[name]
	if not instances or not fx then return end
	local frame = spGetGameFrame()
	if key then
		if frame - (lastHit[key] or -100) < 4 then return end
		lastHit[key] = frame
	end

	local ground = spGetGroundHeight(x, z)
	local surface = math.max(ground, 0)
	local onGround = ground >= -2 and y - surface < (fx.groundReach or AIRBURST)
	local r = fx.radius or 0
	local size = 0.92 + 0.16 * rand() -- no two quite alike
	local sheet = fx.sheet
	if not sheet then sheet = (y - surface < AIRBURST or fx.groundReach and onGround) and (rand() < 0.5 and "ground1" or "ground2") or "air" end
	if sheet ~= "air" then y = surface end -- the ground sheets stand on the ground
	local c, sc = fx.color, fx.sparkColor or WHITE
	local life = (fx.life or 1) * (0.92 + 0.16 * rand())
	local lightLife = fx.lightLife or life * 0.4
	local e = {
		x, y, z, frame,
		r * size, life, rand(), SHEETS[sheet],
		c[1] * fx.light, c[2] * fx.light, c[3] * fx.light, fx.lightRadius,
		lightLife, math.min(fx.sparks or 0, SPARKS), fx.sparkSpeed or 0, onGround and fx.ring or 0,
		onGround and math.min(fx.clods or 0, CLODS) or 0, fx.smoke or 0.5, fx.heat or 1, fx.glow or 0,
		onGround and 1 or 0, sc[1], sc[2], sc[3],
	}
	-- longest-lived part: smoke, dust (see the shader), light, or sparks
	e.endFrame = frame + math.max(life, lightLife, (onGround and fx.ring) and 40 + life * 0.75 or 0,
		(fx.sparks or 0) > 0 and (9 + 3 * math.sqrt(math.max(r, 1))) * 1.25 or 0,
		(onGround and fx.clods) and 26 + 3.1 * math.sqrt(r) or 0) + 1
	live[#live + 1] = e
	if #live > MAX_EXPLOSIONS then table.remove(live, 1) end
	dirty = true

	-- later, smaller blasts around it (ammunition cooking off)
	for _, pop in ipairs(fx.pops or {}) do
		for _ = 1, pop.count do
			pending[#pending + 1] = {
				name = pop.name, frame = frame + pop.delay[1] + rand() * (pop.delay[2] - pop.delay[1]),
				x = x + (rand() - 0.5) * 2 * pop.spread, y = y + rand() * (pop.rise or pop.spread * 0.5), z = z + (rand() - 0.5) * 2 * pop.spread,
			}
		end
	end
end

-- A hit of a beam that burns on (config entry with a beam table). Call it for every hit; the
-- burn goes out by itself when they stop. tx, ty, tz: where the beam comes from.
function Explosions.Burn(name, key, x, y, z, tx, ty, tz)
	local fx = configs[name]
	if not instances or not fx then return end
	local cfg = fx.beam
	local frame = spGetGameFrame()
	local b = beams[key]
	if not b or b.out then
		b = {
			x, y, z, frame,
			tx, ty, tz, frame + 1e6,
			0, 0, 0, rand(),
			cfg.color[1], cfg.color[2], cfg.color[3], cfg.width,
			cfg.glow, cfg.glare, cfg.brightness or 1, 0,
			hit = frame,
		}
		local c, l = cfg.color, cfg.light
		b.light = { x, y, z, frame, 0, 1, rand(), 0, c[1] * l, c[2] * l, c[3] * l, cfg.lightRadius,
			1000, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1 }
		beams[key] = b
		if cfg.start then Explosions.Add(cfg.start, x, y, z) end
		if cfg.shockwave and GG.FXDistortion then GG.FXDistortion.AddShockwave(x, y, z, cfg.shockwave, 23) end
	elseif b.hit == frame then -- it went through a unit to the ground: keep the lower hit
		if y >= b[2] then return end
		b[2] = y
	else
		local dt = frame - b.hit
		y = b[2] + (y - b[2]) * 0.5 -- eases over the edges of units and buildings
		b[9], b[10], b[11] = (x - b[1]) / dt, (y - b[2]) / dt, (z - b[3]) / dt
		b[1], b[2], b[3] = x, y, z
		b[5], b[6], b[7] = tx, ty, tz
		b.hit = frame
	end
	local e = b.light
	e[1], e[2], e[3], e[4] = b[1], b[2] + cfg.width * 2.5, b[3], frame -- just above the ground, so it rakes across it
	dirty = true
	Explosions.Add(name, x, b[2], z, key) -- fire, sparks and smoke along the cut
end

local function UpdateBeams(frame)
	for key, b in pairs(beams) do
		if not b.out and frame - b.hit > 2 then
			b.out = frame
			b[8] = frame
			b.light[4], b.light[13] = frame, 26 -- now let the light die down
			dirty = true
		elseif b.out and frame - b.out > 60 then
			beams[key] = nil
			dirty = true
		end
	end
end

-- Once per game frame.
function Explosions.Update(frame)
	if not instances then return end
	UpdateBeams(frame)
	for i = #pending, 1, -1 do
		local p = pending[i]
		if p.frame <= frame then
			pending[i] = pending[#pending]
			pending[#pending] = nil
			Explosions.Add(p.name, p.x, p.y, p.z)
		end
	end
	local n = 0
	local count = #live
	for i = 1, count do
		local e = live[i]
		if e.endFrame > frame then
			n = n + 1
			live[n] = e
		end
	end
	for i = n + 1, count do live[i] = nil end
	if n ~= count then dirty = true end
	if frame % 300 == 0 then
		for key, last in pairs(lastHit) do
			if frame - last > 30 then lastHit[key] = nil end
		end
	end
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

local function Upload()
	local data, step = instances.instanceData, instances.instanceStep
	local n = #live
	for i = 1, n do
		local e, o = live[i], (i - 1) * step
		for j = 1, step do data[o + j] = e[j] end
	end
	local bData, bStep, bn = beamInstances.instanceData, beamInstances.instanceStep, 0
	for _, b in pairs(beams) do
		if bn == MAX_BEAMS then break end
		for j = 1, step do data[n * step + j] = b.light[j] end
		for j = 1, bStep do bData[bn * bStep + j] = b[j] end
		n, bn = n + 1, bn + 1
	end
	instances.usedElements = n
	beamInstances.usedElements = bn
	if n > 0 then IVT.uploadAllElements(instances) end
	if bn > 0 then IVT.uploadAllElements(beamInstances) end
	dirty = false
end

function Explosions.Draw()
	if not instances or not (live[1] or next(beams)) then return end
	if dirty then Upload() end
	local count = instances.usedElements

	gl.CopyToTexture(screenTex, 0, 0, vpx, vpy, vsx, vsy)
	gl.CopyToTexture(depthTex, 0, 0, vpx, vpy, vsx, vsy)

	gl.Culling(false)
	gl.DepthMask(false)
	gl.Texture(8, screenTex)
	gl.Texture(9, depthTex)
	gl.Texture(10, "$heightmap")
	gl.Texture(11, "$minimap")

	gl.DepthTest(false)
	gl.Blending(GL.ONE, GL.ONE)
	lightShader:Activate()
	instances.VAO:DrawArrays(GL.TRIANGLES, 6, 0, count, 0)
	lightShader:Deactivate()

	gl.DepthTest(true)
	gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
	for i = 1, #TEXTURES do gl.Texture(i - 1, TEXTURES[i]) end
	shader:Activate()
	instances.VAO:DrawArrays(GL.TRIANGLES, numVertices - 6, 6, count, 0)
	shader:Deactivate()

	local burning = beamInstances.usedElements
	if burning > 0 then
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_COLOR)
		beamShader:Activate()
		beamInstances.VAO:DrawArrays(GL.TRIANGLES, 6 + EMBERS * 6, 6, burning, 0)
		gl.DepthTest(false) -- the glare checks for itself whether the impact is in view
		beamInstances.VAO:DrawArrays(GL.TRIANGLES, 6, 0, burning, 0)
		beamShader:Deactivate()
		gl.DepthTest(true)
	end

	for i = 0, 11 do gl.Texture(i, false) end
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end

function Explosions.Shutdown()
	if instances then
		if instances.VAO then instances.VAO:Delete() end
		if instances.instanceVBO then instances.instanceVBO:Delete() end
		instances = nil
	end
	if beamInstances then
		if beamInstances.VAO then beamInstances.VAO:Delete() end
		if beamInstances.instanceVBO then beamInstances.instanceVBO:Delete() end
		beamInstances = nil
	end
	if beamVBO then beamVBO:Delete(); beamVBO = nil end
	if beamShader then beamShader:Finalize(); beamShader = nil end
	if quadVBO then quadVBO:Delete(); quadVBO = nil end
	if lightShader then lightShader:Finalize(); lightShader = nil end
	if shader then shader:Finalize(); shader = nil end
	for i = 1, #TEXTURES do gl.DeleteTexture(TEXTURES[i]) end
	FreeScreenTextures()
	live, pending, beams = {}, {}, {}
end

return Explosions
