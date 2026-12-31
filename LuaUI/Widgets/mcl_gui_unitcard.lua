function widget:GetInfo()
	return {
		name      = "Unit Card",
		desc      = "Displays unit information.",
		author    = "Smoth + zvero + ChatGPT",
		date      = "Jan, 2014",
		license   = "PD",
		layer     = 5,
		enabled   = true  -- loaded by default?
	}
end

--spring stuffs
local spGetSelectedUnits	= Spring.GetSelectedUnits
local spGetUnitDefID		= Spring.GetUnitDefID
local spGetUnitRulesParam	= Spring.GetUnitRulesParam
local spGetUnitHealth		= Spring.GetUnitHealth
local spGiveOrderToUnit		= Spring.GiveOrderToUnit
local spGetUnitWeaponState	= Spring.GetUnitWeaponState
local spGetGameFrame		= Spring.GetGameFrame
local spGetFrameTimeOffset	= Spring.GetFrameTimeOffset

local darkGreen	= { 0.0, 0.7, 0.0, 1.0}
local white	= { 1.0, 1.0, 1.0, 1.0}
local grey	= { 0.4, 0.4, 0.4, 1.0}
local red	= { 1.0, 0.0, 0.0, 1.0}
local black = { 0.0, 0.0, 0.0, 1.0}
local clear = { 0.0, 0.0, 0.0, 0.0}
local olive = { 0.25, 0.3, 0.1, 1.0}

-- 2026-12: drawn with RmlUi (LuaUI/rml/unit_card.rml) instead of Chili. The
-- weapon reload colours (empty bed / loaded fill per status) now live in that
-- file. Same layout, damage display, heat warning, bars, ammo and weapon toggles.
-- Hold H and drag the card to move it; the spot is saved.
local RML_FILE   = "LuaUI/rml/unit_card.rml"
local MODEL_NAME = "mcl_unit_card"
local MCLUI, document, model
-- the window about the unit locked on to in third-person direct control
local TARGET_RML_FILE   = "LuaUI/rml/target_card.rml"
local TARGET_MODEL_NAME = "mcl_target_card"
local targetDocument, targetModel
local savedPositions = {}

local GameConstants = VFS.Include("gamedata/GameConstants.lua", nil, VFS.ZIP)
local ammoTypesInclude = GameConstants.ammoTypes
local ammoTypes = {}
for ammoType, _ in pairs(ammoTypesInclude) do
	ammoTypes[ammoType:lower()] = "ammo_" .. ammoType:lower()
end

local jumpJetsColor	= { 0.3, 0.5, 1.0, 1.0}
local HPColor		= { 0.0, 0.5, 1.0, 1.0}
local XPColor		= white
local heatColorTable		= clear


-- current mech
local currentUnitDefId
local currentUnitType
local currentUnitId
local lastUnitId

local CMD_WEAPON_TOGGLE = Spring.GetGameRulesParam("CMD_WEAPON_TOGGLE")

-- stores all known ammo types for this mech
local ammoNameCache		= {}

local dangerZONE	= false
local phase			= 0

local maxWeaponCount = 32;
local GAME_SPEED = (Game and Game.gameSpeed) or 30

-- because concatination creates strings in mem that can flood the garbage collector
-- we are going to use this lookuptable to mittigate the string building
local weapon_Lookup	= {}

for i=1,maxWeaponCount do
	weapon_Lookup[i] = "weapon_" .. i
end

-------------------------------------------------------------------------------------
-- Function to read string into table
-------------------------------------------------------------------------------------
local function StringToTable(input)
   return loadstring("return " .. (input or "{}"))()
end

-------------------------------------------------------------------------------------
-- Reload helpers
-------------------------------------------------------------------------------------
local function Clamp01(value)
	if value <= 0 then
		return 0
	elseif value >= 1 then
		return 1
	end
	return value
end

local function SafeGetUnitWeaponState(unitID, weaponNum, stateName)
	if not spGetUnitWeaponState then
		return nil
	end

	local ok, value = pcall(spGetUnitWeaponState, unitID, weaponNum, stateName)
	if ok and type(value) == "number" then
		return value
	end

	return nil
end

-- Return the best live estimate of the complete reload cycle in simulation
-- frames. Current Recoil exposes reloadTimeXP as the weapon reload time after
-- the owning unit's reload-speed/experience modifier, in seconds. reloadTime
-- and the static WeaponDef value are retained only as compatibility fallbacks.
local function GetWeaponReloadDurationFrames(unitID, weaponNum, weaponDefID, remainingFrames)
	local candidates = {}

	local reloadTimeXP = SafeGetUnitWeaponState(unitID, weaponNum, "reloadTimeXP")
	if reloadTimeXP and reloadTimeXP > 0 then
		candidates[#candidates + 1] = reloadTimeXP * GAME_SPEED
	end

	local legacyReloadTime = SafeGetUnitWeaponState(unitID, weaponNum, "reloadTime")
	if legacyReloadTime and legacyReloadTime > 0 then
		candidates[#candidates + 1] = legacyReloadTime * GAME_SPEED
	end

	local weaponDef = weaponDefID and WeaponDefs[weaponDefID]
	if weaponDef then
		local staticReload = weaponDef.reloadTime or weaponDef.reloadtime or weaponDef.reload
		if type(staticReload) == "number" and staticReload > 0 then
			candidates[#candidates + 1] = staticReload * GAME_SPEED
		end
	end

	-- A full reload duration cannot be shorter than the amount of reload still
	-- remaining. This also rejects a value if an older engine exposes a field
	-- with different semantics than current Recoil documentation.
	for i = 1, #candidates do
		local frames = candidates[i]
		if frames >= remainingFrames - 1 then
			return math.max(frames, remainingFrames)
		end
	end

	-- Last-resort fallback. This means a weapon first selected midway through a
	-- reload begins at 0%, but still reaches 100% exactly at reloadFrame. On
	-- current Recoil builds the live duration fields above should be available.
	return math.max(remainingFrames, 1)
end

local function GetCurrentFrameTime()
	local gameFrame = spGetGameFrame and spGetGameFrame() or 0

	-- Interpolate between simulation frames when the engine provides a render
	-- offset. Reload readiness itself remains anchored to reloadFrame.
	if spGetFrameTimeOffset then
		local ok, offset = pcall(spGetFrameTimeOffset)
		if ok and type(offset) == "number" then
			gameFrame = gameFrame + offset
		end
	end

	return gameFrame
end

local function GetWeaponReloadProgress(unitID, weaponNum, weaponDefID, gameFrame)
	local reloadFrame = SafeGetUnitWeaponState(unitID, weaponNum, "reloadFrame")

	if not reloadFrame or reloadFrame <= gameFrame then
		return 1
	end

	local remainingFrames = reloadFrame - gameFrame
	local durationFrames = GetWeaponReloadDurationFrames(
		unitID,
		weaponNum,
		weaponDefID,
		remainingFrames
	)

	if not durationFrames or durationFrames <= 0 then
		return 1
	end

	return Clamp01(1 - (remainingFrames / durationFrames))
end

-------------------------------------------------------------------------------------
-- RmlUi helpers
-------------------------------------------------------------------------------------
local function ColorHex(c)
	local function b(v) return math.floor(Clamp01(v or 0) * 255 + 0.5) end
	return string.format("#%02x%02x%02x%02x", b(c[1]), b(c[2]), b(c[3]), b(c[4] == nil and 1 or c[4]))
end
local CLEAR_HEX = ColorHex(clear)

-- write a top-level model value only when it changed
local function Set(key, value)
	if model and model[key] ~= value then
		model[key] = value
	end
end

-------------------------------------------------------------------------------------
-- weapons shown on the card: { [i] = {weaponNum, weaponDefID} }
-------------------------------------------------------------------------------------
-- Model arrays never shrink while the card is open: RmlUi rows bound to an index
-- that just vanished log "Could not get value from data variable" and an empty
-- "image-color: ;" on the frame a unit or team changes. Spare rows get show=false.
local arrayHigh = { weapons = 0, ammo = 0, perks = 0, mods = 0 }
local function PadRows(name, rows, blank)
	local n = #rows
	for i = 1, n do rows[i].show = true end
	if n > arrayHigh[name] then arrayHigh[name] = n end
	for i = n + 1, arrayHigh[name] do rows[i] = blank() end
	return rows
end
local function BlankWeapon() return { show = false, caption = "", status = "disabled", fill = 0, fill_inner = 100 } end
local function BlankAmmo() return { show = false, name = "", pct = 0 } end

local shownWeapons = {}
local weaponRows = {}       -- model rows, rebuilt per unit
local weaponRowsKey         -- change detection for per-frame updates

local function WeaponRowState(unitID, weaponNum, weaponDefID, gameFrame)
	local status = spGetUnitRulesParam(unitID, weapon_Lookup[weaponNum])
	if status ~= "active" and status ~= "disabled" and status ~= "destroyed" then
		status = "disabled"
	end
	local progress
	if status == "destroyed" then
		-- A destroyed weapon has no tactically meaningful reload state.
		progress = 1
	else
		progress = GetWeaponReloadProgress(unitID, weaponNum, weaponDefID, gameFrame)
	end
	-- 0.5% steps: smooth enough, and ready weapons cause no document updates
	local fill = math.floor(progress * 200 + 0.5) / 2
	return status, fill
end

local function UpdateWeaponRows(unitID, gameFrame)
	local changed = false
	for i = 1, #shownWeapons do
		local w = shownWeapons[i]
		local status, fill = WeaponRowState(unitID, w[1], w[2], gameFrame)
		local row = weaponRows[i]
		if row.status ~= status or row.fill ~= fill then
			row.status = status
			row.fill = fill
			row.fill_inner = fill > 0 and (10000 / fill) or 100
			changed = true
		end
	end
	if changed or weaponRowsKey ~= unitID then
		weaponRowsKey = unitID
		model.weapons = weaponRows
	end
end

local function ToggleWeapon(weaponNum)
	if MCLUI and MCLUI.IsMoveMode() then return end -- H+click moves the card
	if currentUnitId and spGetUnitRulesParam(currentUnitId, weapon_Lookup[weaponNum]) ~= "destroyed" then
		spGiveOrderToUnit(currentUnitId, CMD_WEAPON_TOGGLE, {weaponNum}, {})
		-- weapon status is authoritative on the synced side; Update() will read it
	end
end

-------------------------------------------------------------------------------------
-- Damage display: drawn by LuaUI/rml/mcl_doll.lua, shared with the Unit Deck.
-- <texture id="doll-view"> in unit_card.rml shows it at one texel per pixel.
-------------------------------------------------------------------------------------
local Doll = VFS.Include("LuaUI/rml/mcl_doll.lua", nil, VFS.ZIP)
local doll = {}				-- the picture of the current unit

-------------------------------------------------------------------------------------
-- Target window: the unit locked on to in third-person direct control
-- (gui_shooter_control.lua), as it stands and moves right now, seen from the player's
-- Mech. Drawn like the damage display but every frame, and with the engine's own
-- piece transforms: gl.UnitPiece draws nothing for a unit that is only on radar.
-- cus_gl4.lua keeps the transforms of the locked unit up to date.
-- Tells what sensors can: no health, no weapons.
-------------------------------------------------------------------------------------
local target = {}			-- textures, shader, buffers and the shown unit

local TARGET_VS = [[
#version 430 core
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shader_storage_buffer_object : require
#extension GL_ARB_shading_language_420pack : require
//__DEFINES__
layout (location = 0) in vec3 pos;
layout (location = 1) in vec3 normal;
layout (location = 5) in uvec3 bonesInfo;
layout (location = 6) in uvec4 instData;

//__ENGINEUNIFORMBUFFERDEFS__

#if USEQUATERNIONS == 0
	layout(std140, binding = 0) readonly buffer MatrixBuffer { mat4 mat[]; };
#else
	//__QUATERNIONDEFS__
#endif

uniform vec4 rightAxis;		// world axis pointing right in the picture, w = elmos to clip space
uniform vec4 upAxis;
uniform vec4 viewAxis;		// towards the viewer, w = depth scale
uniform vec4 center;		// model point in the middle of the picture

out float depth;
out vec3 turned;
flat out float piece;

void main() {
	uint bone = bonesInfo.x & 0xFFu;
	vec3 p;
	bool shown;
	#if USEQUATERNIONS == 0
		mat4 toModel = mat[instData.x + bone + 1u];
		mat3 toWorld = mat3(mat[instData.x]);
		shown = toModel[3][3] > 0.0;
		p = toWorld * ((toModel * vec4(pos, 1.0)).xyz - center.xyz);
		turned = toWorld * mat3(toModel) * normal;
	#else
		Transform toModel = GetPieceModelTransform(instData.x, bone);
		Transform toWorld = GetModelWorldTransform(instData.x);
		shown = toModel.trSc.w > 0.0;
		p = RotateByQuaternion(toWorld.quat, ApplyTransform(toModel, pos) - center.xyz);
		turned = RotateByQuaternion(toWorld.quat, RotateByQuaternion(toModel.quat, normal));
	#endif
	piece = float(bone);
	depth = clamp(0.5 - 0.5 * dot(p, viewAxis.xyz) * viewAxis.w, 0.0, 1.0);
	gl_Position = vec4(dot(p, rightAxis.xyz) * rightAxis.w, dot(p, upAxis.xyz) * upAxis.w,
		depth * 0.98 + 0.01, 1.0);
	if (!shown) gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // hidden piece
}
]]
local TARGET_FS = [[
#version 430 core
uniform vec4 viewAxis;
in float depth;
in vec3 turned;
flat in float piece;
out vec4 fragColor;
void main() {
	float facing = abs(dot(normalize(turned + vec3(1e-5)), viewAxis.xyz));
	fragColor = vec4(1.0, 1.0, depth, piece + 0.9 * facing); // as DOLL_GEOM_FS in mcl_doll.lua
}
]]

local function TargetShader()
	if target.shader then return true end
	if not (gl.GetVBO and gl.GetVAO) then return false end
	VFS.Include("modules/graphics/init.lua").Init(gl)
	local LuaShader = gl.LuaShader
	if not LuaShader then return false end
	local quat = Engine.FeatureSupport and Engine.FeatureSupport.transformsInGL4
	local source = TARGET_VS
		:gsub("//__DEFINES__", function() return "#define USEQUATERNIONS " .. (quat and 1 or 0) end)
		:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return LuaShader.GetEngineUniformBufferDefs() end)
		:gsub("//__QUATERNIONDEFS__", function() return quat and LuaShader.GetQuaternionDefs() or "" end)
	local shader = LuaShader({ vertex = source, fragment = TARGET_FS }, "Unit Card target")
	if not shader:Initialize() then return false end
	local vertices, indices = gl.GetVBO(GL.ARRAY_BUFFER, false), gl.GetVBO(GL.ELEMENT_ARRAY_BUFFER, false)
	local instance, vao = gl.GetVBO(GL.ARRAY_BUFFER, true), gl.GetVAO()
	if not (vertices and indices and instance and vao) then
		shader:Finalize()
		return false
	end
	vertices:ModelsVBO()
	indices:ModelsVBO()
	instance:Define(1, {{ id = 6, name = "instData", type = GL.UNSIGNED_INT, size = 4 }})
	vao:AttachVertexBuffer(vertices)
	vao:AttachIndexBuffer(indices)
	vao:AttachInstanceBuffer(instance)
	target.shader, target.instance, target.vao = shader, instance, vao
	target.vertices, target.indices = vertices, indices -- the VAO needs them to stay
	return true
end

local function DrawTargetUnit(scaleX, scaleY)
	local v, c = target.view, target.center
	gl.DepthMask(true)
	gl.Clear(GL.COLOR_BUFFER_BIT, 0, 0, 0, 0)
	gl.Clear(GL.DEPTH_BUFFER_BIT, 1)
	gl.DepthTest(GL.LEQUAL)
	local shader = target.shader
	shader:Activate()
	-- level view from the side of the player's Mech
	shader:SetUniform("rightAxis", v[2], 0, -v[1], scaleX)
	shader:SetUniform("upAxis", 0, 1, 0, scaleY)
	shader:SetUniform("viewAxis", v[1], 0, v[2], 1 / target.reach)
	shader:SetUniform("center", c[1], c[2], c[3], 0)
	target.vao:Submit()
	shader:Deactivate()
	gl.DepthTest(false)
	gl.DepthMask(false)
end

local function DrawTarget()
	local unitID = target.unitID
	if target.failed or not (unitID and target.view and Spring.ValidUnitID(unitID)) then return end
	local el = targetDocument:GetElementById("target-view")
	local width, height = math.floor(el.offset_width + 0.5), math.floor(el.offset_height + 0.5)
	if width < 8 or height < 8 then return end
	if not (Doll.Shaders() and TargetShader() and Doll.SizePicture(target, el, width, height)) then
		Spring.Echo("[Unit Card] no live picture in the target window")
		target.failed = true
		return
	end
	if target.submitted ~= unitID then
		target.submitted = unitID
		target.instance:InstanceDataFromUnitIDs(unitID, 6)
		target.vao:ClearSubmission()
		target.vao:AddUnitsToSubmission(unitID)
	end
	local scale = math.min(width, height) / 2 * Doll.MARGIN / target.reach -- pixels per elmo
	gl.Blending(false)
	gl.Culling(false)
	gl.RenderToTexture(Doll.Geom(target), DrawTargetUnit, scale * 2 / width, scale * 2 / height)
	gl.RenderToTexture(target.tex, Doll.DrawPicture, target, true)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end

local function FreeTarget()
	Doll.FreePicture(target)
	if target.shader then target.shader:Finalize() end
	if target.vao then target.vao:Delete() end
	if target.instance then target.instance:Delete() end
	target = {}
end

local function SetTarget(key, value)
	if targetModel[key] ~= value then targetModel[key] = value end
end

local function ShowTargetPicture(show)
	targetDocument:GetElementById("target-view").style.visibility = show and "visible" or "hidden"
end

local function UpdateTarget()
	if not targetModel then return end
	local shooter = WG.MCLShooterControl
	local unitID, contact, distance
	if shooter and shooter.GetLock then unitID, contact, distance = shooter.GetLock() end
	-- H in direct control shows the empty window, so it can be put in its place
	local placing = shooter ~= nil and shooter.IsConfigMode()
		and (MCLUI.IsMoveMode() or MCLUI.IsDragging())
	SetTarget("visible", unitID ~= nil or placing)
	if not unitID then
		target.unitID, target.submitted = nil, nil
		if placing then
			SetTarget("name", "No Target")
			SetTarget("distance", "-")
			SetTarget("tonnage", "-")
			SetTarget("speed", "-")
			ShowTargetPicture(false)
		end
		return
	end
	if not contact then return end -- off the sensors for a moment: the last readings stay

	local ud = UnitDefs[contact.unitDefID]
	local cp = ud.customParams
	if target.unitID ~= unitID then
		target.unitID = unitID
		if target.tex then ShowTargetPicture(true) end -- the first one shows itself
		local m = ud.model or {}
		if m.minx and m.maxx then
			target.center = { (m.minx + m.maxx) / 2, (m.miny + m.maxy) / 2, (m.minz + m.maxz) / 2 }
			target.reach = math.max(8, m.maxx - m.minx, m.maxy - m.miny, m.maxz - m.minz) / 2
		else
			target.center = { 0, (ud.height or 40) / 2, 0 }
			target.reach = math.max(8, contact.radius)
		end
		SetTarget("name", ud.humanName)
		local tons = tonumber(cp.tonnage)
		SetTarget("tonnage", tons and tons > 0 and (tons .. " t") or "-")
	end

	local mechID = shooter.GetControlledUnitID()
	local mx, _, mz = Spring.GetUnitViewPosition(mechID)
	if mx then
		local dx, dz = mx - contact.x, mz - contact.z
		local length = math.max(1, math.sqrt(dx * dx + dz * dz))
		target.view = { dx / length, dz / length }
	end
	-- steps of 10, so the numbers can be read while they change
	SetTarget("distance", string.format("%d m", math.floor(distance / 10 + 0.5) * 10))
	-- the speeds in the unit files are km/h: 1 elmo/s is 20 of them for mechs, 30 for others
	local kph = contact.speed * GAME_SPEED * (cp.baseclass == "mech" and 20 or 30)
	SetTarget("speed", string.format("%d km/h", math.floor(kph + 0.5)))
end

-------------------------------------------------------------------------------------
-- constrols strobing effect used by the heat warning
-------------------------------------------------------------------------------------
local function HeatPulse()
	phase = phase + 0.2
	if dangerZONE == true then -- LANA! LAAAAAAAAAANA!
		local pulseValue = .5+.5*math.sin(phase)
		local inversePulseValue = .5*math.sin(phase/2)
		Set("warning_color", ColorHex({pulseValue, 0,  0, 1}))
		Set("danger_color", ColorHex({(inversePulseValue)+0.5,(0.5*inversePulseValue)+0.5,0,1}))
		Set("danger_text", "DANGER")
	else
		Set("warning_color", CLEAR_HEX)
		Set("danger_text", "")
	end
end

-------------------------------------------------------------------------------------
-- heat, jump, xp and ammo
-------------------------------------------------------------------------------------
-- Status markers under the name: the same icons, order and rules as the ones over
-- mechs (gui_mcl_healthbar.lua shares them as WG.MCLUnitAuras). XP is not in the
-- strip; a perk lights up the XP button on the damage display instead.
-- premultiplied-alpha copies of bitmaps/icons/*.png (RmlUi blends premultiplied)
-------------------------------------------------------------------------------------
local MARKER_DIR = "/LuaUI/rml/skin/icons/"
local markerRows = {} -- one row per marker type, always the same length
local lastMarkersKey
local lastMarkerFrame
local function UpdateMarkers(unitID)
	local auras = WG.MCLUnitAuras
	if not auras then return end
	local active = unitID and auras.Compute(unitID)
	local keyParts = {}
	local i = 0
	for _, auraType in ipairs(auras.order) do
		if auraType ~= "xp" then
			i = i + 1
			local aura = active and active[auraType]
			local show = (aura and aura.value and aura.value > 0) and true or false
			markerRows[i] = { show = show, src = MARKER_DIR .. auraType .. ".png" }
			keyParts[i] = show and "1" or "0"
		end
	end
	local xp = active and active.xp
	local perk = (xp and xp.value and xp.value > 0) and true or false
	local key = table.concat(keyParts) .. (perk and "P" or "")
	if key ~= lastMarkersKey then
		lastMarkersKey = key
		model.markers = markerRows
		model.perk = perk
	end
end

-------------------------------------------------------------------------------------
local lastAmmoKey
local function UpdateStats(health, maxHealth)
	Doll.UpdateHealth(doll, health / maxHealth)

	local hp = Clamp01(health / maxHealth)
	Set("hp", math.floor(hp * 1000) / 10)
	Set("hp_color", ColorHex({ 0.8 * Clamp01(2 - 2 * hp), 0.8 * Clamp01(2 * hp), 0, 1 })) -- green to red, like the floating bars

	Set("jump", math.floor(Clamp01((spGetUnitRulesParam(currentUnitId, "jump_reload_bar") or 0) / 100) * 1000) / 10)
	Set("xp", math.floor(Clamp01((spGetUnitRulesParam(currentUnitId, "perk_xp") or 0) / 100) * 1000) / 10)

	-- update ammo display when units have ammo (bars run 0-100 like Chili's)
	local rows, keyParts = {}, {}
	if ammoNameCache[currentUnitDefId] then
		for k,v in pairs(ammoNameCache[currentUnitDefId])do
			local value = 0
			if ammoTypes[v] then
				value = tonumber(spGetUnitRulesParam(currentUnitId, ammoTypes[v])) or 0
			else
				Spring.Echo("ammo type:", v, "is new, please edit the table ammoTypes in mcl_gui_unitcard.lua")
			end
			local pct = math.max(0, math.min(100, value))
			rows[k] = { name = v:upper(), pct = pct }
			keyParts[k] = v .. pct
		end
	end
	local key = table.concat(keyParts, ",")
	if key ~= lastAmmoKey then
		lastAmmoKey = key
		model.ammo = PadRows("ammo", rows, BlankAmmo)
	end

	local heat			= spGetUnitRulesParam(currentUnitId, "heat") or 0
	local excessHeat	= spGetUnitRulesParam(currentUnitId, "excess_heat") or 0

	if heat >10 then
		heatColorTable	= { heat/100, (100-heat)/100, 0, 1}
	else
		heatColorTable	= clear
	end

	dangerZONE = excessHeat > 50
	HeatPulse()

	Set("heat_color", ColorHex(heatColorTable))
	Set("heat", math.floor(math.max(0, math.min(100, heat)) * 10) / 10)
	Set("excess_heat", math.floor(math.max(0, math.min(100, excessHeat)) * 10) / 10)
	if heat > 50 then
		Set("screen_color", ColorHex(heatColorTable))
	else
		Set("screen_color", CLEAR_HEX)
	end
end

-------------------------------------------------------------------------------------
-- Initializes unit stats when the selected unit changes
-------------------------------------------------------------------------------------
local function FillCardStats()
	if currentUnitId and spGetUnitDefID(currentUnitId) then
		local health, maxHealth	= spGetUnitHealth(currentUnitId)
		local currentDef		= UnitDefs[currentUnitDefId]
		local weapons			= currentDef.weapons
		local weaponCount		= #weapons
		if currentDef.customParams.sectorangle then
			weaponCount = weaponCount - 1 -- skip special 'Sight' weapon (last)
		end

		Set("name", UnitDefs[currentUnitDefId].humanName)

		shownWeapons, weaponRows = {}, {}
		for weaponNum = 1, math.min(weaponCount, maxWeaponCount) do
			local weaponUnitDef = weapons[weaponNum]
			local weaponDefID = weaponUnitDef.weaponDef
			shownWeapons[weaponNum] = { weaponNum, weaponDefID }
			weaponRows[weaponNum] = {
				caption = WeaponDefs[weaponDefID].description or "",
				status = "", fill = -1, fill_inner = 100,
			}
		end
		PadRows("weapons", weaponRows, BlankWeapon)
		weaponRowsKey = nil
		UpdateWeaponRows(currentUnitId, GetCurrentFrameTime())

		if health and maxHealth and maxHealth > 0 then
			UpdateStats(health, maxHealth)
		end
	end
end

-------------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------------
-- Card scale: the card is 15% x 35% of the screen at scale 1 and every inner
-- size is in % or em of the card's font-size (10dp), so these three set it all.
local CARD_W, CARD_H, CARD_FONT = 15, 35, 10
local cardScale = 1
local nameFont -- Spring font used to measure the unit name (FitName)
local function SetCardScale(s)
	cardScale = math.max(1, s or 1)
	local card = document and document:GetElementById("card")
	if not card then return end
	card.style.width = string.format("%.3f%%", CARD_W * cardScale)
	card.style.height = string.format("%.3f%%", CARD_H * cardScale)
	card.style["font-size"] = string.format("%.2fdp", CARD_FONT * cardScale)
end

-------------------------------------------------------------------------------------
-- Perk window (#232): the XP button slides it out of the side of the card. Its rows
-- are the mech's own perk commands (unit_perks.lua keeps their name, level text and
-- disabled state up to date), and picking one gives that same command.
-- The View Mods button slides out the same drawer with the mech's installed mods, which
-- unit_perks.lua keeps as (hidden) commands on the mech.
-------------------------------------------------------------------------------------
local PERK_W = 30          -- em, same as #perk-window in unit_card.rml
local PERK_SLIDE_TIME = 0.2 -- seconds
local perkCmds = {}        -- [row] = cmdID if it can be bought now, else false
local perksWanted = false  -- open (or opening), with the perks or, if model.drawer_mods, the mods
local perkSlide = 0        -- 0 closed .. 1 fully out
local lastPerksKey, lastModsKey
local modRows = {}
local shownMod             -- cmdID of the mod whose description is shown
local mouseWasDown = false

local function BlankPerk() return { show = false, name = "", level = 0, tip = "", status = "locked", src = "/bitmaps/ui/perks/deadshot.png" } end

local function BlankMod() return { show = false, on = false, name = "", note = "" } end

-- describes one mod at the bottom of the drawer: the one last pointed at, else the first
local function ShowMod(cmdID)
	local shown = modRows[1]
	for _, row in ipairs(modRows) do
		if row.id == cmdID then shown = row end
	end
	shownMod = shown and shown.id
	local rows = {}
	for i, row in ipairs(modRows) do
		rows[i] = { on = row == shown, name = row.name, note = row.note }
	end
	Set("mod_name", shown and shown.name or "")
	Set("mod_tip", shown and shown.tip or "")
	model.mods = PadRows("mods", rows, BlankMod)
end

local function RefreshPerks()
	local descs = currentUnitType == "mech" and currentUnitId and Spring.GetUnitCmdDescs(currentUnitId)
	local mine = descs and Spring.GetUnitTeam(currentUnitId) == Spring.GetMyTeamID() and not Spring.GetSpectatingState()
	local rows, keyParts = {}, {}
	local mods, modKeys = {}, {}
	perkCmds = {}
	for _, desc in ipairs(descs or {}) do
		if desc.action and desc.action:find("^perk") then
			-- names are padded for the order menu, with the level added in brackets
			local text = desc.name:gsub("%s+", " ")
			local trained = text:find("(Trained)", 1, true) ~= nil
			-- the window draws three hexagons: every perk has 3 levels (perk_defs.lua)
			local level = trained and 3 or tonumber(text:match("%((%d+) of")) or 0
			local status = (trained and "trained") or (mine and not desc.disabled and "available") or "locked"
			local i = #rows + 1
			perkCmds[i] = status == "available" and desc.id
			rows[i] = {
				name = text:gsub("%(.-%)", ""):match("^%s*(.-)%s*$"),
				level = level,
				tip = desc.tooltip or "",
				status = status,
				src = "/" .. (desc.texture or "bitmaps/ui/perks/deadshot.png"),
			}
			keyParts[i] = desc.id .. status .. text
		elseif desc.action and desc.action:find("^mod") then
			local tip = (desc.tooltip or ""):match("^[^\n]*") -- the price and conflicts follow on their own lines
			mods[#mods + 1] = {
				id = desc.id,
				name = desc.name:gsub("%s+", " "):match("^%s*(.-)%s*$"),
				note = tip:find("^Pre%-built") and "Built in" or "",
				tip = tip,
			}
			modKeys[#mods] = desc.id
		end
	end
	local xp = spGetUnitRulesParam(currentUnitId or -1, "perk_xp") or 0
	Set("perk_button", #rows > 0)
	Set("perk_title", (model.perk and "Perk point available") or ("Pilot perks  XP " .. math.floor(xp) .. "%"))
	local key = table.concat(keyParts, ",")
	if key ~= lastPerksKey then
		lastPerksKey = key
		model.perks = PadRows("perks", rows, BlankPerk)
	end
	key = currentUnitId and (currentUnitId .. ":" .. table.concat(modKeys, ","))
	if key ~= lastModsKey then
		lastModsKey = key
		modRows = mods
		ShowMod(shownMod)
	end
	return #rows > 0
end

local function ClosePerks(instantly)
	perksWanted = false
	if instantly then
		perkSlide = 0
		Set("perk_open", false)
	end
end

local function TogglePerks(mods)
	if MCLUI.IsMoveMode() then return end -- H+click moves the card
	if perksWanted and model.drawer_mods == mods then
		ClosePerks()
	elseif RefreshPerks() then
		Set("drawer_mods", mods)
		perksWanted = true
	end
end

local function PickPerk(row)
	if MCLUI.IsMoveMode() or not perksWanted then return end
	local cmdID = perkCmds[row]
	if cmdID and currentUnitId then
		spGiveOrderToUnit(currentUnitId, cmdID, {}, {})
		ClosePerks()
	end
end

-- a press on any MCL panel: close unless it is on the window or its button
local function PerkPanelPress(x, y)
	if not perksWanted or MCLUI.IsMoveMode() then return end
	for _, id in ipairs({"perk-slide", "perk-box", "mods-box"}) do
		local el = document:GetElementById(id)
		if el and x >= el.absolute_left and x <= el.absolute_left + el.offset_width
		and y >= el.absolute_top and y <= el.absolute_top + el.offset_height then
			return
		end
	end
	ClosePerks()
end

local function UpdatePerkSlide(dt)
	-- presses that reach the engine were not on a panel, so they are outside
	local _, _, left, middle, right = Spring.GetMouseState()
	local down = left or middle or right
	if down and not mouseWasDown then ClosePerks() end
	mouseWasDown = down

	local target = perksWanted and 1 or 0
	if perkSlide == target then return end
	local step = (dt or 0) / PERK_SLIDE_TIME
	perkSlide = perksWanted and math.min(1, perkSlide + step) or math.max(0, perkSlide - step)
	local slide = document:GetElementById("perk-slide")
	local width = PERK_W * (1 - (1 - perkSlide) ^ 2) -- ease out
	-- left of the card, or right of it when the card sits too close to the left edge
	local dp = (MCLUI.context and MCLUI.context.dp_ratio) or 1
	local toLeft = document:GetElementById("card").absolute_left >= PERK_W * CARD_FONT * cardScale * dp
	slide:SetClass("right", not toLeft)
	slide.style.left = toLeft and "auto" or "100%"
	slide.style.right = toLeft and "100%" or "auto"
	slide.style.width = string.format("%.2fem", width)
	Set("perk_open", perkSlide > 0)
end

function widget:Initialize()
	local tempAmmoTable	= {}
	for unitDefId, unitDef in pairs(UnitDefs)do
		if unitDef.customParams and unitDef.customParams.maxammo then
			tempAmmoTable[unitDefId] =	StringToTable(unitDef.customParams.maxammo)
		end
	end

	for unitDefId,_ in pairs(UnitDefs)do
		local counter = 1
		--not all units may have ammo ratings
		if tempAmmoTable[unitDefId] then
			ammoNameCache[unitDefId] = {}
			for k,v in pairs(tempAmmoTable[unitDefId])do
				ammoNameCache[unitDefId][counter] = k
				counter = counter+1
			end
		end
	end

	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[Unit Card] RmlUi is not available")
		widgetHandler:RemoveWidget()
		return
	end

	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			visible = false,
			name = "No Mech Selected",
			screen_color = CLEAR_HEX,
			warning_color = CLEAR_HEX,
			danger_color = CLEAR_HEX,
			danger_text = "",
			weapons = {},
			hp = 0, hp_color = CLEAR_HEX,
			heat = 0, heat_color = CLEAR_HEX, excess_heat = 0,
			jump = 0, xp = 0,
			ammo = {},
			markers = {}, perk = false,
			perks = {}, perk_button = false, perk_open = false, perk_title = "",
			mods = {}, mod_name = "", mod_tip = "", drawer_mods = false,
			toggle_perks = function() TogglePerks(false) end,
			toggle_mods = function() TogglePerks(true) end,
			show_mod = function(event, index)
				local row = modRows[(tonumber(index) or -1) + 1]
				if row and row.id ~= shownMod then ShowMod(row.id) end
			end,
			pick_perk = function(event, index) PickPerk((tonumber(index) or -1) + 1) end,
			toggle_weapon = function(event, index)
				local row = shownWeapons[(tonumber(index) or -1) + 1]
				if row then ToggleWeapon(row[1]) end
			end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	targetDocument, targetModel = MCLUI.LoadDocument(TARGET_RML_FILE, {
		name = TARGET_MODEL_NAME,
		data = { visible = false, name = "", distance = "", tonnage = "", speed = "" },
	})
	if targetDocument then
		MCLUI.MakeDraggable(targetDocument:GetElementById("target"), savedPositions, "target")
	end

	local card = document:GetElementById("card")
	MCLUI.OnPanelPress("unit_card_perks", PerkPanelPress)
	MCLUI.MakeDraggable(card, savedPositions, "card")
	-- H + corner grips scale the whole card; its normal size is the minimum
	SetCardScale(tonumber(savedPositions.card_scale) or 1)
	MCLUI.MakeResizable(card, {
			tl = document:GetElementById("grip-tl"), tr = document:GetElementById("grip-tr"),
			bl = document:GetElementById("grip-bl"), br = document:GetElementById("grip-br"),
		},
		function() return cardScale end, SetCardScale, savedPositions, "card")
end

local function ShowCard(show)
	Set("visible", show)
end

-- Where the weapon-group buttons go: the strip above the weapon list. Returns
-- left, top, width, height in pixels, or nil while the card is hidden.
-- Used by mcl_gui_shooter_weapon_groups.lua so the buttons move with the card.
local function GroupSlotRect()
	if not (document and model and model.visible) then return nil end
	local slot = document:GetElementById("wg-slot")
	if not slot or slot.offset_width <= 0 then return nil end
	return slot.absolute_left, slot.absolute_top, slot.offset_width, slot.offset_height, cardScale
end
WG.MCLUnitCardGroupSlot = GroupSlotRect

-- The card's place on screen, the same way. The Orders panel (mcl_gui_orders.lua) docks
-- to its bottom edge.
WG.MCLUnitCardRect = function()
	if not (document and model and model.visible) then return nil end
	local card = document:GetElementById("card")
	if not card or card.offset_width <= 0 then return nil end
	return card.absolute_left, card.absolute_top, card.offset_width, card.offset_height, cardScale
end

-- Moves the card up to make room under it, and saves the spot.
WG.MCLUnitCardMoveUp = function(pixels)
	local left, top, width, height = WG.MCLUnitCardRect()
	if not left then return end
	local vsx, vsy = Spring.GetViewGeometry()
	local bottom = top + height
	-- the stylesheet's spot runs a little over the Unit Deck, which starts at 75%
	if not savedPositions.card then bottom = math.min(bottom, 0.75 * vsy) end
	top = math.max(0, math.floor(bottom - pixels - height))
	local style = document:GetElementById("card").style
	style.left = string.format("%dpx", left)
	style.top = string.format("%dpx", top)
	style.right = "auto"
	style.bottom = "auto"
	savedPositions.card = { left / vsx, top / vsy }
end

function widget:Shutdown()
	WG.MCLUnitCardGroupSlot = nil
	WG.MCLUnitCardRect, WG.MCLUnitCardMoveUp = nil, nil
	if nameFont then gl.DeleteFont(nameFont) nameFont = nil end
	if MCLUI then
		MCLUI.OnPanelPress("unit_card_perks", nil)
		MCLUI.CloseDocument(document, model and MODEL_NAME)
		MCLUI.CloseDocument(targetDocument, targetModel and TARGET_MODEL_NAME)
	end
	document, model = nil, nil
	targetDocument, targetModel = nil, nil
	FreeTarget()
	Doll.FreePicture(doll)
	Doll.Free()
end

function widget:GetConfigData()
	return { positions = savedPositions }
end

function widget:SetConfigData(data)
	if type(data) == "table" and type(data.positions) == "table" then
		savedPositions = data.positions
	end
end

function widget:ViewResize()
	if MCLUI then MCLUI.UpdateScale() end
end

-------------------------------------------------------------------------------------
-- update
-------------------------------------------------------------------------------------
-- 2026-12 (Aidan): the unit name always fits the card. Reading the laid-out
-- width back from RmlUi lags behind style changes (sizes jittered), so the
-- text is measured with the same font through Spring's font engine instead:
-- width = GetTextWidth(name) * font px. Recomputed only when the name, the
-- card scale or the screen changes. NAME_EM matches #name in unit_card.rml.
local NAME_EM = 2.2
local NAME_ROOM = 0.85 -- share of the card width the name may use
local nameKey
local function FitName()
	local nameEl = document:GetElementById("name")
	if not nameEl then return end
	local name = tostring(model.name or "")
	local vsx = Spring.GetViewGeometry()
	local dp = (MCLUI.context and MCLUI.context.dp_ratio) or 1
	local key = name .. "|" .. cardScale .. "|" .. vsx .. "|" .. dp
	if key == nameKey then return end
	if not nameFont then
		nameFont = gl.LoadFont("LuaUI/Fonts/bt_oldstyle.ttf", 32, 0, 0)
		if not nameFont then return end
	end
	nameKey = key
	local namePx = NAME_EM * CARD_FONT * cardScale * dp
	local textW = nameFont:GetTextWidth(name) * namePx
	local room = vsx * CARD_W * cardScale / 100 * NAME_ROOM
	local fit = (textW > room and textW > 0) and (room / textW) or 1
	nameEl.style["font-size"] = string.format("%.3fem", NAME_EM * fit)
end

function widget:Update(s)
	if not model then return end
	MCLUI.Poll()
	FitName()
	UpdatePerkSlide(s)
	UpdateTarget()

	local health, maxHealth

	--if we have anything selected
	local currentUnits = spGetSelectedUnits()
	--if we have only 1 unit selected
	--if #currentUnits == 1 then
	--	WG.currentUnitId = currentUnits[1]
	--end
	-- 2026-12 (Aidan): the card only shows a selected unit; nothing selected
	-- empties it. With several selected it keeps the shown unit if it is still
	-- one of them, otherwise shows the first.
	if #currentUnits == 0 then
		WG.currentUnitId = nil
	elseif not (WG.currentUnitId and Spring.IsUnitSelected(WG.currentUnitId)) then
		WG.currentUnitId = currentUnits[1]
	end

	--only once, only on unit change
	if WG.currentUnitId ~= lastUnitId then
		lastUnitId			= WG.currentUnitId
		currentUnitId		= WG.currentUnitId
		currentUnitDefId	= currentUnitId and spGetUnitDefID(currentUnitId)
		local unitDef		= currentUnitDefId and UnitDefs[currentUnitDefId]
		local unitType		= unitDef and unitDef.customParams.baseclass

		if unitType then
			ShowCard(true)
			currentUnitType	= unitType
			Doll.Build(doll, currentUnitId)
			FillCardStats()
			UpdateMarkers(currentUnitId)
			ClosePerks(true)
			RefreshPerks()
			-- a new unit starts at the top of its (scrollable) weapon list
			local list = document and document:GetElementById("weapon-list")
			if list then list.scroll_top = 0 end
		else
			ClosePerks(true)
			ShowCard(false) -- nothing (or no card-type unit) selected
			-- a unit without a baseclass (e.g. a beacon) has no picture or stats to update
			currentUnitId, currentUnitDefId = nil, nil
		end
	-- not a new unit lets update it's stats.
	elseif currentUnitId and spGetUnitDefID(currentUnitId) then
		UpdateWeaponRows(currentUnitId, GetCurrentFrameTime())
		-- markers twice a second, like the floating icons (AURA_INTERVAL 30 frames)
		local frame = spGetGameFrame and spGetGameFrame() or 0
		if not lastMarkerFrame or frame - lastMarkerFrame >= 15 or frame < lastMarkerFrame then
			lastMarkerFrame = frame
			UpdateMarkers(currentUnitId)
			RefreshPerks()
		end
		health, maxHealth	= spGetUnitHealth(currentUnitId)
		if maxHealth and health > 0 then
			UpdateStats(health, maxHealth)
		else
			ShowCard(false)
		end
	end
end

-- the picture is made here because Recoil only allows rendering inside a draw
-- call-in; RmlUi puts it on the card right after DrawScreen
function widget:DrawScreen()
	if document and model and model.visible and currentUnitId then
		Doll.Draw(doll, document:GetElementById("doll-view"))
	end
	if targetDocument and targetModel and targetModel.visible then
		DrawTarget()
	end
end
