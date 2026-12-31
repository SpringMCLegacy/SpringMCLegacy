--------------------------------------------------------------------------------
-- Map Edge Extension
--
-- UNIFIED TWO-RING CUSTOM-PROJECTION TERRAIN
--
-- Revision: 2026-08-29-r2
--
-- Design:
--
--   PASS 1: Near exterior terrain
--     - First mirrored ring only
--     - 32-elmo grid
--     - Native Recoil projection
--     - Native depth behavior
--     - Preserves the visually stable playable-map edge
--
--   PASS 2: Distant exterior terrain
--     - First ring beyond a safe handoff distance + full second ring
--     - 64-elmo second ring
--     - Fixed far projection used ONLY for distant exterior land
--     - Radial haze centered on the camera focus point
--
-- Native Recoil water and map-border behavior remain enabled and untouched.
--
-- r7 (2026-12-19) DEPTH FIX:
--   Both rings are rasterized with the custom far-plane projection so distant
--   terrain is not clipped, but the depth they WRITE is now the depth the
--   native camera projection would give the same point (gl_FragDepth).
--   Before r7 the exterior wrote custom-projection depth, which reads as
--   NEARER than the true distance. Units, features and dropships drawn
--   afterwards with the native projection then failed the depth test and were
--   hidden behind exterior terrain that was actually behind them (the error
--   is hundreds to thousands of elmos, worst when zoomed in, since the native
--   far plane shrinks while the custom one stays at 100000).
--   The playable-terrain ordering test also used an inverted depth
--   linearization (B/(z - A) instead of B/(ndc + A)); fixed.
--
-- r8 (2026-12-26) EDGES + SKY HAZE:
--   * Every mirrored tile has a lip: one more row of cells all round that dips
--     under its neighbour. It closes the holes along the playable map's edge
--     and between the two rings, whose grids do not match.
--   * Heights are read from the centres of the heightmap's texels. They were
--     read up to half a texel off, so the two sides of the map edge differed.
--   * Hidden surfaces past the native far plane are sorted. Their depth was
--     clamped to 1.0, so whatever was drawn last won and distant hills were cut
--     up by the ones behind them.
--   * Exterior behind playable terrain is hidden by the depth test alone. The
--     old test in the shader threw away whole pixels, which with MSAA left
--     specks of sky along the ridges and the edge of the map.
--   * Distance haze: the exterior fades into the sky drawn behind it (a copy
--     of the screen taken before the exterior), after the FOW tint, so it has
--     the sky's own colour on every map and at every time of day.
--
-- r9 (2026-12-31) SPEED:
--   * Tiles the camera cannot see are no longer drawn.
--   * The grid is twice as coarse (64/128 elmos), a quarter of the vertices.
--
-- Intentionally excluded:
--   - Custom water
--   - Ground pre/post call-ins
--   - SSMF reconstruction
--   - Normal-map lighting
--   - Automatic map-light calibration
--------------------------------------------------------------------------------

function widget:GetInfo()
    return {
        name      = "Map Edge Extension",
        desc      = "Stable two-ring mirrored terrain extension",
        author    = "YourGame",
        date      = "2026",
        license   = "GPLv2 or later",
        layer     = -1000,
        enabled   = true,
    }
end

local SOURCE_VERSION = "2026-12-31-r9"

--------------------------------------------------------------------------------
-- Configuration
--------------------------------------------------------------------------------

local CFG = {

    --------------------------------------------------------------------------
    -- Geometry
    --------------------------------------------------------------------------

    innerGridSize = 64,
    outerGridSize = 128,

    -- The lip around every tile: how far it reaches under its neighbour, and
    -- how far below the ground it ends (elmos).
    lipWidth = 8,
    lipDrop  = 48,

    --------------------------------------------------------------------------
    -- Exterior FOW presentation
    --------------------------------------------------------------------------

    -- Match gui_mcl_fow_r27's Unexplored presentation exactly:
    -- FOG_COLOR = {0.025, 0.030, 0.035}
    -- UNEXPLORED_FOG_ALPHA = 0.86
    --
    -- The mirrored terrain is first rendered normally, then composited toward
    -- this color at the same alpha as Unexplored terrain. This replaces the old
    -- YCbCr brightness adjustment, which could produce map-dependent hue shifts.
    unexploredFogColor = {
        0.025,
        0.030,
        0.035,
    },

    unexploredFogAlpha = 0.86,

    --------------------------------------------------------------------------
    -- Hex overlay
    --------------------------------------------------------------------------

    -- World-space size of one repeated texture tile in elmos.
    -- Larger values create larger visible hex cells.
    hexTileWorldSize = 512,

    -- Overall overlay strength.
    -- 0.00 = invisible
    -- 1.00 = full texture strength
    hexOverlayOpacity = 0.18,

    -- Neutral tint by default.
    hexOverlayTint = {
        1.0,
        1.0,
        1.0,
    },

    --------------------------------------------------------------------------
    -- Playable / exterior terrain depth ordering
    --------------------------------------------------------------------------

    -- Native map-depth values at or above this are treated as clear sky /
    -- no playable terrain at that screen pixel.
    mapDepthClearThreshold = 0.999999,

    -- The exterior's depth is written this many elmos too far, so that the
    -- playable map wins where the two surfaces meet.
    depthOrderBias = 1.0,

    --------------------------------------------------------------------------
    -- Exterior land / water boundary
    --------------------------------------------------------------------------

    -- Small tolerance around the native water plane when separating the
    -- normal dry-terrain pass from the submerged seabed pass.
    waterSplitBias = 0.50,

    -- Exterior-only tint applied over native water so exterior water visually
    -- matches Unexplored FOW. This is separate from terrain FOW alpha because
    -- native water already includes lighting, reflections, and translucency.
    exteriorWaterFogAlpha = 0.58,

    --------------------------------------------------------------------------
    -- Distance haze: the exterior fades into the sky behind it
    --------------------------------------------------------------------------

    -- Distance from the camera focus, as fractions of the smaller map
    -- dimension. Smaller values = thicker, nearer haze.
    focusFogStart = 0.35,
    focusFogEnd   = 1.50,

    -- The haze comes in over this distance from the playable map's edge, so
    -- that the exterior still matches the map where they meet (same units).
    edgeFogRamp   = 0.30,

    -- Whatever the camera does, the exterior is gone before it ends. In map
    -- sizes out from the playable map; the geometry ends at 2.
    outerFogStart = 1.00,
    outerFogEnd   = 1.90,

    -- Looking down there is less air in the way: the haze thins out between
    -- these two (0 = level view, 1 = straight down).
    steepFogStart = 0.45,
    steepFogEnd   = 0.85,

    --------------------------------------------------------------------------
    -- Custom projection
    --------------------------------------------------------------------------

    -- Used ONLY by the distant terrain pass.
    customFarClip = 100000,

    -- Depth convention of the native camera. Recoil switches to
    -- glClipControl(ZERO_TO_ONE) when the GPU supports it ("clip-space
    -- control support: 1" in infolog). nil = auto-detect from Platform.
    clipZeroToOne = nil,

    --------------------------------------------------------------------------
    -- Culling
    --------------------------------------------------------------------------

    cullMargin = 96,
}

--------------------------------------------------------------------------------
-- Map state
--------------------------------------------------------------------------------

local MAP = {
    sizeX = Game.mapSizeX,
    sizeZ = Game.mapSizeZ,

    minSize =
        math.min(
            Game.mapSizeX,
            Game.mapSizeZ
        ),

    maxSize =
        math.max(
            Game.mapSizeX,
            Game.mapSizeZ
        ),
}

--------------------------------------------------------------------------------
-- Renderer state
--------------------------------------------------------------------------------

local STATE = {
    shader = nil,
    uniform = {},

    mapDepthTexture = nil,

    clipZeroToOne = true,

    minHeight = -1000,
    maxHeight = 1000,

    projectionLogged = false,

    -- the screen as it was before the exterior was drawn: the sky
    skyTexture = nil,
    skySizeX = 0,
    skySizeY = 0,

    layers = {
        inner = {
            gridSize = 32,
            sectors = {},
            maxInstances = 8,
            instanceCount = 0,
            instanceVBO = nil,
            vao = nil,
            cellsX = 0,
            cellsZ = 0,
            stepX = 0,
            stepZ = 0,
            vertexCount = 0,
        },

        outer = {
            gridSize = 64,
            sectors = {},
            maxInstances = 16,
            instanceCount = 0,
            instanceVBO = nil,
            vao = nil,
            cellsX = 0,
            cellsZ = 0,
            stepX = 0,
            stepZ = 0,
            vertexCount = 0,
        },
    },
}

--------------------------------------------------------------------------------
-- Environment
--------------------------------------------------------------------------------

local ENV = {
    waterLevel = 0.0,

    fog = {
        r = 0.65,
        g = 0.68,
        b = 0.72,
    },

    fogStart = 10000,
    fogEnd   = 20000,
}

--------------------------------------------------------------------------------
-- Utility
--------------------------------------------------------------------------------

local GL_DEPTH_COMPONENT24 = 0x81A6

local function SafeCall(func, ...)
    if not func then
        return nil
    end

    local result = {
        pcall(
            func,
            ...
        )
    }

    if not result[1] then
        return nil
    end

    table.remove(
        result,
        1
    )

    return unpack(
        result
    )
end

--------------------------------------------------------------------------------
-- Ground range
--------------------------------------------------------------------------------

local function DetectGroundRange()
    if not Spring.GetGroundExtremes then
        return
    end

    local initMinY, maxY, minY =
        Spring.GetGroundExtremes()

    minY = minY or initMinY

    if minY then
        STATE.minHeight = minY
    end

    if maxY then
        STATE.maxHeight = maxY
    end
end

--------------------------------------------------------------------------------
-- Environment update
--------------------------------------------------------------------------------

local function UpdateEnvironment()
    DetectGroundRange()

    if Spring.GetWaterPlaneLevel then
        local level =
            SafeCall(
                Spring.GetWaterPlaneLevel
            )

        if type(level) == "number" then
            ENV.waterLevel = level
        end
    end

    local farRange =
        MAP.maxSize * 2.0

    if gl.GetViewRange then
        local nearValue, farValue =
            gl.GetViewRange()

        if
            farValue
            and farValue > 100
        then
            farRange = farValue
        end
    end

    if gl.GetAtmosphere then
        local r, g, b =
            SafeCall(
                gl.GetAtmosphere,
                "fogColor"
            )

        if r and g and b then
            ENV.fog.r = r
            ENV.fog.g = g
            ENV.fog.b = b
        end

        local fogStart =
            SafeCall(
                gl.GetAtmosphere,
                "fogStart"
            )

        local fogEnd =
            SafeCall(
                gl.GetAtmosphere,
                "fogEnd"
            )

        if
            type(fogStart) == "number"
            and type(fogEnd) == "number"
        then
            ENV.fogStart =
                fogStart * farRange

            ENV.fogEnd =
                fogEnd * farRange
        else
            ENV.fogStart =
                farRange * 0.65

            ENV.fogEnd =
                farRange * 0.95
        end
    else
        ENV.fogStart =
            farRange * 0.65

        ENV.fogEnd =
            farRange * 0.95
    end

    if ENV.fogEnd <= ENV.fogStart then
        ENV.fogEnd =
            ENV.fogStart + 1
    end
end

--------------------------------------------------------------------------------
-- Camera focus
--------------------------------------------------------------------------------

local function GetCameraFocus()
    if Spring.GetCameraState then
        local state =
            Spring.GetCameraState()

        if
            type(state) == "table"
            and type(state.px) == "number"
            and type(state.pz) == "number"
        then
            return state.px, state.pz
        end
    end

    local x, y, z =
        Spring.GetCameraPosition()

    return x or 0, z or 0
end

--------------------------------------------------------------------------------
-- Mirrored sector generation
--------------------------------------------------------------------------------

local function MirrorParity(tile)
    if math.abs(tile) % 2 == 1 then
        return 1
    end

    return 0
end


local function MakeSector(tileX, tileZ)
    return {
        MirrorParity(tileX),
        MirrorParity(tileZ),
        tileX,
        tileZ,
        tileX,
        tileZ,
    }
end


local function BuildSectorLists()
    local inner =
        STATE.layers.inner.sectors

    local outer =
        STATE.layers.outer.sectors

    for tileZ = -1, 1 do
        for tileX = -1, 1 do
            if tileX ~= 0 or tileZ ~= 0 then
                inner[#inner + 1] =
                    MakeSector(
                        tileX,
                        tileZ
                    )
            end
        end
    end

    for tileZ = -2, 2 do
        for tileX = -2, 2 do
            local ring =
                math.max(
                    math.abs(tileX),
                    math.abs(tileZ)
                )

            if ring == 2 then
                outer[#outer + 1] =
                    MakeSector(
                        tileX,
                        tileZ
                    )
            end
        end
    end

    STATE.layers.inner.maxInstances =
        #inner

    STATE.layers.outer.maxInstances =
        #outer

    --Spring.Echo(
        --"[Map Edge Extension] Sectors: inner="
        --.. #inner
        --.. " outer="
        --.. #outer
    --)
end

--------------------------------------------------------------------------------
-- Layer geometry
--------------------------------------------------------------------------------

local function CalculateLayerGeometry(layerName)
    local layer =
        STATE.layers[layerName]

    layer.cellsX =
        math.max(
            1,
            math.ceil(
                MAP.sizeX
                / layer.gridSize
            )
        )

    layer.cellsZ =
        math.max(
            1,
            math.ceil(
                MAP.sizeZ
                / layer.gridSize
            )
        )

    layer.stepX =
        MAP.sizeX
        / layer.cellsX

    layer.stepZ =
        MAP.sizeZ
        / layer.cellsZ

    -- one more row of cells on every side: the lip
    layer.vertexCount =
        (layer.cellsX + 2)
        * (layer.cellsZ + 2)
        * 6

    --Spring.Echo(
        --"[Map Edge Extension] "
        --.. layerName
        --.. " grid "
        --.. layer.cellsX
        --.. " x "
        --.. layer.cellsZ
        --.. ", "
        --.. layer.vertexCount
        --.. " vertices per instance"
    --)
end

--------------------------------------------------------------------------------
-- Vertex shader
--------------------------------------------------------------------------------

local VERTEX_SHADER = [[
#version 330

layout(location = 0) in vec4 mirrorParams;

uniform mat4 viewMatrix;
uniform mat4 projectionMatrix;

uniform sampler2D heightTex;

uniform vec2 mapSize;
uniform vec2 gridStep;
uniform float cellsX;
uniform float lipWidth;
uniform float lipDrop;

uniform float waterLevel;
uniform float waterFogPass;

out DataVS
{
    vec2 uv;
    vec3 worldPos;
    float outsideDistance;
    float sourceTerrainHeight;
    float viewDepth;
};


float OutsideDistance(vec2 p)
{
    float dx =
        max(
            max(
                -p.x,
                p.x - mapSize.x
            ),
            0.0
        );

    float dz =
        max(
            max(
                -p.y,
                p.y - mapSize.y
            ),
            0.0
        );

    return
        length(
            vec2(
                dx,
                dz
            )
        );
}


// The heightmap has one texel per corner of the map's 8-elmo squares, so the
// map's edge lies on the centre of its first and last texel.
float GroundHeight(vec2 xz)
{
    vec2 texels =
        vec2(
            textureSize(
                heightTex,
                0
            )
        );

    return
        textureLod(
            heightTex,
            (xz / mapSize * (texels - 1.0) + 0.5) / texels,
            0.0
        ).x;
}

void main()
{
    int vertexID =
        gl_VertexID;

    int cellID =
        vertexID / 6;

    int cornerID =
        vertexID
        - cellID * 6;

    int gridCellsX =
        int(
            cellsX
        )
        + 2;

    int cellX =
        cellID
        % gridCellsX;

    int cellZ =
        cellID
        / gridCellsX;

    vec2 corner =
        vec2(0.0);

    if (cornerID == 0)
    {
        corner = vec2(0.0, 0.0);
    }
    else if (cornerID == 1)
    {
        corner = vec2(0.0, 1.0);
    }
    else if (cornerID == 2)
    {
        corner = vec2(1.0, 0.0);
    }
    else if (cornerID == 3)
    {
        corner = vec2(1.0, 0.0);
    }
    else if (cornerID == 4)
    {
        corner = vec2(0.0, 1.0);
    }
    else
    {
        corner = vec2(1.0, 1.0);
    }

    // The first and last row of cells are the lip; the ground starts at row 1.
    vec2 gridXZ =
        (
            vec2(
                float(cellX),
                float(cellZ)
            )
            + corner
            - 1.0
        )
        * gridStep;

    vec2 sourceXZ =
        clamp(
            gridXZ,
            vec2(0.0),
            mapSize
        );

    // -1, 0 or 1 per axis: which way this vertex reaches past its tile
    vec2 lip =
        sign(gridXZ - sourceXZ)
        * step(0.5 * gridStep, abs(gridXZ - sourceXZ));

    float height =
        GroundHeight(
            sourceXZ
        );

    float sampledTerrainHeight =
        height;

    // Mirrored ground is the same on both sides of a seam, so the neighbour's
    // height under the lip is this tile's own, as far inside.
    if (lip != vec2(0.0))
    {
        height =
            min(
                height,
                GroundHeight(
                    sourceXZ - lip * lipWidth
                )
            )
            - lipDrop;
    }

    uv =
        sourceXZ
        / mapSize;

    // the flat water tint is see-through: no lip, or it would be laid on twice
    if (waterFogPass < 0.5)
    {
        sourceXZ +=
            lip
            * lipWidth;
    }

    if (waterFogPass > 0.5)
    {
        height = waterLevel;
    }

    vec2 mirroredXZ =
        mix(
            sourceXZ,
            mapSize - sourceXZ,
            mirrorParams.xy
        );

    mirroredXZ +=
        mirrorParams.zw
        * mapSize;

    float outside =
        OutsideDistance(
            mirroredXZ
        );

    vec4 world =
        vec4(
            mirroredXZ.x,
            height,
            mirroredXZ.y,
            1.0
        );

    worldPos =
        world.xyz;

    outsideDistance =
        outside;

    sourceTerrainHeight =
        sampledTerrainHeight;

    vec4 viewPos =
        viewMatrix
        * world;

    // Linear distance along the camera axis. Interpolates exactly (it is
    // linear in view space) and is used to write native-projection depth.
    viewDepth =
        -viewPos.z;

    gl_Position =
        projectionMatrix
        * viewPos;
}
]]

--------------------------------------------------------------------------------
-- Fragment shader
--------------------------------------------------------------------------------

local FRAGMENT_SHADER = [[
#version 330

uniform sampler2D colorTex;
uniform sampler2D hexTex;
uniform sampler2D mapDepthTex;
uniform sampler2D skyTex;

uniform vec2 mapSize;
uniform vec2 viewportSize;

uniform float useMapDepthMask;
uniform float mapDepthClearThreshold;
uniform float depthOrderBias;

uniform float nativeProjectionA;
uniform float nativeProjectionB;
uniform float clipZeroToOne;

uniform vec3 unexploredFogColor;
uniform float unexploredFogAlpha;

uniform float waterLevel;
uniform float waterSplitBias;
uniform float underwaterPass;
uniform float waterFogPass;
uniform float exteriorWaterFogAlpha;

uniform float hexTileWorldSize;
uniform float hexOverlayOpacity;
uniform vec3 hexOverlayTint;

uniform vec2 focusPosition;

uniform vec3 distanceFogColor;

uniform float focusFogStart;
uniform float focusFogEnd;
uniform float edgeFogRamp;
uniform vec2 outerFogRange;
uniform vec2 steepFogRange;
uniform vec3 cameraPosition;
uniform float dropFaded;
uniform float lipWidth;

in DataVS
{
    vec2 uv;
    vec3 worldPos;
    float outsideDistance;
    float sourceTerrainHeight;
    float viewDepth;
};

out vec4 fragColor;


// Native depth is used up to this share of the native far plane.
const float NATIVE_DEPTH_SHARE = 0.95;

float NativeDepth(float d)
{
    float ndc =
        -nativeProjectionA
        + nativeProjectionB
        / d;

    return
        (clipZeroToOne > 0.5)
        ? ndc
        : (ndc * 0.5 + 0.5);
}

bool IsSky(vec2 screenUV)
{
    return
        useMapDepthMask < 0.5
        || texture(mapDepthTex, screenUV).r >= mapDepthClearThreshold;
}

// What the exterior fades into: the sky in this very pixel. Where playable
// terrain is there instead, a pixel next to it (the outline of a hill), or
// else the map's fog colour.
vec3 SkyColor()
{
    vec2 pixel =
        1.0
        / max(
            viewportSize,
            vec2(1.0)
        );

    vec2 screenUV =
        gl_FragCoord.xy
        * pixel;

    if (IsSky(screenUV))
        return texture(skyTex, screenUV).rgb;

    vec2 side =
        vec2(2.0, 0.0);

    if (IsSky(screenUV + side.yx * pixel))
        return texture(skyTex, screenUV + side.yx * pixel).rgb;
    if (IsSky(screenUV + side.xy * pixel))
        return texture(skyTex, screenUV + side.xy * pixel).rgb;
    if (IsSky(screenUV - side.xy * pixel))
        return texture(skyTex, screenUV - side.xy * pixel).rgb;

    return distanceFogColor;
}

// 0 = clear, 1 = nothing left but sky
float DistanceHaze()
{
    float haze =
        smoothstep(
            focusFogStart,
            focusFogEnd,
            distance(
                focusPosition,
                worldPos.xz
            )
        );

    haze *=
        smoothstep(
            0.0,
            edgeFogRamp,
            outsideDistance
        );

    haze *=
        1.0
        - smoothstep(
            steepFogRange.x,
            steepFogRange.y,
            normalize(cameraPosition - worldPos).y
        );

    vec2 tilesOut =
        max(
            -worldPos.xz,
            worldPos.xz - mapSize
        )
        / mapSize;

    return
        max(
            haze,
            smoothstep(
                outerFogRange.x,
                outerFogRange.y,
                max(tilesOut.x, tilesOut.y)
            )
        );
}

void main()
{
    // Write the depth the NATIVE camera projection would produce for this
    // point, so units/features/dropships drawn later with the native
    // projection depth-test correctly against the exterior terrain.
    // ndc = -A + B / d for the native projection's A (m[10]) and B (m[14]).
    // Past the native far plane that depth would be more than 1, so the last
    // stretch before 1.0 is shared out over everything farther away: still in
    // the right order, and still behind all that the engine draws.
    float safeViewDepth =
        max(
            viewDepth + depthOrderBias,
            0.001
        );

    float nativeFar =
        nativeProjectionB
        / (nativeProjectionA + 1.0);

    float splitDepth =
        nativeFar
        * NATIVE_DEPTH_SHARE;

    float windowDepth;

    if (safeViewDepth <= splitDepth)
    {
        windowDepth =
            NativeDepth(
                safeViewDepth
            );
    }
    else
    {
        windowDepth =
            mix(
                1.0,
                NativeDepth(splitDepth),
                splitDepth / safeViewDepth
            );
    }

    gl_FragDepth =
        clamp(
            gl_DepthRange.near
            + gl_DepthRange.diff
            * windowDepth,
            0.0,
            1.0
        );

    // The extension is exterior-only. Even if a mirrored/custom-projection
    // triangle ever overlaps the playable rectangle in screen/depth space,
    // it is never allowed to shade pixels whose world X/Z lie inside it.
    // Only the lip reaches in, below the ground.
    float reachIn =
        (waterFogPass > 0.5)
        ? 0.0
        : (lipWidth + 0.5);

    bool insidePlayable =
        all(greaterThanEqual(worldPos.xz, vec2(reachIn)))
        && all(lessThanEqual(worldPos.xz, mapSize - reachIn));

    if (insidePlayable)
    {
        discard;
    }

    // Exterior water FOW tint pass.
    //
    // The vertex shader flattens this pass to the native water plane, while
    // sourceTerrainHeight preserves the mirrored terrain's original height.
    // Only mirrored cells that are actually underwater contribute.
    if (waterFogPass > 0.5)
    {
        if (sourceTerrainHeight > waterLevel + waterSplitBias)
        {
            discard;
        }

        // The water itself is already drawn, so the haze goes on with the tint.
        float waterHaze =
            DistanceHaze();

        float tintAlpha =
            clamp(
                exteriorWaterFogAlpha,
                0.0,
                1.0
            )
            * (1.0 - waterHaze);

        float alpha =
            tintAlpha
            + waterHaze;

        fragColor =
            vec4(
                (
                    unexploredFogColor * tintAlpha
                    + SkyColor() * waterHaze
                )
                / max(alpha, 0.0001),
                alpha
            );

        return;
    }

    // Dry terrain and submerged seabed are rendered as separate passes.
    //
    // The dry pass writes depth normally. The submerged pass is submitted
    // again with depth writes disabled on the Lua side, allowing native
    // translucent Recoil water to remain visible over the mirrored seabed.
    if (underwaterPass > 0.5)
    {
        if (worldPos.y > waterLevel + waterSplitBias)
        {
            discard;
        }
    }
    else
    {
        if (worldPos.y <= waterLevel + waterSplitBias)
        {
            discard;
        }
    }

    vec2 textureDimensions =
        vec2(
            textureSize(
                colorTex,
                0
            )
        );

    vec2 halfTexel =
        0.5
        / max(
            textureDimensions,
            vec2(1.0)
        );

    vec2 sampleUV =
        clamp(
            uv,
            halfTexel,
            vec2(1.0) - halfTexel
        );

    vec3 color =
        texture(
            colorTex,
            sampleUV
        ).rgb;

    // Apply the same compositing used by gui_mcl_fow_r27 for Unexplored
    // terrain. The distance haze goes on after it, or the exterior would stay
    // near black right up to a bright sky.
    color =
        mix(
            color,
            unexploredFogColor,
            clamp(
                unexploredFogAlpha,
                0.0,
                1.0
            )
        );

    // World-space tiled overlay. Because UVs come from world X/Z rather than
    // mirrored source UVs, the pattern remains continuous across both rings.
    vec2 hexUV =
        worldPos.xz
        / max(
            hexTileWorldSize,
            1.0
        );

    vec4 hexSample =
        texture(
            hexTex,
            hexUV
        );

    float hexBlend =
        clamp(
            hexSample.a
            * hexOverlayOpacity,
            0.0,
            1.0
        );

    vec3 hexColor =
        hexSample.rgb
        * hexOverlayTint;

    color =
        mix(
            color,
            hexColor,
            hexBlend
        );

    float haze =
        DistanceHaze();

    // Nothing left of it: leave the sky and its depth alone, so that the Fog
    // widget treats these pixels as the sky they show. (Not on maps with
    // water, where the water plane below would come through.)
    if (haze > 0.995 && dropFaded > 0.5)
    {
        discard;
    }

    color =
        mix(
            color,
            SkyColor(),
            haze
        );

    fragColor =
        vec4(
            color,
            1.0
        );
}
]]

--------------------------------------------------------------------------------
-- Shader setup
--------------------------------------------------------------------------------

local REQUIRED_UNIFORMS = {
    "viewMatrix",
    "projectionMatrix",

    "mapSize",
    "gridStep",
    "cellsX",

    "viewportSize",
    "useMapDepthMask",
    "mapDepthClearThreshold",
    "depthOrderBias",

    "nativeProjectionA",
    "nativeProjectionB",
    "clipZeroToOne",

    "unexploredFogColor",
    "unexploredFogAlpha",

    "waterLevel",
    "waterSplitBias",
    "underwaterPass",
    "waterFogPass",
    "exteriorWaterFogAlpha",

    "hexTileWorldSize",
    "hexOverlayOpacity",
    "hexOverlayTint",

    "focusPosition",

    "distanceFogColor",

    "focusFogStart",
    "focusFogEnd",
    "edgeFogRamp",
    "outerFogRange",
    "steepFogRange",
    "cameraPosition",
    "dropFaded",
    "lipWidth",
    "lipDrop",

}


local function InitShader()
    STATE.shader =
        gl.CreateShader({
            vertex = VERTEX_SHADER,
            fragment = FRAGMENT_SHADER,

            uniformInt = {
                heightTex   = 0,
                colorTex    = 1,
                hexTex      = 2,
                mapDepthTex = 3,
                skyTex      = 4,
            },
        })

    if not STATE.shader then
        Spring.Echo(
            "[Map Edge Extension] ERROR: shader compilation failed"
        )

        if gl.GetShaderLog then
            local log =
                gl.GetShaderLog()

            if log then
                Spring.Echo(log)
            end
        end

        return false
    end

    for i = 1, #REQUIRED_UNIFORMS do
        local name =
            REQUIRED_UNIFORMS[i]

        local location =
            gl.GetUniformLocation(
                STATE.shader,
                name
            )

        if
            type(location) ~= "number"
            or location < 0
        then
            Spring.Echo(
                "[Map Edge Extension] ERROR: missing uniform "
                .. name
                .. " | revision "
                .. SOURCE_VERSION
            )

            return false
        end

        STATE.uniform[name] =
            location
    end

    --Spring.Echo(
        --"[Map Edge Extension] Shader and uniforms validated | revision "
        --.. SOURCE_VERSION
    --)

    return true
end

--------------------------------------------------------------------------------
-- Layer VBO / VAO
--------------------------------------------------------------------------------

local function BuildLayerVAO(layerName)
    local layer =
        STATE.layers[layerName]

    layer.instanceVBO =
        gl.GetVBO(
            GL.ARRAY_BUFFER,
            true
        )

    if not layer.instanceVBO then
        Spring.Echo(
            "[Map Edge Extension] ERROR: "
            .. layerName
            .. " instance VBO creation failed"
        )

        return false
    end

    layer.instanceVBO:Define(
        layer.maxInstances,
        {
            {
                id   = 0,
                name = "mirrorParams",
                size = 4,
            },
        }
    )

    local emptyData = {}

    for i = 1, layer.maxInstances do
        local base =
            (i - 1) * 4

        emptyData[base + 1] = 0
        emptyData[base + 2] = 0
        emptyData[base + 3] = 0
        emptyData[base + 4] = 0
    end

    layer.instanceVBO:Upload(
        emptyData
    )

    layer.vao =
        gl.GetVAO()

    if not layer.vao then
        Spring.Echo(
            "[Map Edge Extension] ERROR: "
            .. layerName
            .. " VAO creation failed"
        )

        return false
    end

    layer.vao:AttachInstanceBuffer(
        layer.instanceVBO
    )

    return true
end

--------------------------------------------------------------------------------
-- Which tiles the camera can see
--------------------------------------------------------------------------------

-- The left, right, bottom and top planes of the view and the one through the
-- camera, from the native matrices (column-major). There is no far plane: the
-- exterior is drawn with its own, much further one.
local function GetViewPlanes()
    local v = { gl.GetMatrixData("view") }
    local p = { gl.GetMatrixData("projection") }

    if #v ~= 16 or #p ~= 16 then
        return nil
    end

    local rows = {}
    for r = 1, 4 do
        rows[r] = {}
        for c = 1, 4 do
            local sum = 0
            for k = 1, 4 do
                sum = sum + p[(k - 1) * 4 + r] * v[(c - 1) * 4 + k]
            end
            rows[r][c] = sum
        end
    end

    local x, y, w = rows[1], rows[2], rows[4]
    local planes = { w, {}, {}, {}, {} }
    for c = 1, 4 do
        planes[2][c] = w[c] + x[c]
        planes[3][c] = w[c] - x[c]
        planes[4][c] = w[c] + y[c]
        planes[5][c] = w[c] - y[c]
    end
    return planes
end


-- A tile is left out only when its whole box is on the wrong side of a plane.
local function TileInView(planes, sector)
    local margin = CFG.cullMargin
    local x1 = sector[3] * MAP.sizeX - margin
    local x2 = (sector[3] + 1) * MAP.sizeX + margin
    local z1 = sector[4] * MAP.sizeZ - margin
    local z2 = (sector[4] + 1) * MAP.sizeZ + margin
    local y1 = math.min(STATE.minHeight, ENV.waterLevel) - CFG.lipDrop - margin
    local y2 = math.max(STATE.maxHeight, ENV.waterLevel) + margin

    for i = 1, #planes do
        local p = planes[i]
        -- the corner furthest along the plane's normal
        local d =
            p[1] * (p[1] > 0 and x2 or x1)
            + p[2] * (p[2] > 0 and y2 or y1)
            + p[3] * (p[3] > 0 and z2 or z1)
            + p[4]
        if d < 0 then
            return false
        end
    end
    return true
end


local function UpdateLayerInstances(layerName, planes)
    local layer =
        STATE.layers[layerName]

    local data = {}
    local count = 0
    local seen = 0 -- one bit per tile

    for i = 1, #layer.sectors do
        local sector =
            layer.sectors[i]

        if not planes or TileInView(planes, sector) then
            local base = count * 4
            data[base + 1] = sector[1]
            data[base + 2] = sector[2]
            data[base + 3] = sector[3]
            data[base + 4] = sector[4]
            count = count + 1
            seen = seen + 2 ^ i
        end
    end

    if count > 0 and seen ~= layer.seen then
        layer.instanceVBO:Upload(
            data
        )
        layer.seen = seen
    end

    layer.instanceCount =
        count
end

--------------------------------------------------------------------------------
-- The sky the exterior fades into
--------------------------------------------------------------------------------

local function DeleteSkyTexture()
    if STATE.skyTexture then
        gl.DeleteTexture(
            STATE.skyTexture
        )

        STATE.skyTexture = nil
    end

    if STATE.mapDepthTexture then
        gl.DeleteTexture(
            STATE.mapDepthTexture
        )

        STATE.mapDepthTexture = nil
    end
end

-- The engine draws the sky before DrawWorldPreUnit, so at this point the
-- screen holds the playable map and, everywhere else, the sky. The depth tells
-- the two apart (still clear where there is sky).
local function CopySky()
    local sizeX, sizeY, posX, posY =
        Spring.GetViewGeometry()

    if
        STATE.skySizeX ~= sizeX
        or STATE.skySizeY ~= sizeY
    then
        DeleteSkyTexture()
    end

    if not STATE.skyTexture then
        STATE.skyTexture =
            gl.CreateTexture(
                sizeX,
                sizeY,
                {
                    min_filter = GL.NEAREST,
                    mag_filter = GL.NEAREST,
                    wrap_s     = GL.CLAMP_TO_EDGE,
                    wrap_t     = GL.CLAMP_TO_EDGE,
                }
            )

        STATE.mapDepthTexture =
            gl.CreateTexture(
                sizeX,
                sizeY,
                {
                    format     = GL_DEPTH_COMPONENT24,
                    min_filter = GL.NEAREST,
                    mag_filter = GL.NEAREST,
                    wrap_s     = GL.CLAMP_TO_EDGE,
                    wrap_t     = GL.CLAMP_TO_EDGE,
                }
            )

        STATE.skySizeX = sizeX
        STATE.skySizeY = sizeY
    end

    if not STATE.skyTexture then
        return false
    end

    gl.CopyToTexture(
        STATE.skyTexture,
        0,
        0,
        posX,
        posY,
        sizeX,
        sizeY
    )

    if STATE.mapDepthTexture then
        gl.CopyToTexture(
            STATE.mapDepthTexture,
            0,
            0,
            posX,
            posY,
            sizeX,
            sizeY
        )
    end

    return true
end

-- Anything under water? If not, two of the three passes have nothing to draw.
local function HasWater()
    return
        STATE.minHeight
        <= ENV.waterLevel + CFG.waterSplitBias
end

--------------------------------------------------------------------------------
-- Texture binding
--------------------------------------------------------------------------------

local function BindTextures()
    gl.Texture(
        0,
        "$heightmap"
    )

    gl.Texture(
        1,
        "$minimap"
    )

    gl.Texture(
        2,
        "bitmaps/maphex.png"
    )

    if STATE.mapDepthTexture then
        gl.Texture(
            3,
            STATE.mapDepthTexture
        )
    end

    gl.Texture(
        4,
        STATE.skyTexture
    )
end


local function UnbindTextures()
    gl.Texture(0, false)
    gl.Texture(1, false)
    gl.Texture(2, false)
    gl.Texture(3, false)
    gl.Texture(4, false)
end

--------------------------------------------------------------------------------
-- Extended projection for distant terrain only
--------------------------------------------------------------------------------

local function BuildExtendedProjection(engineProjection)
    if
        type(engineProjection) ~= "table"
        or #engineProjection ~= 16
    then
        return nil
    end

    local A =
        engineProjection[11]

    local B =
        engineProjection[15]

    if
        type(A) ~= "number"
        or type(B) ~= "number"
    then
        return nil
    end

    local nearDenominator =
        A - 1.0

    local farDenominator =
        A + 1.0

    if math.abs(nearDenominator) < 0.000001 then
        return nil
    end

    local nearClip =
        B / nearDenominator

    local engineFarClip =
        nil

    if math.abs(farDenominator) >= 0.000001 then
        engineFarClip =
            B / farDenominator
    end

    if
        type(nearClip) ~= "number"
        or nearClip <= 0
    then
        return nil
    end

    local farClip =
        math.max(
            CFG.customFarClip,
            nearClip + 1000
        )

    local customA =
        -(farClip + nearClip)
        / (farClip - nearClip)

    local customB =
        -(2.0 * farClip * nearClip)
        / (farClip - nearClip)

    local result = {}

    for i = 1, 16 do
        result[i] =
            engineProjection[i]
    end

    result[11] =
        customA

    result[15] =
        customB

    if not STATE.projectionLogged then
        STATE.projectionLogged =
            true

        --Spring.Echo(
            --string.format(
                --"[Map Edge Extension] Distant projection: near=%.3f engineFar=%s customFar=%.1f",
                --nearClip,
                --engineFarClip and string.format("%.1f", engineFarClip) or "unknown",
                --farClip
            --)
        --)
    end

    return result
end

--------------------------------------------------------------------------------
-- Shared draw uniforms
--------------------------------------------------------------------------------

local function GetNativeDepthOrderingState()
    local cameraX,
          cameraY,
          cameraZ =
        Spring.GetCameraPosition()

    if not cameraX then
        return nil
    end

    local cameraState =
        Spring.GetCameraState
        and Spring.GetCameraState()
        or nil

    local forwardX,
          forwardY,
          forwardZ

    if cameraState
        and cameraState.dx
        and cameraState.dy
        and cameraState.dz
    then
        forwardX = cameraState.dx
        forwardY = cameraState.dy
        forwardZ = cameraState.dz
    else
        local viewMatrix = {
            gl.GetMatrixData(
                "view"
            )
        }

        if #viewMatrix ~= 16 then
            return nil
        end

        forwardX = -viewMatrix[3]
        forwardY = -viewMatrix[7]
        forwardZ = -viewMatrix[11]
    end

    local forwardLength =
        math.sqrt(
            forwardX * forwardX
            + forwardY * forwardY
            + forwardZ * forwardZ
        )

    if forwardLength <= 0.000001 then
        return nil
    end

    forwardX = forwardX / forwardLength
    forwardY = forwardY / forwardLength
    forwardZ = forwardZ / forwardLength

    local projection = {
        gl.GetMatrixData(
            "projection"
        )
    }

    if #projection ~= 16 then
        return nil
    end

    return cameraX,
           cameraY,
           cameraZ,
           forwardX,
           forwardY,
           forwardZ,
           projection[11],
           projection[15]
end


local function UploadSharedUniforms(focusX, focusZ)
    local U =
        STATE.uniform

    local viewX,
          viewY =
        gl.GetViewSizes()

    gl.Uniform(
        U.viewportSize,
        viewX,
        viewY
    )

    gl.Uniform(
        U.mapDepthClearThreshold,
        CFG.mapDepthClearThreshold
    )

    gl.Uniform(
        U.depthOrderBias,
        CFG.depthOrderBias
    )

    -- Native projection depth terms (always needed: the shader writes
    -- native-projection depth for every exterior fragment).
    local projection = {
        gl.GetMatrixData(
            "projection"
        )
    }

    local projectionA =
        projection[11] or -1.0

    local projectionB =
        projection[15] or -1.0

    gl.Uniform(
        U.nativeProjectionA,
        projectionA
    )

    gl.Uniform(
        U.nativeProjectionB,
        projectionB
    )

    gl.Uniform(
        U.clipZeroToOne,
        STATE.clipZeroToOne and 1.0 or 0.0
    )

    gl.Uniform(
        U.useMapDepthMask,
        STATE.mapDepthTexture and 1.0 or 0.0
    )

    gl.Uniform(
        U.mapSize,
        MAP.sizeX,
        MAP.sizeZ
    )

    gl.Uniform(
        U.unexploredFogColor,
        CFG.unexploredFogColor[1],
        CFG.unexploredFogColor[2],
        CFG.unexploredFogColor[3]
    )

    gl.Uniform(
        U.unexploredFogAlpha,
        CFG.unexploredFogAlpha
    )

    gl.Uniform(
        U.waterLevel,
        ENV.waterLevel
    )

    gl.Uniform(
        U.waterSplitBias,
        CFG.waterSplitBias
    )

    gl.Uniform(
        U.exteriorWaterFogAlpha,
        CFG.exteriorWaterFogAlpha
    )

    gl.Uniform(
        U.hexTileWorldSize,
        CFG.hexTileWorldSize
    )

    gl.Uniform(
        U.hexOverlayOpacity,
        CFG.hexOverlayOpacity
    )

    gl.Uniform(
        U.hexOverlayTint,
        CFG.hexOverlayTint[1],
        CFG.hexOverlayTint[2],
        CFG.hexOverlayTint[3]
    )

    gl.Uniform(
        U.focusPosition,
        focusX,
        focusZ
    )

    gl.Uniform(
        U.distanceFogColor,
        ENV.fog.r,
        ENV.fog.g,
        ENV.fog.b
    )

    gl.Uniform(
        U.focusFogStart,
        CFG.focusFogStart * MAP.minSize
    )

    gl.Uniform(
        U.focusFogEnd,
        CFG.focusFogEnd * MAP.minSize
    )

    gl.Uniform(
        U.edgeFogRamp,
        CFG.edgeFogRamp * MAP.minSize
    )

    gl.Uniform(
        U.outerFogRange,
        CFG.outerFogStart,
        CFG.outerFogEnd
    )

    gl.Uniform(
        U.steepFogRange,
        CFG.steepFogStart,
        CFG.steepFogEnd
    )

    local cameraX, cameraY, cameraZ =
        Spring.GetCameraPosition()

    gl.Uniform(
        U.cameraPosition,
        cameraX,
        cameraY,
        cameraZ
    )

    gl.Uniform(
        U.dropFaded,
        HasWater() and 0.0 or 1.0
    )

    gl.Uniform(
        U.lipWidth,
        CFG.lipWidth
    )

    gl.Uniform(
        U.lipDrop,
        CFG.lipDrop
    )

end

--------------------------------------------------------------------------------
-- Draw one layer
--------------------------------------------------------------------------------

local function DrawLayer(layerName)
    local layer =
        STATE.layers[layerName]

    if
        not layer.vao
        or layer.instanceCount <= 0
    then
        return
    end

    local U =
        STATE.uniform

    gl.Uniform(
        U.gridStep,
        layer.stepX,
        layer.stepZ
    )

    gl.Uniform(
        U.cellsX,
        layer.cellsX
    )

    layer.vao:DrawArrays(
        GL.TRIANGLES,
        layer.vertexCount,
        0,
        layer.instanceCount,
        0
    )
end

--------------------------------------------------------------------------------
-- Complete draw
--------------------------------------------------------------------------------

local function DrawExtension()
    local view = {
        gl.GetMatrixData(
            "view"
        )
    }

    local engineProjection = {
        gl.GetMatrixData(
            "projection"
        )
    }

    if
        #view ~= 16
        or #engineProjection ~= 16
    then
        return
    end

    local extendedProjection =
        BuildExtendedProjection(
            engineProjection
        )

    if not extendedProjection then
        return
    end

    local focusX, focusZ =
        GetCameraFocus()

    local U =
        STATE.uniform

    BindTextures()

    gl.UseShader(
        STATE.shader
    )

    gl.UniformMatrix(
        U.viewMatrix,
        unpack(view)
    )

    gl.UniformMatrix(
        U.projectionMatrix,
        unpack(extendedProjection)
    )

    UploadSharedUniforms(
        focusX,
        focusZ
    )

    -- Pass 1: dry exterior terrain, with depth.
    gl.Uniform(
        U.underwaterPass,
        0.0
    )

    gl.Uniform(
        U.waterFogPass,
        0.0
    )

    DrawLayer(
        "outer"
    )

    DrawLayer(
        "inner"
    )

    if HasWater() then
        -- Pass 2: submerged mirrored seabed. Keep depth testing enabled but stop
        -- writing its incompatible custom-projection depth into the shared depth
        -- buffer. Native Recoil water can therefore render over it afterward while
        -- still having actual terrain colour/geometry beneath its translucency.
        gl.DepthMask(
            false
        )

        gl.Uniform(
            U.underwaterPass,
            1.0
        )

        gl.Uniform(
            U.waterFogPass,
            0.0
        )

        DrawLayer(
            "outer"
        )

        DrawLayer(
            "inner"
        )

        -- Restore the state expected by the caller before leaving this helper.
        gl.DepthMask(
            true
        )
    end

    gl.UseShader(
        0
    )

    UnbindTextures()
end


local function DrawExteriorWaterFog()
    local view = {
        gl.GetMatrixData(
            "view"
        )
    }

    local engineProjection = {
        gl.GetMatrixData(
            "projection"
        )
    }

    if
        #view ~= 16
        or #engineProjection ~= 16
    then
        return
    end

    local extendedProjection =
        BuildExtendedProjection(
            engineProjection
        )

    if not extendedProjection then
        return
    end

    local focusX, focusZ =
        GetCameraFocus()

    local U =
        STATE.uniform

    BindTextures()

    gl.UseShader(
        STATE.shader
    )

    gl.UniformMatrix(
        U.viewMatrix,
        unpack(view)
    )

    gl.UniformMatrix(
        U.projectionMatrix,
        unpack(extendedProjection)
    )

    UploadSharedUniforms(
        focusX,
        focusZ
    )

    gl.Uniform(
        U.underwaterPass,
        0.0
    )

    gl.Uniform(
        U.waterFogPass,
        1.0
    )

    DrawLayer(
        "outer"
    )

    DrawLayer(
        "inner"
    )

    gl.UseShader(
        0
    )

    UnbindTextures()
end

--------------------------------------------------------------------------------
-- Initialization
--------------------------------------------------------------------------------

function widget:Initialize()
    --Spring.Echo(
        --"[Map Edge Extension] Initializing STABLE TWO-RING renderer | revision "
        --.. SOURCE_VERSION
    --)

    if
        not gl.CreateShader
        or not gl.GetVBO
        or not gl.GetVAO
        or not gl.GetMatrixData
    then
        Spring.Echo(
            "[Map Edge Extension] ERROR: required GL APIs unavailable"
        )

        widgetHandler:RemoveWidget(
            self
        )

        return
    end

    if not Spring.GetCameraPosition then
        Spring.Echo(
            "[Map Edge Extension] ERROR: camera API unavailable"
        )

        widgetHandler:RemoveWidget(
            self
        )

        return
    end

    if CFG.clipZeroToOne ~= nil then
        STATE.clipZeroToOne = CFG.clipZeroToOne
    elseif Platform and Platform.glSupportClipSpaceControl ~= nil then
        STATE.clipZeroToOne = Platform.glSupportClipSpaceControl and true or false
    else
        STATE.clipZeroToOne = true
    end

    --Spring.Echo(
        --"[Map Edge Extension] Native depth convention: "
        --.. (STATE.clipZeroToOne and "clip-control 0..1" or "classic -1..1")
        --.. " (exterior writes native-projection depth)"
    --)

    STATE.layers.inner.gridSize =
        CFG.innerGridSize

    STATE.layers.outer.gridSize =
        CFG.outerGridSize

    BuildSectorLists()
    DetectGroundRange()

    CalculateLayerGeometry(
        "inner"
    )

    CalculateLayerGeometry(
        "outer"
    )

    if not InitShader() then
        widgetHandler:RemoveWidget(
            self
        )

        return
    end

    if not BuildLayerVAO(
        "inner"
    ) then
        widgetHandler:RemoveWidget(
            self
        )

        return
    end

    if not BuildLayerVAO(
        "outer"
    ) then
        widgetHandler:RemoveWidget(
            self
        )

        return
    end

    UpdateEnvironment()

    Spring.SendCommands(
        "mapborder on"
    )

    --Spring.Echo(
        --"[Map Edge Extension] Native map border/water: ENABLED"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Both rings projection: custom far plane"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Both rings haze: unified camera-focus radial"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Exterior submerged terrain: discarded"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Exterior terrain culling: DISABLED"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Forced exterior instances: 24"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Hex overlay: bitmaps/maphex.png"
    --)

    --Spring.Echo(
        --string.format(
            --"[Map Edge Extension] Hex tile size: %.1f | opacity: %.3f",
            --CFG.hexTileWorldSize,
            --CFG.hexOverlayOpacity
        --)
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Native/exterior depth ordering available: "
        --.. tostring(STATE.mapDepthTexture ~= nil)
    --)

    --Spring.Echo(
        --string.format(
            --"[Map Edge Extension] Exterior Unexplored FOW match: color %.3f %.3f %.3f | alpha %.2f",
            --CFG.unexploredFogColor[1],
            --CFG.unexploredFogColor[2],
            --CFG.unexploredFogColor[3],
            --CFG.unexploredFogAlpha
        --)
    --)

    --Spring.Echo(
        --string.format(
            --"[Map Edge Extension] Native/exterior camera-space depth bias: %.2f elmos",
            --CFG.depthOrderBias
        --)
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Native view/projection matrices captured using Recoil multi-return convention"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Water treatment: dry terrain + submerged seabed + late-world exterior FOW tint"
    --)

    --Spring.Echo(
        --"[Map Edge Extension] Ready | revision "
        --.. SOURCE_VERSION
    --)
end

--------------------------------------------------------------------------------
-- World rendering
--------------------------------------------------------------------------------

function widget:DrawWorldPreUnit()
    if not STATE.shader then
        return
    end

    local planes = GetViewPlanes()

    UpdateLayerInstances(
        "inner",
        planes
    )

    UpdateLayerInstances(
        "outer",
        planes
    )

    if
        STATE.layers.inner.instanceCount <= 0
        and STATE.layers.outer.instanceCount <= 0
    then
        return
    end

    UpdateEnvironment()

    if not CopySky() then
        return
    end

    if gl.ResetState then
        gl.ResetState()
    end

    gl.Blending(
        false
    )

    gl.DepthTest(
        GL.LEQUAL
    )

    gl.DepthMask(
        true
    )

    gl.Culling(
        false
    )

    DrawExtension()

    gl.UseShader(
        0
    )

    UnbindTextures()

    if gl.ResetState then
        gl.ResetState()
    else
        gl.DepthTest(false)
        gl.DepthMask(false)
        gl.Culling(false)
    end
end


function widget:DrawWorld()
    if not STATE.shader then
        return
    end

    if
        STATE.layers.inner.instanceCount <= 0
        and STATE.layers.outer.instanceCount <= 0
    then
        return
    end

    if
        not STATE.skyTexture
        or not HasWater()
    then
        return
    end

    -- again: the last look may have been the water reflection's
    local planes = GetViewPlanes()
    UpdateLayerInstances("inner", planes)
    UpdateLayerInstances("outer", planes)

    UpdateEnvironment()

    if gl.ResetState then
        gl.ResetState()
    end

    gl.Blending(
        GL.SRC_ALPHA,
        GL.ONE_MINUS_SRC_ALPHA
    )

    gl.DepthTest(
        GL.LEQUAL
    )

    gl.DepthMask(
        false
    )

    gl.Culling(
        false
    )

    DrawExteriorWaterFog()

    gl.UseShader(
        0
    )

    UnbindTextures()

    if gl.ResetState then
        gl.ResetState()
    else
        gl.Blending(false)
        gl.DepthTest(false)
        gl.DepthMask(false)
        gl.Culling(false)
    end
end

--------------------------------------------------------------------------------
-- Cleanup
--------------------------------------------------------------------------------

local function DestroyLayer(layerName)
    local layer =
        STATE.layers[layerName]

    if layer.vao then
        if layer.vao.Delete then
            layer.vao:Delete()
        end

        layer.vao = nil
    end

    if layer.instanceVBO then
        if layer.instanceVBO.Delete then
            layer.instanceVBO:Delete()
        end

        layer.instanceVBO = nil
    end
end


function widget:Shutdown()
    Spring.SendCommands(
        "mapborder on"
    )

    if STATE.shader then
        if gl.DeleteShader then
            gl.DeleteShader(
                STATE.shader
            )
        end

        STATE.shader = nil
    end

    DeleteSkyTexture()

    DestroyLayer(
        "inner"
    )

    DestroyLayer(
        "outer"
    )
end
