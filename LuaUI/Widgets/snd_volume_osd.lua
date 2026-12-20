--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
--
--  file:    	snd_volume_osd.lua
--  brief:   	volume control OSD
-- version: 	1.2
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

function widget:GetInfo()
  return {
    name      = "Volume OSD",
    desc      = "A sound control OSD",
    author    = "Jools",
    date      = "Mar 26, 2013",
    license   = "GNU GPL, v2 or later",
    layer     = 0,
    enabled   = true
  }
end

--------------------------------------------------------------------------------
-- 2026-12 (MCL): drawn with RmlUi (LuaUI/rml/volume_osd.rml) instead of gl.
-- Same keys, timing and fade. It stays visible in tweak mode (Ctrl+F11) so it
-- can be moved: hold Ctrl and drag it. The old tweak-mode drag code is gone.

local RML_FILE   = "LuaUI/rml/volume_osd.rml"
local MODEL_NAME = "mcl_volume_osd"
local MCLUI, document, model
local savedPositions = {}

--------------------------------------------------------------------------------
-- SETTINGS, internal, don't edit
--------------------------------------------------------------------------------
local volume
local vsx,vsy                    			= gl.GetViewSizes()
local altdown
local dt									= -1
--------------------------------------------------------------------------------
-- SETTINGS, configurable
--------------------------------------------------------------------------------
local TEST_SOUND 							= 'IncomingChat' --LUAUI_DIRNAME .. 'Sounds/volume_osd/pop.wav'
local step 									= 2 -- how many steps to change sound volume on one key press
local pluskey								= 270 -- numpad+ (look in uikeys.txt in spring folder for key symbols)
local minuskey								= 269 -- numpad-
local pluskey2								= 61 -- +key (duplicate key for volume+, set to same as primary to disable)
local minuskey2								= 45 -- -key  
local dtime									= 3 --How long time the volume display is drawn, in seconds
local ftime 								= 2.5 --How long time before the volume display starts fading, in seconds
local rectangles 							= 50 -- number of boxes in volume bar
local lastVolume
--------------------------------------------------------------------------------

local function BoxesFor(vol)
	local boxes = {}
	local filled = math.floor(vol / (100 / rectangles))
	for i = 1, rectangles do
		boxes[i] = i <= filled
	end
	return boxes
end

function widget:Initialize()
  volume = Spring.GetConfigInt("snd_volmaster", 60)

  MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
  if not MCLUI then
    Spring.Echo("[Volume OSD] RmlUi is not available")
    widgetHandler:RemoveWidget()
    return
  end
  document, model = MCLUI.LoadDocument(RML_FILE, {
    name = MODEL_NAME,
    data = { volume = volume, visible = false, alpha = 1, boxes = BoxesFor(volume) },
  })
  if not document then
    widgetHandler:RemoveWidget()
    return
  end
  MCLUI.MakeDraggable(document:GetElementById("volume"), savedPositions, "volume")
end

function widget:Shutdown()
  if MCLUI then
    MCLUI.CloseDocument(document, model and MODEL_NAME)
  end
  document, model = nil, nil
end

function widget:ViewResize()
  if MCLUI then MCLUI.UpdateScale() end
end

function widget:KeyPress(key, mods, isRepeat)
	if (key == pluskey or key == pluskey2) and (not mods.alt) and (not mods.shift) then -- KEY = Alt + pluskey
		volume = Spring.GetConfigInt("snd_volmaster", 60)
		volume = volume + step
		
		volume = math.max(volume,0)
		volume = math.min(volume,100)
				
		if not lastVolume then
			lastVolume = Spring.GetConfigInt("snd_volmaster")
		end
		
		Spring.SetConfigInt("snd_volmaster", volume)
		dt = os.clock()
		return true
		
	elseif (key == minuskey or key == minuskey2) and (not mods.alt) and (not mods.shift) then -- KEY = Alt + minuskey
		volume = Spring.GetConfigInt("snd_volmaster", 60)
		volume = volume - step
		
		volume = math.max(volume,0)
		volume = math.min(volume,100)
		
		if not lastVolume then
			lastVolume = Spring.GetConfigInt("snd_volmaster")
		end
		
		Spring.SetConfigInt("snd_volmaster", volume)
		
		dt = os.clock()
		return true
	elseif key == 0x134 then --ALT
		altdown = true
	end
	return false
end

function widget:KeyRelease(key)
	if not altdown and (key == pluskey or key == minuskey or key == pluskey2 or key == minuskey2) then
		if lastVolume and volume ~= lastVolume then
			Spring.PlaySoundFile(TEST_SOUND, 1.0)
			lastVolume = nil
		end
	elseif key == 0x134 then --ALT
		altdown = false
	end
	return false
end

local shownVolume

function widget:Update()
	if not model then return end
	MCLUI.Poll()

	local visible, alpha = false, 1
	if widgetHandler:InTweakMode() then
		visible = true
	else
		local t = os.clock() - dt
		if t < dtime and dt >= 0 then --dtime = 3
			visible = true
			if t >= ftime then --ftime = 2
				alpha = 3*(dtime-t)/dtime
			end
		end
	end

	if model.visible ~= visible then model.visible = visible end
	if visible then
		alpha = math.max(0, math.min(1, alpha))
		if model.alpha ~= alpha then model.alpha = alpha end
		if shownVolume ~= volume then
			shownVolume = volume
			model.volume = volume
			model.boxes = BoxesFor(volume)
		end
	end
end

	-----------------
	-- SAVE/LOAD --
	-----------------

function widget:GetConfigData(data)      -- save
	return { positions = savedPositions }
end

function widget:SetConfigData(data)      -- load
	if type(data) == "table" and type(data.positions) == "table" then
		savedPositions = data.positions
	end
end
