-- Death Screen (CLIENT)
-- Blacks out the whole screen for a few seconds after a HARD crash, GTA-style,
-- so you get a clean "moment" to show off the wreck. Client-side (visual, except the
-- optional hazard lights, which use the car's real hazard switch):
-- works in singleplayer freeroam and on BeamMP servers, no server plugin needed.
--
-- How it detects a HARD crash (and ignores light taps):
-- BeamNG publishes each vehicle's cumulative crash damage (dissipated energy)
-- to the game engine every frame as `map.objects[vehId].damage`. We watch our
-- own vehicle's damage and sum up how much NEW damage it takes inside a short
-- rolling window (~0.8 s). A gentle bump adds almost nothing; a real crash dumps
-- a huge amount of energy in a fraction of a second. When that windowed damage
-- crosses a tunable threshold, we black out. This is severity-based, so brushing
-- a wall at speed no longer triggers it (the old speed-based check did).
--
-- The blackout itself is a full-screen <div> injected into the game's browser
-- UI via be:executeJS, which fades to black, holds for the tunable duration,
-- then fades back. The settings window is imgui; open it with the keybind.

local M = {}

-- The mod's version, shown in the settings window footer. Bump it on every release.
-- (Fields on M, not new locals: the main chunk is at 198 of LuaJIT's 200 locals.)
M.VERSION = "1.0.6"
-- The only official download pages: the footer lists them with Copy link buttons, so
-- a reuploaded copy still points players to the real one. Same as LICENSE.
-- canOpen = also an Open button. Only beamng.com: the game's web-link domain filter
-- refuses github.com ("unable to open webpage due to domain filter" in beamng.log).
M.OFFICIAL = {
    { name = "BeamNG repository", url = "https://www.beamng.com/resources/death-screen.38590/", canOpen = true },
    { name = "GitHub",            url = "https://github.com/vladmaksimenko-0/Death-Screen" },
}
-- Run after the game's core_sounds every frame: "Muffled hearing" (SND.muf) sends the sound
-- engine the same inside-the-car filter value core_sounds does, so ours has to come last.
-- (core_sounds is one of the game's startup extensions: always loaded, kept across levels.)
M.dependencies = { "core_sounds" }

local im = ui_imgui
local ffi = require('ffi')

--------------------------------------------------------------------------------
-- SETTINGS  (persisted to settings/DeathScreen/settings.json)
--------------------------------------------------------------------------------
local SETTINGS_PATH = "settings/DeathScreen/settings.json"
local SOUND_DIR     = "/settings/DeathScreen/"   -- bare filenames resolve here
local PRESETS_DIR   = "/settings/DeathScreen/Presets/"   -- one .json per preset (shareable: drop a file in)
local TEXT_CAP = 48
local SUB_CAP  = 64
local PRESET_CAP = 48

-- imgui-backed setting pointers (these ARE the live settings)
local enabledPtr   = im.BoolPtr(true)     -- GLOBAL master: off = nothing fires at all
local blackoutPtr  = im.BoolPtr(true)     -- the blackout/death-screen itself (vs blur/vignette)
local durationPtr  = im.FloatPtr(4.0)     -- seconds held at full black (the "3-5s")
local fadeInPtr    = im.FloatPtr(0.12)    -- seconds to snap to black
local fadeOutPtr   = im.FloatPtr(0.9)     -- seconds to fade back in
local thresholdPtr = im.FloatPtr(90000)   -- windowed crash damage needed to trigger ("hardcore" gate)
local minSpeedPtr  = im.FloatPtr(5.0)     -- km/h floor (ignores fire/parked damage, slow crushes)
-- "Sudden stop": how much speed the car loses in a split second -- what actually hurts
-- people in a crash. Crash damage alone depends on the car (a heavy truck racks up big
-- damage from a slow bump, a light car can take a deadly hit and register less), so the
-- death screen can also require a real, sudden stop. Same feel in every car.
-- Functions (update/reset) are attached further down, next to the detector.
local STOP = {
    on   = im.BoolPtr(true),     -- require a sudden stop for the death screen
    kmh  = im.FloatPtr(25.0),    -- speed that must be lost within `dt` seconds (km/h)
    dt   = 0.15,                 -- "split second": how far back we compare velocities
    N    = 64,                   -- velocity samples kept (covers `dt` even at ~400 fps)
    i = 0, n = 0, t = {}, x = {}, y = {}, z = {},   -- ring buffer of recent velocities
    peak = 0, peakT = 0,         -- biggest stop in the current crash window (held WINDOW_SEC)
    best = 0,                    -- biggest stop since the last reset (tuning readout)
}
-- "Crash sensitivity" (When it triggers, both views): Low / Medium / High each set Crash
-- severity (thresholdPtr) and Sudden stop (kmh) together; Medium = their defaults. Not saved:
-- the level shown is worked out from the two numbers ("Custom" when they match none).
STOP.LEVELS = { { th = 150000, kmh = 35 }, { th = 90000, kmh = 25 }, { th = 50000, kmh = 15 } }
STOP.lvl = im.IntPtr(1)   -- the level's radio buttons: 0 Low / 1 Medium / 2 High / 3 Custom
-- Respawn protection + "Block controls while dead" + "Hazard lights after a crash", in one
-- table (the main chunk is near LuaJIT's 200-locals cap). Functions are attached further
-- down, next to the trigger.
local DRIVER = {
    protect = im.FloatPtr(3.0),    -- seconds after a reset/recover/spawn/switch with no death screen (0 = off)
    left    = 0,                   -- respawn protection still to run, in seconds
    block   = im.BoolPtr(false),   -- your steering/throttle/brake/clutch/parking brake do nothing while dead
    vid     = nil,                 -- the car whose controls are blocked right now (nil = none)
    hazards = im.BoolPtr(false),   -- a crash or upside-down pass-out switches the car's hazard lights on
    lift     = im.BoolPtr(true),   -- "Smooth lift on reset": a reset/recover lifts the black, and brings the sound back, over liftTime
    liftTime = im.FloatPtr(1.0),   -- seconds that takes
}
-- Pass-out (upside-down) settings grouped in a table (keeps the file under LuaJIT's
-- 200-locals-per-chunk cap; same reason as the SM slow-mo table).
local PASSOUT = {
    on        = im.BoolPtr(true),   -- "pass out" (blackout) after being upside down for a while
    time      = im.FloatPtr(13.5),  -- seconds upside down before you pass out
    fadeIn    = im.FloatPtr(1.5),   -- seconds to fade to black when passing out (gradual faint, NOT the crash snap)
    fadeOut   = im.FloatPtr(1.2),   -- seconds for vision to return when you come to (flipped back / reset)
    playSound = im.BoolPtr(true),   -- also play the custom death sound when you pass out (vs only on a crash)
    soundVol  = im.FloatPtr(1.0),   -- volume for the pass-out sound (its own knob, separate from the crash sound)
    angle     = im.FloatPtr(120.0), -- degrees tipped from upright before you pass out (90=on side, 180=full roof); cos(120)=-0.5
    drown     = im.BoolPtr(false),  -- "Drowning blackout": black out once (nearly) the whole car is under water
    drownTime = im.FloatPtr(5.0),   -- seconds (nearly) all under water before the slow fade to black starts
    drownFadeIn  = im.FloatPtr(3.0),  -- seconds the drowning fade to black takes (slower than a pass-out)
    drownFadeOut = im.FloatPtr(1.2),  -- seconds for vision to come back once the car is out of the water
    drownCut     = im.BoolPtr(true),  -- cut the game sound while drowning (its own switch, not the crash's)
    drownSndOut  = im.FloatPtr(3.0),  -- seconds the game sound takes to fade out as you drown (0 = cut at once; 3 = with the default fade)
    drownSndBack = im.FloatPtr(0.8),  -- seconds the game sound takes to come back when you get out (0 = at once)
    drownPlaySound = im.BoolPtr(true), -- also play the death sound when you drown (its own switch; same default as playSound)
    drownSoundVol  = im.FloatPtr(1.0), -- volume for the drowning sound (its own knob; same default as soundVol)
}
local opacityPtr   = im.FloatPtr(1.0)     -- how black (1.0 = fully black)
local scalePtr     = im.BoolPtr(false)    -- scale the blackout with how hard the crash was
local scaleMinPtr  = im.FloatPtr(1.5)     -- shortest blackout (a crash that just barely triggers)
local scaleMinDarkPtr = im.FloatPtr(0.5)  -- lightest darkness (a crash that just barely triggers)
local scaleFullPtr = im.FloatPtr(200000)  -- crash force at/above which you get the full blackout
local soundCutPtr  = im.BoolPtr(true)     -- mute all game audio while the screen is black
local soundBackPtr = im.BoolPtr(true)     -- bring game audio back BEFORE the screen clears (hear before you see)
local soundBackAtPtr = im.FloatPtr(1.5)   -- seconds after the crash when game audio returns (while still black)
local soundBackFadePtr = im.FloatPtr(0.8) -- seconds to swell the game audio back in when it returns (0 = instant)
local showTextPtr  = im.BoolPtr(false)    -- draw a centered "WASTED"-style message once black
local textBuf      = ffi.new("char[?]", TEXT_CAP)
local subBuf       = ffi.new("char[?]", SUB_CAP)
local presetNameBuf = ffi.new("char[?]", PRESET_CAP)  -- UI-only: the name box for saving a preset
local textSizePtr  = im.FloatPtr(88)      -- title font size in px
local textDelayPtr = im.FloatPtr(0.26)    -- seconds after full-black before the message slams in
local colorArr     = im.ArrayFloat(3)     -- title color (RGB 0..1) for the imgui color picker
-- extra text customization (message section)
local subColorArr    = im.ArrayFloat(3)   -- subtitle color
local subSizePtr     = im.FloatPtr(36)    -- subtitle font size (px)
local textShadowPtr  = im.BoolPtr(true)   -- text shadow / glow behind the message
local textShadowStrPtr = im.FloatPtr(0.05) -- shadow/glow spread (0..1)
local textShadowColorArr = im.ArrayFloat(3) -- shadow/glow color
local textPosPtr     = im.IntPtr(1)       -- vertical position: 0 top / 1 centre / 2 bottom
local textBoldPtr    = im.BoolPtr(true)    -- bold vs normal weight
local textItalicPtr  = im.BoolPtr(false)  -- italic
local textSpacingPtr = im.FloatPtr(8)     -- letter spacing (px)
local textFontPtr    = im.IntPtr(0)       -- index into FONTS

-- extras
local EVENT_CAP       = 96
-- Slow-mo (bullet-time) settings grouped in one table: LuaJIT caps a function (incl.
-- the file's main chunk) at 200 locals and we were bumping it -- a table is one local.
local SM = {
    on        = im.BoolPtr(false),  -- bullet-time on crash
    factor    = im.FloatPtr(0.3),   -- time scale during slow-mo (1 = normal); the DEEP end when scaling
    dur       = im.FloatPtr(2.0),   -- real seconds the slow-mo lasts; the FULL length when scaling
    scale     = im.BoolPtr(false),  -- scale slow-mo length + depth with how hard the crash was
    minDur    = im.FloatPtr(0.5),   -- shortest slow-mo (a crash that just barely triggers)
    minFactor = im.FloatPtr(0.6),   -- mildest game speed (barely-triggering crash); deepens toward SM.factor
    full      = im.FloatPtr(200000),-- crash force at/above which slow-mo is at full length + depth
}
local soundPtr        = im.BoolPtr(false) -- play a death sting on trigger
local soundVolPtr     = im.FloatPtr(1.0)  -- sting volume
local soundFadePtr    = im.BoolPtr(true)  -- fade the sting out near its end instead of a hard cut (on by default since 1.0.6)
local soundFadeDurPtr = im.FloatPtr(1.0)  -- fade-out length (seconds)
local soundEventBuf   = ffi.new("char[?]", EVENT_CAP)
PASSOUT.soundBuf      = ffi.new("char[?]", EVENT_CAP)   -- optional separate sound for a pass-out (blank = reuse the main death sound)
PASSOUT.drownSoundBuf = ffi.new("char[?]", EVENT_CAP)   -- drowning's own sound, the same way (blank = the main death sound)
-- Sound playback state + the sound-file picker (a table: the file is at LuaJIT's
-- 200-locals cap). Functions (list/resolve/pick) are attached further down.
local SND = {
    id = nil,        -- SFX source id of a playOnce sting (built-in sound events)
    ic = nil,        -- intercom channel id of a custom FILE sting played there (SND.intercom, or the page couldn't)
    fadeT = 0,       -- >0: seconds until we start the end-of-sound fade
    fadeAmt = 0,     -- how long that fade lasts
    files = {},      -- sound files found in the folder (refreshed when a picker opens)
    opened = {},     -- picker label -> true while that dropdown is open
    ok = {},         -- filename -> found in the folder? (cache for the "not found" warning)
    EXTS = { "ogg", "wav", "mp3", "flac" },
    -- the cut game sound (muteGame): level = where its volume is now (0 = silent, 1 = the
    -- player's own), so a fade back can start from there; outT/outDur = a fade-out still
    -- running (a drowning blackout set to fade the sound out instead of cutting it);
    -- sq = the swell back running now is muffled hearing's (SND.back: it stays quiet longer)
    level = 1, outT = 0, outDur = 0, sq = false,
    -- a sound file playing in the UI page: web = { id, src, name } until it's stopped (a late
    -- "it failed" for that id then plays it on the intercom), seq = the last id; preKey = the
    -- files the page was last told to load ahead ("" = none, as a new page has)
    web = nil, seq = 0, preKey = "",
}
-- Heartbeat + tinnitus: two sounds the game's UI page makes itself with the browser's own
-- audio (WebAudio, next to the overlay), so no sound files. The game's volume channels don't
-- reach that audio: "Cut game sound" never silences it, and it scales itself by the player's
-- Master volume (SND.master). Both off by default. Functions are attached further down.
SND.heart = {
    on    = im.BoolPtr(false),   -- "Heartbeat on recovery": as you come to after a crash, pass-out or drowning blackout
    vol   = im.FloatPtr(0.6),    -- its volume (0..1, then times the Master volume)
    len   = im.FloatPtr(6.0),    -- seconds it lasts (it fades out towards the end)
    rateA = im.FloatPtr(140),    -- beats per minute as you come to...
    rateB = im.FloatPtr(70),     -- ...changing evenly to this by the end
    pulse = im.BoolPtr(true),    -- the screen edges pulse with each beat
    str   = im.FloatPtr(0.5),    -- how strongly they pulse (0..1)
    color = im.ArrayFloat(3),    -- the pulse's color (DEF_COLOR until the player picks one)
    DEF_COLOR = { 0.60, 0.02, 0.02 },
}
SND.ring = {
    on   = im.BoolPtr(false),    -- "Tinnitus after a crash": a ringing in your ears from the crash on (crash blackouts only)
    vol  = im.FloatPtr(0.4),     -- 0..1 of RING_MAX: capped, so it can never get loud
    len  = im.FloatPtr(3.0),     -- seconds it rings, fading out
    hz   = im.FloatPtr(3500),    -- its pitch
    when = im.IntPtr(0),         -- "When it rings": 0 at the crash / 1 as you come to / 2 both (1 and 2 only with Muffled hearing on)
}
-- "Muffled hearing on recovery": after any blackout the game sound comes back slowly, muffled
-- at first, through the game's own inside-the-car sound filter (the one its driver's view
-- uses). That filter is only on or off, so it switches off while the sound is still quiet,
-- where the change can't be heard, and the sound keeps rising. Off by default. Functions
-- (start / drop / back / lift / test / apply) further down.
SND.muf = {
    on  = im.BoolPtr(false),     -- the switch
    len = im.FloatPtr(4.0),      -- "Hearing returns over": seconds the sound takes to come back (from where it is to full)
    phase = nil,                 -- "hold" / "back" (see SND.muf.apply), nil = off
    AT = 0.2,                    -- the filter goes off once the sound is back to this much of its volume
    DROP = 0.1,                  -- with the sound not cut, it drops to this much at once as the screen goes black
    -- under both Audio fade-in sliders, greyed out while it's on (it brings the sound back itself)
    NOTE = "With Muffled hearing on recovery, the sound comes back over its Hearing returns over time instead.",
}
SND.RING_MAX = 0.1   -- the ringing at full volume and full Master: a tenth of full scale (about -20 dB)
-- With "Cut game sound" off it rings over the game sound, so this much louder (+8 dB; the cap
-- is then a quarter of full scale): 0.40 x 2.5 = the ringing from the stage 4 sound test,
-- which could be heard over the engine.
SND.RING_LOUD = 2.5
-- Death sounds: the player's sound FILES play in the game's UI page by default, through the
-- same audio as the heartbeat, each with its own volume and fades (Master included). Ticked,
-- SND.intercom plays them on the game's intercom instead, as 1.0.4-1.0.5 did: the output
-- device picked in the game's audio options, at the Intercom volume, no volume or fades.
-- SND.fx = each death sound's settings; buf / vol / the crash's fout + foutDur are the ones
-- that already existed. Functions (url / preload / failed / drawFx / test) further down.
SND.intercom = im.BoolPtr(false)
SND.fx = {
    crash = { buf = soundEventBuf, vol = soundVolPtr, fout = soundFadePtr, foutDur = soundFadeDurPtr,
              fin = im.BoolPtr(false), finDur = im.FloatPtr(1.0) },
    flip  = { buf = PASSOUT.soundBuf, vol = PASSOUT.soundVol,
              fin = im.BoolPtr(false), finDur = im.FloatPtr(1.0), fout = im.BoolPtr(true), foutDur = im.FloatPtr(1.0) },
    drown = { buf = PASSOUT.drownSoundBuf, vol = PASSOUT.drownSoundVol,
              fin = im.BoolPtr(false), finDur = im.FloatPtr(1.0), fout = im.BoolPtr(true), foutDur = im.FloatPtr(1.0) },
}
local vignettePtr     = im.BoolPtr(false) -- tinted edge vignette instead of flat black
local vignetteAfterPtr= im.BoolPtr(true)  -- true = vignette appears once the screen is black
local vigFadeInPtr    = im.BoolPtr(true)  -- fade the vignette in (vs snap on)
local vigFadeInDurPtr = im.FloatPtr(0.5)  -- vignette fade-in length (s)
local vigFadeOutPtr   = im.BoolPtr(true)  -- fade the vignette out (vs snap off)
local vigFadeOutDurPtr= im.FloatPtr(0.5)  -- vignette fade-out length (s)
local tintArr         = im.ArrayFloat(3)  -- vignette edge color (RGB 0..1)

-- Damage vignette: FPS-style. ANY crash (not just death-screen ones) flashes a
-- colored vignette at the screen edges whose strength scales with the hit, then
-- fades away on its own. Independent of the blackout.
-- Damage-vignette settings grouped in a table (keeps the file under LuaJIT's 200-locals cap)
local DVIG = {
    on    = im.BoolPtr(true),
    max   = im.FloatPtr(0.7),    -- peak opacity of the flash (0..1)
    cover = im.FloatPtr(0.7),    -- how far it reaches in from the edges at full strength (0..1)
    soft  = im.FloatPtr(0.6),    -- gradient softness: how wide/feathered the edge fade is (0..1)
    full  = im.FloatPtr(40000),  -- damage that pushes it to full strength
    fade  = im.FloatPtr(1.5),    -- seconds to fade back to nothing
    color = im.ArrayFloat(3),    -- edge color (RGB 0..1)
}

-- Crash blur: a full-screen gaussian blur on crash (the game's menu-background blur).
-- Crash-blur settings grouped in a table (LuaJIT 200-locals-per-chunk cap; same as SM/PASSOUT/INJ)
local BLUR = {
    on         = im.BoolPtr(true),
    amt        = im.FloatPtr(0.8),    -- how strong the blur is (0..1)
    dur        = im.FloatPtr(1.2),    -- how long it holds at full before easing off (s)
    trig       = im.FloatPtr(30000),  -- crash force needed to set the blur off (its own, lower threshold)
    fadeIn     = im.BoolPtr(true),    -- ease the blur in (vs snap on)
    fadeInDur  = im.FloatPtr(0.4),    -- blur fade-in length (s)
    fadeOut    = im.BoolPtr(true),    -- ease the blur out (vs snap off)
    fadeOutDur = im.FloatPtr(0.6),    -- blur fade-out length (s)
}
-- Recovery blur: after a blackout, blur the screen as it fades back in and clear it, as
-- if you're regaining your vision. Reuses the same full-screen blur as the crash blur.
local recoveryBlurPtr    = im.BoolPtr(true)   -- blur the screen as the blackout lifts
local recoveryBlurAmtPtr = im.FloatPtr(0.8)   -- how strong that blur starts (0..1)
local recoveryBlurDurPtr = im.FloatPtr(1.5)   -- how long it takes to clear (s)

local DEFAULT_COLOR   = {0.757, 0.071, 0.122}  -- #c1121f (GTA-ish red)
local DEFAULT_TINT    = {0.45, 0.02, 0.02}     -- dark-red vignette edges
local DEFAULT_DMGCOLOR= {0.75, 0.04, 0.04}     -- FPS damage red
local DEFAULT_SUBCOLOR= {0.874, 0.890, 0.902}  -- #dfe3e6 light grey subtitle
local DEFAULT_SHADOW  = {0.667, 0.0, 0.0}      -- #AA0000 dark-red glow (black is invisible on black)
local DEFAULT_INJCOLOR= {0.910, 0.706, 0.706}  -- #e8b4b4 pale clinical red for the injury report
-- Message fonts (CSS font-family stacks). Index 0 = default; stored by index
-- (textFontPtr) and applied to the overlay in the JS. The first group are fonts BeamNG
-- itself bundles + registers via @font-face in its UI (our overlay lives in the same
-- page, so these ALWAYS render) -- incl. "Digital" = the 7-segment display font
-- (Segment7Standard.otf). The rest are common system fonts (depend on the OS having them).
local FONTS = {
    { name = "Default",          css = "'Segoe UI',Roboto,Arial,sans-serif" },
    { name = "7-Segment",        css = "Digital,'Courier New',monospace" },
    { name = "Squada One",       css = "'Squada One',Impact,sans-serif" },
    { name = "Play",             css = "'Play','Segoe UI',sans-serif" },
    { name = "Roboto Condensed", css = "'Roboto Condensed',Arial,sans-serif" },
    { name = "News Cycle",       css = "'News Cycle',Arial,sans-serif" },
    { name = "Overpass",         css = "'Overpass',Arial,sans-serif" },
    { name = "Impact",           css = "Impact,'Arial Black',sans-serif" },
    { name = "Arial Black",      css = "'Arial Black',Gadget,sans-serif" },
    { name = "Arial",            css = "Arial,Helvetica,sans-serif" },
    { name = "Verdana",          css = "Verdana,Geneva,sans-serif" },
    { name = "Tahoma",           css = "Tahoma,Geneva,sans-serif" },
    { name = "Trebuchet MS",     css = "'Trebuchet MS',Helvetica,sans-serif" },
    { name = "Georgia",          css = "Georgia,'Times New Roman',serif" },
    { name = "Times New Roman",  css = "'Times New Roman',Times,serif" },
    { name = "Courier New",      css = "'Courier New',Courier,monospace" },
    { name = "Comic Sans MS",    css = "'Comic Sans MS',cursive" },
}

local windowOpen   = im.BoolPtr(true)     -- the settings window (open on first load so it's found)
local hideUIPtr    = im.BoolPtr(true)     -- hide this window while the death screen is showing
-- The game's own UI apps (minimap, gauges...). The minimap in particular draws OVER our
-- blackout, so it stays visible mid-death-screen unless we hide it. `hidden` is the
-- did-WE-hide-it latch, so we only ever put them back if we were the ones who took them
-- away. Table, not a bare local: we're near LuaJIT's 200-local cap on this chunk.
-- forceCef: Alt+U (ui_visibility.toggle) turns the whole CEF layer off, and our overlay is a
-- DOM node INSIDE it -- so with the UI hidden nothing we draw appears at all. Opt-in: bring
-- CEF back just for the death screen. We touch setCef ONLY, never set()/setImgui, so their
-- hidden imgui (our own settings window included) stays hidden the way they left it.
-- restoreT defers putting the game's UI back until a fade-out has finished, so it can't pop
-- in mid-fade. Fields on the table, not bare locals: we're at LuaJIT's 200-local ceiling.
local UIAPPS = { hide = im.BoolPtr(true), hidden = false,
                 forceCef = im.BoolPtr(false), cefForced = false, restoreT = 0 }
-- The settings window's own state lives on this table too (same reason: the locals cap).
-- simple = the Simple view: each effect's switch and the few settings most players change;
-- false = the Advanced view, every setting. Switching only shows or hides rows, so every
-- setting works whichever view is shown. A new install starts in Simple; a settings file from
-- before the views (1.0.5 and older) starts in Advanced (loadSettings), so nothing seems to
-- disappear. Saved in settings.json as view = "simple" / "advanced", like the window's open
-- state: never in presets, and Reset all to defaults leaves it alone.
-- pick = the preset picked in the Presets dropdown (nothing loads until you click Load);
-- del = the preset whose X is waiting for "Delete?"; note = "Couldn't read this preset" for
-- the preset named noteFor. COL = the view switch's colours (the view you're in is filled red).
UIAPPS.simple = true
UIAPPS.COL = { on = im.ImVec4(0.78, 0.20, 0.20, 1.00), off = im.ImVec4(0.15, 0.06, 0.06, 1.00),
               hover = im.ImVec4(0.30, 0.10, 0.10, 1.00), text = im.ImVec4(1.00, 1.00, 1.00, 1.00),
               dim = im.ImVec4(0.78, 0.72, 0.72, 1.00) }

-- rolling damage window
-- Injury report (Tier 1: severity-based flavour). INJURIES[tone][tier] = a pool of lines;
-- tier (1..4) is picked from crash force. Deliberately structured so a REGION dimension
-- (directional injuries, Tier 2) and real part-damage (Tier 3) can slot in later without
-- reworking the picker. Pure roleplay flavour -- not medical, not serious.
local INJ = {
    on    = im.BoolPtr(false),   -- show an "injuries sustained" report on the death screen
    funny = im.BoolPtr(false),   -- tone: false = clinical, true = darkly funny
    size  = im.FloatPtr(26.0),   -- injury line font size (px)
    tough = im.FloatPtr(1.0),    -- survivability: multiplies the speed-tier thresholds (roll cage etc.)
    showFatal = im.BoolPtr(true),-- allow the "deceased" capstone on the worst crashes (off = always survive)
    deform = im.BoolPtr(true),   -- deformation-based detection (reads the real crush; off = impulse-only guess)
    color  = im.ArrayFloat(3),   -- injury text color (defaults set below)
    showDir = im.BoolPtr(true),  -- lead the report with the detected impact ("Frontal impact" etc.)
    delay   = im.FloatPtr(0.7),  -- seconds after the crash before the report fades in (auto-capped below the blackout)
    pos     = im.IntPtr(0),      -- 0 auto (bottom w/ message, centred without) / 1 top / 2 centre / 3 bottom
    -- pools[tone][region] = {minor=, major=} by impact direction; plus a per-tone `fatal`
    -- capstone for the worst crashes. Nested in INJ so it isn't a separate top-level local.
    pools = {
        clinical = {
            front    = { minor = { "Whiplash", "Bruised sternum", "Seatbelt abrasion", "Knee contusion", "Split lip" },
                         major = { "Fractured sternum", "Facial fractures", "Shattered kneecaps", "Femur fracture", "Flail chest", "Traumatic brain injury" } },
            rear     = { minor = { "Whiplash", "Strained neck", "Sore lower back", "Mild concussion" },
                         major = { "Cervical spine fracture", "Severe whiplash", "Herniated disc", "Fractured vertebra", "Concussion" } },
            side     = { minor = { "Bruised ribs", "Sore hip", "Shoulder strain", "Lateral bruising" },
                         major = { "Fractured ribs", "Pelvic fracture", "Ruptured spleen", "Collapsed lung", "Dislocated shoulder", "Fractured humerus" } },
            rollover = { minor = { "Neck strain", "Scalp laceration", "Bruised spine", "Sore shoulders" },
                         major = { "Cervical spine fracture", "Skull fracture", "Crush injuries", "Spinal cord damage", "Traumatic brain injury" } },
            fatal    = { "Cause of death: blunt force trauma", "Pronounced dead at the scene", "Non-survivable trauma" },
        },
        funny = {
            front    = { minor = { "Ate the steering wheel", "Airbag to the face, 0/10", "Dashboard kiss", "Knees to the chin" },
                         major = { "Became one with the dashboard", "Faceplant, professional grade", "Ribs: rearranged", "Kneecaps: gone", "Windshield speedrun" } },
            rear     = { minor = { "Whiplash (worth it)", "Neck went boing", "Rear-ended, respectfully", "Head, meet headrest" },
                         major = { "Neck folded backwards", "Spine went accordion", "Whiplash: legendary tier", "Head snapped like a Pez dispenser" } },
            side     = { minor = { "Ribs met the door", "Door-shaped bruise", "Shoulder check (literal)", "Hip took the hit" },
                         major = { "T-boned into oblivion", "Ribs now a xylophone", "Pelvis: rearranged", "Spleen has left the chat", "Door became interior decor" } },
            rollover = { minor = { "Bat impression: successful", "Dizzy but alive", "Rolled like a burrito", "Neck went sideways" },
                         major = { "Tumble dry: complete", "Became a human pretzel", "Roof, meet skull", "Ragdoll mode: permanent" } },
            fatal    = { "Deceased, respectfully", "Speedran to the afterlife", "Soul ejected at Mach 1", "Insurance fraud (successful)" },
        },
    },
    -- per-region impact-speed tiers {t2,t3,t4} km/h: front is most survivable (crumple zone +
    -- airbags), side/rollover the least. Injury tier = max(damage tier, this speed tier).
    sevSpeed = { front = { 55, 110, 175 }, rear = { 55, 120, 190 }, side = { 30, 65, 105 }, rollover = { 32, 68, 120 } },
    -- lead-in line atop the report so the detected impact direction/side is visible
    context = {
        clinical = { front = "Frontal impact", rear = "Rear impact", sideLeft = "Driver's-side impact", sideRight = "Passenger's-side impact", rollover = "Rollover" },
        funny    = { front = "Went in nose-first", rear = "Rear-ended", sideLeft = "Driver's side took it", sideRight = "Passenger got sacrificed", rollover = "Full tumble-dry" },
    },
}
pcall(function() math.randomseed(os.time()) end)   -- so the injury picks vary between sessions

local WINDOW_SEC   = 0.8

local function setBuf(buf, cap, s)
    s = tostring(s or "")
    if #s > cap - 1 then s = s:sub(1, cap - 1) end
    ffi.copy(buf, s)
end
setBuf(textBuf, TEXT_CAP, "WASTED")
setBuf(subBuf,  SUB_CAP,  "")
setBuf(presetNameBuf, PRESET_CAP, "")
colorArr[0] = im.Float(DEFAULT_COLOR[1])  -- default #c1121f (GTA-ish red)
colorArr[1] = im.Float(DEFAULT_COLOR[2])
colorArr[2] = im.Float(DEFAULT_COLOR[3])
setBuf(soundEventBuf, EVENT_CAP, "")   -- empty by default; user picks their own sound
tintArr[0] = im.Float(DEFAULT_TINT[1])   -- dark-red vignette edges
tintArr[1] = im.Float(DEFAULT_TINT[2])
tintArr[2] = im.Float(DEFAULT_TINT[3])
DVIG.color[0] = im.Float(DEFAULT_DMGCOLOR[1])
DVIG.color[1] = im.Float(DEFAULT_DMGCOLOR[2])
DVIG.color[2] = im.Float(DEFAULT_DMGCOLOR[3])
for i = 0, 2 do subColorArr[i]        = im.Float(DEFAULT_SUBCOLOR[i + 1]) end
for i = 0, 2 do INJ.color[i]          = im.Float(DEFAULT_INJCOLOR[i + 1]) end
for i = 0, 2 do textShadowColorArr[i] = im.Float(DEFAULT_SHADOW[i + 1]) end
for i = 0, 2 do SND.heart.color[i]    = im.Float(SND.heart.DEF_COLOR[i + 1]) end

-- which collapsible sections are expanded, remembered across restarts. Keyed by
-- the section label; `section()` fills in defaults on first run and flips
-- sectionDirty when the user opens/closes one so we persist it.
-- named presets: name -> a full settings snapshot (effect settings only). Each is now one
-- .json file in the Presets/ folder (shareable: hand someone a file / drop one in). `presets`
-- is the in-memory list, rebuilt from disk by refreshPresets().
local presets = {}
local presetPollT = 0   -- live-refresh countdown while the settings window is open
local function presetPath(name)
    local safe = tostring(name or ""):gsub('[\\/:*?"<>|]', "_"):match("^%s*(.-)%s*$")
    return PRESETS_DIR .. safe .. ".json"
end
local function ensurePresetDir()
    pcall(function() if FS and not FS:directoryExists(PRESETS_DIR) then FS:directoryCreate(PRESETS_DIR, true) end end)
end
local function refreshPresets()   -- rebuild the list from the folder: name (the file's name) -> its path
    -- Only the names: a file is read when you Load it (loadPreset), so a broken one still shows
    -- in the list, and can't fill the log with errors every second while the window is open.
    local found = {}
    pcall(function()
        if not FS or not FS:directoryExists(PRESETS_DIR) then return end
        local files = FS:findFiles(PRESETS_DIR, "*.json", 0, false, true) or {}
        for _, path in ipairs(files) do
            local base = tostring(path):match("([^/\\]+)%.json$")
            if base then found[base] = tostring(path) end
        end
    end)
    presets = found
end
local sectionOpen = {}
local sectionDirty = false

-- first-run keybind notice: shown once (until dismissed) so a fresh installer knows
-- how to reopen the window after closing it. Persisted so it never nags again.
local noticeSeen = false

-- transient: true while the "Reset all to defaults" button is waiting for confirmation
local resetConfirm = false

-- second half of the serialiser, split out to keep each function's upvalue count
-- under Lua's cap of 60 (each pointer referenced is an upvalue).
local function saveSettings2(t)
    t.vignette      = vignettePtr[0]
    t.vignetteAfter = vignetteAfterPtr[0]
    t.vigFadeIn     = vigFadeInPtr[0]
    t.vigFadeInDur  = vigFadeInDurPtr[0]
    t.vigFadeOut    = vigFadeOutPtr[0]
    t.vigFadeOutDur = vigFadeOutDurPtr[0]
    t.tint          = { tonumber(tintArr[0]), tonumber(tintArr[1]), tonumber(tintArr[2]) }
    t.dmgVig        = DVIG.on[0]
    t.dmgVigMax     = DVIG.max[0]
    t.dmgVigCover   = DVIG.cover[0]
    t.dmgVigSoft    = DVIG.soft[0]
    t.dmgVigFull    = DVIG.full[0]
    t.dmgVigFade    = DVIG.fade[0]
    t.dmgVigColor   = { tonumber(DVIG.color[0]), tonumber(DVIG.color[1]), tonumber(DVIG.color[2]) }
    t.blur          = BLUR.on[0]
    t.blurAmt       = BLUR.amt[0]
    t.blurDur       = BLUR.dur[0]
    t.blurTrig      = BLUR.trig[0]
    t.blurFadeIn    = BLUR.fadeIn[0]
    t.blurFadeInDur = BLUR.fadeInDur[0]
    t.blurFadeOut   = BLUR.fadeOut[0]
    t.blurFadeOutDur= BLUR.fadeOutDur[0]
    t.recoveryBlur    = recoveryBlurPtr[0]
    t.recoveryBlurAmt = recoveryBlurAmtPtr[0]
    t.recoveryBlurDur = recoveryBlurDurPtr[0]
    t.subColor      = { tonumber(subColorArr[0]), tonumber(subColorArr[1]), tonumber(subColorArr[2]) }
    t.subSize       = subSizePtr[0]
    t.textShadow    = textShadowPtr[0]
    t.textShadowStr = textShadowStrPtr[0]
    t.textShadowColor = { tonumber(textShadowColorArr[0]), tonumber(textShadowColorArr[1]), tonumber(textShadowColorArr[2]) }
    t.textPos       = textPosPtr[0]
    t.textBold      = textBoldPtr[0]
    t.textItalic    = textItalicPtr[0]
    t.textSpacing   = textSpacingPtr[0]
    t.textFont      = textFontPtr[0]
    t.windowOpen    = windowOpen[0]
    t.hideUI        = hideUIPtr[0]
    t.hideUiApps    = UIAPPS.hide[0]
    t.forceCefUi    = UIAPPS.forceCef[0]
    t.noticeSeen    = noticeSeen
    t.view          = UIAPPS.simple and "simple" or "advanced"   -- the window's view (never in presets, never reset)
    t.stopOn        = STOP.on[0]
    t.stopKmh       = STOP.kmh[0]
    t.respawnProtect = DRIVER.protect[0]
    t.blockControls = DRIVER.block[0]
    t.hazards       = DRIVER.hazards[0]
    t.drown         = PASSOUT.drown[0]
    t.drownTime     = PASSOUT.drownTime[0]
    t.drownFadeIn   = PASSOUT.drownFadeIn[0]
    t.drownFadeOut  = PASSOUT.drownFadeOut[0]
    t.drownSoundCut = PASSOUT.drownCut[0]
    t.drownSoundOut = PASSOUT.drownSndOut[0]
    t.drownSoundBack = PASSOUT.drownSndBack[0]
    t.drownPlaySound = PASSOUT.drownPlaySound[0]
    t.drownSound    = ffi.string(PASSOUT.drownSoundBuf)
    t.drownSoundVol = PASSOUT.drownSoundVol[0]
    t.resetLift     = DRIVER.lift[0]
    t.resetLiftTime = DRIVER.liftTime[0]
    t.heartbeat      = SND.heart.on[0]
    t.heartVol       = SND.heart.vol[0]
    t.heartLen       = SND.heart.len[0]
    t.heartRateStart = SND.heart.rateA[0]
    t.heartRateEnd   = SND.heart.rateB[0]
    t.heartPulse     = SND.heart.pulse[0]
    t.heartPulseStr  = SND.heart.str[0]
    t.heartPulseColor = { tonumber(SND.heart.color[0]), tonumber(SND.heart.color[1]), tonumber(SND.heart.color[2]) }
    t.tinnitus       = SND.ring.on[0]
    t.tinnitusVol    = SND.ring.vol[0]
    t.tinnitusLen    = SND.ring.len[0]
    t.tinnitusPitch  = SND.ring.hz[0]
    t.tinnitusWhen   = SND.ring.when[0]
    t.muffle         = SND.muf.on[0]
    t.muffleTime     = SND.muf.len[0]
    local F = SND.fx   -- each death sound's fades (the crash's fade-out keys are soundFade / soundFadeDur)
    t.soundIntercom       = SND.intercom[0]
    t.soundFadeIn         = F.crash.fin[0]
    t.soundFadeInDur      = F.crash.finDur[0]
    t.flipSoundFadeIn     = F.flip.fin[0]
    t.flipSoundFadeInDur  = F.flip.finDur[0]
    t.flipSoundFade       = F.flip.fout[0]
    t.flipSoundFadeDur    = F.flip.foutDur[0]
    t.drownSoundFadeIn    = F.drown.fin[0]
    t.drownSoundFadeInDur = F.drown.finDur[0]
    t.drownSoundFade      = F.drown.fout[0]
    t.drownSoundFadeDur   = F.drown.foutDur[0]
end

local function buildSettings()
    local t = {
            enabled     = enabledPtr[0],
            blackout    = blackoutPtr[0],
            duration    = durationPtr[0],
            fadeIn      = fadeInPtr[0],
            fadeOut     = fadeOutPtr[0],
            threshold   = thresholdPtr[0],
            minSpeed    = minSpeedPtr[0],
            flip        = PASSOUT.on[0],
            flipTime    = PASSOUT.time[0],
            flipFadeIn  = PASSOUT.fadeIn[0],
            flipFadeOut = PASSOUT.fadeOut[0],
            flipPlaySound = PASSOUT.playSound[0],
            flipAngle   = PASSOUT.angle[0],
            injReport   = INJ.on[0],
            injFunny    = INJ.funny[0],
            injSize     = INJ.size[0],
            injTough    = INJ.tough[0],
            injFatal    = INJ.showFatal[0],
            injDeform   = INJ.deform[0],
            injShowDir  = INJ.showDir[0],
            injDelay    = INJ.delay[0],
            injPos      = INJ.pos[0],
            injColor    = { tonumber(INJ.color[0]), tonumber(INJ.color[1]), tonumber(INJ.color[2]) },
            opacity     = opacityPtr[0],
            scale       = scalePtr[0],
            scaleMin    = scaleMinPtr[0],
            scaleMinDark= scaleMinDarkPtr[0],
            scaleFull   = scaleFullPtr[0],
            soundCut    = soundCutPtr[0],
            soundBack   = soundBackPtr[0],
            soundBackAt = soundBackAtPtr[0],
            soundBackFade = soundBackFadePtr[0],
            showText    = showTextPtr[0],
            text        = ffi.string(textBuf),
            sub         = ffi.string(subBuf),
            textSize    = textSizePtr[0],
            textDelay   = textDelayPtr[0],
            color       = { tonumber(colorArr[0]), tonumber(colorArr[1]), tonumber(colorArr[2]) },
            slowmo      = SM.on[0],
            slowmoFactor= SM.factor[0],
            slowmoDur   = SM.dur[0],
            slowScale   = SM.scale[0],
            slowMinDur  = SM.minDur[0],
            slowMinFactor = SM.minFactor[0],
            slowFull    = SM.full[0],
            sound       = soundPtr[0],
            soundVol    = soundVolPtr[0],
            soundFade   = soundFadePtr[0],
            soundFadeDur= soundFadeDurPtr[0],
            soundEvent  = ffi.string(soundEventBuf),
            flipSound   = ffi.string(PASSOUT.soundBuf),
            flipSoundVol = PASSOUT.soundVol[0],
            sections    = sectionOpen,   -- which collapsible headers are expanded
    }
    saveSettings2(t)   -- vignette / damage-vignette / blur / window (split for the upvalue cap)
    return t
end

local function saveSettings()
    pcall(function() jsonWriteFile(SETTINGS_PATH, buildSettings(), true) end)
    SND.preload()   -- a sound picked or switched on: the UI page loads it ahead of a crash
end

-- Snapshot the defaults NOW -- pointers still hold their declared defaults (no settings
-- file has been loaded yet), so "Reset all to defaults" is always exactly correct with
-- no duplicated literals to drift. We DON'T reset the window layout, section state, the
-- first-run notice or the view (those are UI prefs, not effect settings).
local DEFAULT_SETTINGS = {}
pcall(function() DEFAULT_SETTINGS = buildSettings() end)
DEFAULT_SETTINGS.windowOpen = nil
DEFAULT_SETTINGS.sections   = nil
DEFAULT_SETTINGS.noticeSeen = nil
DEFAULT_SETTINGS.view       = nil
DEFAULT_SETTINGS.presets    = nil    -- Reset-to-defaults must not wipe saved presets

-- second half of the loader, split out purely to keep each function's upvalue
-- count under Lua's hard cap of 60 (every setting pointer it touches is an upvalue).
local function loadSettings2(s)
    if s.vignette      ~= nil then vignettePtr[0]      = (s.vignette == true) end
    if s.vignetteAfter ~= nil then vignetteAfterPtr[0] = (s.vignetteAfter == true) end
    if s.vigFadeIn     ~= nil then vigFadeInPtr[0]     = (s.vigFadeIn == true) end
    if s.vigFadeInDur  ~= nil then vigFadeInDurPtr[0]  = math.max(0.0, math.min(5.0, tonumber(s.vigFadeInDur) or 0.5)) end
    if s.vigFadeOut    ~= nil then vigFadeOutPtr[0]    = (s.vigFadeOut == true) end
    if s.vigFadeOutDur ~= nil then vigFadeOutDurPtr[0] = math.max(0.0, math.min(5.0, tonumber(s.vigFadeOutDur) or 0.5)) end
    if type(s.tint) == "table" and #s.tint >= 3 then
        for i = 0, 2 do
            local v = tonumber(s.tint[i + 1]) or 0
            tintArr[i] = im.Float(math.max(0.0, math.min(1.0, v)))
        end
    end
    if s.dmgVig     ~= nil then DVIG.on[0]     = (s.dmgVig == true) end
    if s.dmgVigMax  ~= nil then DVIG.max[0]  = math.max(0.1, math.min(1.0, tonumber(s.dmgVigMax) or 0.7)) end
    if s.dmgVigCover~= nil then DVIG.cover[0]= math.max(0.0, math.min(1.0, tonumber(s.dmgVigCover) or 0.7)) end
    if s.dmgVigSoft ~= nil then DVIG.soft[0] = math.max(0.0, math.min(1.0, tonumber(s.dmgVigSoft) or 0.6)) end
    if s.dmgVigFull ~= nil then DVIG.full[0] = math.max(1000.0, math.min(300000.0, tonumber(s.dmgVigFull) or 40000)) end
    if s.dmgVigFade ~= nil then DVIG.fade[0] = math.max(0.2, math.min(5.0, tonumber(s.dmgVigFade) or 1.5)) end
    if type(s.dmgVigColor) == "table" and #s.dmgVigColor >= 3 then
        for i = 0, 2 do
            local v = tonumber(s.dmgVigColor[i + 1]) or 0
            DVIG.color[i] = im.Float(math.max(0.0, math.min(1.0, v)))
        end
    end
    if s.blur     ~= nil then BLUR.on[0]     = (s.blur == true) end
    if s.blurAmt  ~= nil then BLUR.amt[0]  = math.max(0.05, math.min(1.0, tonumber(s.blurAmt) or 0.8)) end
    if s.blurDur  ~= nil then BLUR.dur[0]  = math.max(0.1, math.min(8.0, tonumber(s.blurDur) or 1.2)) end
    if s.blurTrig ~= nil then BLUR.trig[0] = math.max(1000.0, math.min(300000.0, tonumber(s.blurTrig) or 30000)) end
    if s.blurFadeIn     ~= nil then BLUR.fadeIn[0]     = (s.blurFadeIn == true) end
    if s.blurFadeInDur  ~= nil then BLUR.fadeInDur[0]  = math.max(0.0, math.min(5.0, tonumber(s.blurFadeInDur) or 0.4)) end
    if s.blurFadeOut    ~= nil then BLUR.fadeOut[0]    = (s.blurFadeOut == true) end
    if s.blurFadeOutDur ~= nil then BLUR.fadeOutDur[0] = math.max(0.0, math.min(5.0, tonumber(s.blurFadeOutDur) or 0.6)) end
    if s.recoveryBlur    ~= nil then recoveryBlurPtr[0]    = (s.recoveryBlur == true) end
    if s.recoveryBlurAmt ~= nil then recoveryBlurAmtPtr[0] = math.max(0.05, math.min(1.0, tonumber(s.recoveryBlurAmt) or 0.8)) end
    if s.recoveryBlurDur ~= nil then recoveryBlurDurPtr[0] = math.max(0.1, math.min(8.0, tonumber(s.recoveryBlurDur) or 1.5)) end
    if type(s.subColor) == "table" and #s.subColor >= 3 then
        for i = 0, 2 do subColorArr[i] = im.Float(math.max(0.0, math.min(1.0, tonumber(s.subColor[i + 1]) or 0))) end
    end
    if s.subSize    ~= nil then subSizePtr[0]    = math.max(10.0, math.min(200.0, tonumber(s.subSize) or 36)) end
    if s.textShadow ~= nil then textShadowPtr[0] = (s.textShadow == true) end
    if s.textShadowStr ~= nil then textShadowStrPtr[0] = math.max(0.0, math.min(1.0, tonumber(s.textShadowStr) or 0.05)) end
    if type(s.textShadowColor) == "table" and #s.textShadowColor >= 3 then
        for i = 0, 2 do textShadowColorArr[i] = im.Float(math.max(0.0, math.min(1.0, tonumber(s.textShadowColor[i + 1]) or 0))) end
    end
    if s.textPos    ~= nil then textPosPtr[0]    = math.max(0, math.min(2, math.floor(tonumber(s.textPos) or 1))) end
    if s.textBold   ~= nil then textBoldPtr[0]   = (s.textBold == true) end
    if s.textItalic ~= nil then textItalicPtr[0] = (s.textItalic == true) end
    if s.textSpacing ~= nil then textSpacingPtr[0] = math.max(0.0, math.min(40.0, tonumber(s.textSpacing) or 8)) end
    if s.textFont   ~= nil then textFontPtr[0]   = math.max(0, math.min(#FONTS - 1, math.floor(tonumber(s.textFont) or 0))) end
    if s.windowOpen ~= nil then windowOpen[0]  = (s.windowOpen == true) end
    if s.hideUI     ~= nil then hideUIPtr[0]   = (s.hideUI == true) end
    if s.hideUiApps ~= nil then UIAPPS.hide[0] = (s.hideUiApps == true) end
    if s.forceCefUi ~= nil then UIAPPS.forceCef[0] = (s.forceCefUi == true) end
    if s.noticeSeen ~= nil then noticeSeen     = (s.noticeSeen == true) end
    if s.stopOn     ~= nil then STOP.on[0]     = (s.stopOn == true) end
    if s.stopKmh    ~= nil then STOP.kmh[0]    = math.max(5.0, math.min(150.0, tonumber(s.stopKmh) or 25.0)) end
    if s.respawnProtect ~= nil then DRIVER.protect[0] = math.max(0.0, math.min(30.0, tonumber(s.respawnProtect) or 3.0)) end
    if s.blockControls  ~= nil then DRIVER.block[0]   = (s.blockControls == true) end
    if s.hazards        ~= nil then DRIVER.hazards[0] = (s.hazards == true) end
    if s.drown          ~= nil then PASSOUT.drown[0]  = (s.drown == true) end
    if s.drownTime      ~= nil then PASSOUT.drownTime[0] = math.max(1.0, math.min(30.0, tonumber(s.drownTime) or 5.0)) end
    if s.drownFadeIn    ~= nil then PASSOUT.drownFadeIn[0]  = math.max(0.0, math.min(10.0, tonumber(s.drownFadeIn) or 3.0)) end
    if s.drownFadeOut   ~= nil then PASSOUT.drownFadeOut[0] = math.max(0.0, math.min(5.0, tonumber(s.drownFadeOut) or 1.2)) end
    if s.drownSoundCut  ~= nil then PASSOUT.drownCut[0]     = (s.drownSoundCut == true) end
    if s.drownSoundOut  ~= nil then PASSOUT.drownSndOut[0]  = math.max(0.0, math.min(5.0, tonumber(s.drownSoundOut) or 3.0)) end
    if s.drownSoundBack ~= nil then PASSOUT.drownSndBack[0] = math.max(0.0, math.min(5.0, tonumber(s.drownSoundBack) or 0.8)) end
    if s.drownPlaySound ~= nil then PASSOUT.drownPlaySound[0] = (s.drownPlaySound == true) end
    if s.drownSound     ~= nil then setBuf(PASSOUT.drownSoundBuf, EVENT_CAP, s.drownSound) end
    if s.drownSoundVol  ~= nil then PASSOUT.drownSoundVol[0] = math.max(0.0, math.min(3.0, tonumber(s.drownSoundVol) or 1.0)) end
    if s.resetLift      ~= nil then DRIVER.lift[0]          = (s.resetLift == true) end
    if s.resetLiftTime  ~= nil then DRIVER.liftTime[0]      = math.max(0.1, math.min(5.0, tonumber(s.resetLiftTime) or 1.0)) end
    local H, R = SND.heart, SND.ring
    if s.heartbeat      ~= nil then H.on[0]    = (s.heartbeat == true) end
    if s.heartVol       ~= nil then H.vol[0]   = math.max(0.0, math.min(1.0, tonumber(s.heartVol) or 0.6)) end
    if s.heartLen       ~= nil then H.len[0]   = math.max(1.0, math.min(20.0, tonumber(s.heartLen) or 6.0)) end
    if s.heartRateStart ~= nil then H.rateA[0] = math.max(40.0, math.min(200.0, tonumber(s.heartRateStart) or 140.0)) end
    if s.heartRateEnd   ~= nil then H.rateB[0] = math.max(40.0, math.min(200.0, tonumber(s.heartRateEnd) or 70.0)) end
    if s.heartPulse     ~= nil then H.pulse[0] = (s.heartPulse == true) end
    if s.heartPulseStr  ~= nil then H.str[0]   = math.max(0.05, math.min(1.0, tonumber(s.heartPulseStr) or 0.5)) end
    if type(s.heartPulseColor) == "table" and #s.heartPulseColor >= 3 then
        for i = 0, 2 do H.color[i] = im.Float(math.max(0.0, math.min(1.0, tonumber(s.heartPulseColor[i + 1]) or 0))) end
    end
    if s.tinnitus       ~= nil then R.on[0]    = (s.tinnitus == true) end
    if s.tinnitusVol    ~= nil then R.vol[0]   = math.max(0.0, math.min(1.0, tonumber(s.tinnitusVol) or 0.4)) end   -- the cap: 1.0 = RING_MAX
    if s.tinnitusLen    ~= nil then R.len[0]   = math.max(0.5, math.min(15.0, tonumber(s.tinnitusLen) or 3.0)) end
    if s.tinnitusPitch  ~= nil then R.hz[0]    = math.max(1000.0, math.min(8000.0, tonumber(s.tinnitusPitch) or 3500.0)) end
    -- ('tinnitusLate', 'tinnitusWake' and 'muffleStrength' keys from 1.0.6 test builds are ignored)
    if s.tinnitusWhen   ~= nil then R.when[0]  = math.max(0, math.min(2, math.floor(tonumber(s.tinnitusWhen) or 0))) end
    local U = SND.muf
    if s.muffle         ~= nil then U.on[0]    = (s.muffle == true) end
    if s.muffleTime     ~= nil then U.len[0]   = math.max(0.5, math.min(20.0, tonumber(s.muffleTime) or 4.0)) end
    local F = SND.fx
    if s.soundIntercom       ~= nil then SND.intercom[0]    = (s.soundIntercom == true) end
    if s.soundFadeIn         ~= nil then F.crash.fin[0]     = (s.soundFadeIn == true) end
    if s.soundFadeInDur      ~= nil then F.crash.finDur[0]  = math.max(0.1, math.min(10.0, tonumber(s.soundFadeInDur) or 1.0)) end
    if s.flipSoundFadeIn     ~= nil then F.flip.fin[0]      = (s.flipSoundFadeIn == true) end
    if s.flipSoundFadeInDur  ~= nil then F.flip.finDur[0]   = math.max(0.1, math.min(10.0, tonumber(s.flipSoundFadeInDur) or 1.0)) end
    if s.flipSoundFade       ~= nil then F.flip.fout[0]     = (s.flipSoundFade == true) end
    if s.flipSoundFadeDur    ~= nil then F.flip.foutDur[0]  = math.max(0.1, math.min(10.0, tonumber(s.flipSoundFadeDur) or 1.0)) end
    if s.drownSoundFadeIn    ~= nil then F.drown.fin[0]     = (s.drownSoundFadeIn == true) end
    if s.drownSoundFadeInDur ~= nil then F.drown.finDur[0]  = math.max(0.1, math.min(10.0, tonumber(s.drownSoundFadeInDur) or 1.0)) end
    if s.drownSoundFade      ~= nil then F.drown.fout[0]    = (s.drownSoundFade == true) end
    if s.drownSoundFadeDur   ~= nil then F.drown.foutDur[0] = math.max(0.1, math.min(10.0, tonumber(s.drownSoundFadeDur) or 1.0)) end
    -- A file from before the pass-out and drowning sounds had their own fade-out (1.0.5 and
    -- older) has the one Fade out setting: it goes for all three sounds, so fading out by
    -- default (new in 1.0.6) changes nothing for a player who already has settings.
    if s.soundFade ~= nil then
        if s.flipSoundFade      == nil then F.flip.fout[0]     = F.crash.fout[0] end
        if s.flipSoundFadeDur   == nil then F.flip.foutDur[0]  = F.crash.foutDur[0] end
        if s.drownSoundFade     == nil then F.drown.fout[0]    = F.crash.fout[0] end
        if s.drownSoundFadeDur  == nil then F.drown.foutDur[0] = F.crash.foutDur[0] end
    end
    -- one-time migration: presets used to live in settings.json; move each to its own file
    -- in Presets/, then re-save settings.json (buildSettings no longer includes them, so the
    -- old `presets` key is dropped). Guarded on fileExists so it never clobbers a newer file.
    if type(s.presets) == "table" and next(s.presets) then
        ensurePresetDir()
        for name, data in pairs(s.presets) do
            if type(name) == "string" and type(data) == "table" then
                pcall(function() if not (FS and FS:fileExists(presetPath(name))) then jsonWriteFile(presetPath(name), data, true) end end)
            end
        end
        pcall(function() jsonWriteFile(SETTINGS_PATH, buildSettings(), true) end)
    end
end

-- Loads settings from `sIn` if given (used by Reset-to-defaults), else from disk.
local function loadSettings(sIn)
    pcall(function()
        local s = sIn or jsonReadFile(SETTINGS_PATH)
        if type(s) ~= "table" then return end
        -- the window's view comes from settings.json only (a preset or Reset all to defaults never
        -- changes it); a file without it is from before the views (1.0.5 or older): Advanced
        if not sIn then UIAPPS.simple = (s.view == "simple") end
        if s.enabled   ~= nil then enabledPtr[0]   = (s.enabled == true) end
        if s.blackout  ~= nil then blackoutPtr[0]  = (s.blackout == true) end
        if s.duration  ~= nil then durationPtr[0]  = math.max(0.5, math.min(15.0, tonumber(s.duration) or 4.0)) end
        if s.fadeIn    ~= nil then fadeInPtr[0]    = math.max(0.0, math.min(3.0,  tonumber(s.fadeIn)  or 0.12)) end
        if s.fadeOut   ~= nil then fadeOutPtr[0]   = math.max(0.0, math.min(5.0,  tonumber(s.fadeOut) or 0.9)) end
        if s.threshold ~= nil then thresholdPtr[0] = math.max(500.0, math.min(500000.0, tonumber(s.threshold) or 90000)) end
        if s.minSpeed  ~= nil then minSpeedPtr[0]  = math.max(0.0, math.min(150.0, tonumber(s.minSpeed) or 5.0)) end
        if s.flip      ~= nil then PASSOUT.on[0]      = (s.flip == true) end
        if s.flipTime  ~= nil then PASSOUT.time[0]  = math.max(1.0, math.min(30.0, tonumber(s.flipTime) or 13.5)) end
        if s.flipFadeIn  ~= nil then PASSOUT.fadeIn[0]  = math.max(0.0, math.min(5.0, tonumber(s.flipFadeIn)  or 1.5)) end
        if s.flipFadeOut ~= nil then PASSOUT.fadeOut[0] = math.max(0.0, math.min(5.0, tonumber(s.flipFadeOut) or 1.2)) end
        if s.flipPlaySound ~= nil then PASSOUT.playSound[0] = (s.flipPlaySound == true) end
        if s.flipAngle    ~= nil then PASSOUT.angle[0]     = math.max(90.0, math.min(170.0, tonumber(s.flipAngle) or 120.0)) end
        if s.injReport    ~= nil then INJ.on[0]    = (s.injReport == true) end
        if s.injFunny     ~= nil then INJ.funny[0] = (s.injFunny == true) end
        if s.injSize      ~= nil then INJ.size[0]  = math.max(10.0, math.min(60.0, tonumber(s.injSize) or 26.0)) end
        if s.injTough     ~= nil then INJ.tough[0] = math.max(0.5, math.min(2.0, tonumber(s.injTough) or 1.0)) end
        if s.injFatal     ~= nil then INJ.showFatal[0] = (s.injFatal == true) end
        if s.injDeform    ~= nil then INJ.deform[0] = (s.injDeform == true) end
        if s.injShowDir   ~= nil then INJ.showDir[0] = (s.injShowDir == true) end
        if s.injDelay     ~= nil then INJ.delay[0] = math.max(0.3, math.min(6.0, tonumber(s.injDelay) or 0.7)) end
        if s.injPos       ~= nil then INJ.pos[0]   = math.max(0, math.min(3, math.floor(tonumber(s.injPos) or 0))) end
        if type(s.injColor) == "table" and #s.injColor >= 3 then
            for i = 0, 2 do INJ.color[i] = im.Float(math.max(0.0, math.min(1.0, tonumber(s.injColor[i + 1]) or 0))) end
        end
        if s.opacity   ~= nil then opacityPtr[0]   = math.max(0.3, math.min(1.0,  tonumber(s.opacity)  or 1.0)) end
        if s.scale       ~= nil then scalePtr[0]        = (s.scale == true) end
        if s.scaleMin    ~= nil then scaleMinPtr[0]     = math.max(0.1, math.min(15.0, tonumber(s.scaleMin) or 1.5)) end
        if s.scaleMinDark~= nil then scaleMinDarkPtr[0] = math.max(0.1, math.min(1.0, tonumber(s.scaleMinDark) or 0.5)) end
        if s.scaleFull   ~= nil then scaleFullPtr[0]    = math.max(1000.0, math.min(500000.0, tonumber(s.scaleFull) or 200000)) end
        if s.soundCut  ~= nil then soundCutPtr[0]  = (s.soundCut == true) end
        if s.soundBack ~= nil then soundBackPtr[0] = (s.soundBack == true) end
        if s.soundBackAt ~= nil then soundBackAtPtr[0] = math.max(0.1, math.min(8.0, tonumber(s.soundBackAt) or 1.5)) end
        if s.soundBackFade ~= nil then soundBackFadePtr[0] = math.max(0.0, math.min(5.0, tonumber(s.soundBackFade) or 0.8)) end
        if s.showText  ~= nil then showTextPtr[0]  = (s.showText == true) end
        if s.text      ~= nil then setBuf(textBuf, TEXT_CAP, s.text) end
        if s.sub       ~= nil then setBuf(subBuf,  SUB_CAP,  s.sub)  end
        if s.textSize  ~= nil then textSizePtr[0]  = math.max(20.0, math.min(240.0, tonumber(s.textSize) or 88)) end
        if s.textDelay ~= nil then textDelayPtr[0] = math.max(0.0, math.min(3.0, tonumber(s.textDelay) or 0.26)) end
        if type(s.color) == "table" and #s.color >= 3 then
            for i = 0, 2 do
                local v = tonumber(s.color[i + 1]) or 0
                colorArr[i] = im.Float(math.max(0.0, math.min(1.0, v)))
            end
        end
        if s.slowmo       ~= nil then SM.on[0]        = (s.slowmo == true) end
        if s.slowmoFactor ~= nil then SM.factor[0]    = math.max(0.05, math.min(1.0, tonumber(s.slowmoFactor) or 0.3)) end
        if s.slowmoDur    ~= nil then SM.dur[0]       = math.max(0.0, math.min(10.0, tonumber(s.slowmoDur) or 2.0)) end
        if s.slowScale    ~= nil then SM.scale[0]     = (s.slowScale == true) end
        if s.slowMinDur   ~= nil then SM.minDur[0]    = math.max(0.0, math.min(10.0, tonumber(s.slowMinDur) or 0.5)) end
        if s.slowMinFactor~= nil then SM.minFactor[0] = math.max(0.05, math.min(1.0, tonumber(s.slowMinFactor) or 0.6)) end
        if s.slowFull     ~= nil then SM.full[0]      = math.max(1000.0, math.min(500000.0, tonumber(s.slowFull) or 200000)) end
        if s.sound        ~= nil then soundPtr[0]        = (s.sound == true) end
        if s.soundVol     ~= nil then soundVolPtr[0]     = math.max(0.0, math.min(3.0, tonumber(s.soundVol) or 1.0)) end
        if s.soundFade    ~= nil then soundFadePtr[0]    = (s.soundFade == true) end
        if s.soundFadeDur ~= nil then soundFadeDurPtr[0] = math.max(0.1, math.min(10.0, tonumber(s.soundFadeDur) or 1.0)) end
        if s.soundEvent   ~= nil then setBuf(soundEventBuf, EVENT_CAP, s.soundEvent) end
        if s.flipSound    ~= nil then setBuf(PASSOUT.soundBuf, EVENT_CAP, s.flipSound) end
        if s.flipSoundVol ~= nil then PASSOUT.soundVol[0] = math.max(0.0, math.min(3.0, tonumber(s.flipSoundVol) or 1.0)) end
        if type(s.sections) == "table" then
            for k, v in pairs(s.sections) do
                if type(k) == "string" then sectionOpen[k] = (v == true) end
            end
            -- renamed in 1.0.6: keeps the open/closed state 1.0.5 saved under the old name
            local was = sectionOpen["Damage vignette (any crash)"]
            if was ~= nil then
                if sectionOpen["Damage flash (any crash)"] == nil then sectionOpen["Damage flash (any crash)"] = was end
                sectionOpen["Damage vignette (any crash)"] = nil
            end
        end
        loadSettings2(s)   -- vignette / damage-vignette / blur / window (split for the upvalue cap)
    end)
end

-- Reset every effect/tuning setting to its default (routes the defaults snapshot back
-- through the same clamping load logic), then persist. Leaves window/section/notice as-is.
local function resetAllDefaults()
    loadSettings(DEFAULT_SETTINGS)
    saveSettings()
end

-- Presets: snapshot the current EFFECT settings under a name, then load/switch between them.
-- Never in a preset: the window's own state (open, sections, the notice, the view) and your
-- own setup: Enabled, the three window options at the top and the intercom switch, so a preset
-- someone else made can't switch the mod off or move your death sounds to the intercom.
local function capturePreset()
    local t = buildSettings()
    t.presets = nil; t.windowOpen = nil; t.sections = nil; t.noticeSeen = nil; t.view = nil
    t.enabled = nil; t.hideUI = nil; t.hideUiApps = nil; t.forceCefUi = nil; t.soundIntercom = nil
    return t
end
local function savePreset(name)
    name = name and tostring(name):match("^%s*(.-)%s*$") or ""
    if name == "" then return end
    ensurePresetDir()
    pcall(function() jsonWriteFile(presetPath(name), capturePreset(), true) end)
    UIAPPS.note = nil
    refreshPresets()
end
local function loadPreset(name)
    -- the file is read only now: one that isn't valid JSON (half-copied, a typo) says so under
    -- the presets dropdown, and the game logs its two lines about it just this once
    local p
    if presets[name] then pcall(function() p = jsonReadFile(presets[name]) end) end
    if type(p) ~= "table" then
        UIAPPS.note, UIAPPS.noteFor = "Couldn't read this preset: " .. tostring(name), name
        return
    end
    UIAPPS.note = nil
    -- a preset saved before 1.0.6 still has your own setup in it: that stays as you have it. So
    -- does the window's own state, which only a settings.json copied in as a preset has.
    p.enabled = nil; p.hideUI = nil; p.hideUiApps = nil; p.forceCefUi = nil; p.soundIntercom = nil
    p.windowOpen = nil; p.sections = nil; p.noticeSeen = nil
    loadSettings(p)     -- applies the preset's effect settings; leaves window/etc. alone
    saveSettings()
end
local function deletePreset(name)
    pcall(function() if FS then FS:removeFile(presetPath(name)) end end)
    refreshPresets()
end

--------------------------------------------------------------------------------
-- BLACKOUT + TOAST OVERLAY  (injected once, then driven by JS calls)
--------------------------------------------------------------------------------
local uiInstalled = false

local OVERLAY_JS = [==[
(function(){
  if(window.__DeathScreen) return;
  var ds = window.__DeathScreen = {};
  var overlay=null, vig=null, txt=null, sub=null, inj=null, dmgVig=null, timers=[], toastEl=null, toastT=null, warmEl=null;
  /* outT = a timed blackout's fade-out timers, kept apart so ds.hold() can cancel just those */
  var outT=[];
  function clearTimers(){ for(var i=0;i<timers.length;i++){clearTimeout(timers[i]);} timers=[]; for(var j=0;j<outT.length;j++){clearTimeout(outT[j]);} outT=[]; }
  function hexRgba(h,a){ h=(''+h).replace('#',''); if(h.length===3){h=h[0]+h[0]+h[1]+h[1]+h[2]+h[2];} var n=parseInt(h,16)||0; return 'rgba('+((n>>16)&255)+','+((n>>8)&255)+','+(n&255)+','+a+')'; }
  function ensure(){
    /* damage vignette lives BELOW the blackout overlay and independent of it */
    if(!dmgVig || !document.body.contains(dmgVig)){
      dmgVig=document.createElement('div'); dmgVig.id='dsDmgVig';
      dmgVig.style.cssText='position:fixed;left:0;top:0;width:100vw;height:100vh;'
        +'pointer-events:none;opacity:0;z-index:2147483590;transition:opacity .1s linear;';
      document.body.appendChild(dmgVig);
    }
    if(overlay && document.body.contains(overlay)) return;
    overlay=document.createElement('div');
    overlay.id='dsOverlay';
    overlay.style.cssText='position:fixed;left:0;top:0;width:100vw;height:100vh;'
      +'background:#000;opacity:0;z-index:2147483600;pointer-events:none;'
      +'display:flex;flex-direction:column;align-items:center;justify-content:center;'
      +"font-family:'Segoe UI',Roboto,Arial,sans-serif;transition:opacity .12s linear;";
    /* separate vignette layer on top of the black, so it can fade in on its own beat */
    vig=document.createElement('div'); vig.id='dsVig';
    vig.style.cssText='position:absolute;left:0;top:0;right:0;bottom:0;'
      +'opacity:0;pointer-events:none;transition:opacity .5s ease;';
    txt=document.createElement('div'); txt.id='dsText';
    txt.style.cssText='color:#c9302c;font-size:88px;font-weight:800;letter-spacing:8px;'
      +'text-shadow:0 6px 30px rgba(0,0,0,.9);opacity:0;transition:opacity .45s ease;text-align:center;position:relative;';
    sub=document.createElement('div'); sub.id='dsSub';
    sub.style.cssText='color:#dfe3e6;font-size:24px;font-weight:600;margin-top:12px;'
      +'opacity:0;transition:opacity .45s ease;text-align:center;position:relative;';
    inj=document.createElement('div'); inj.id='dsInj';
    /* Anchored at the bottom and OUT of the message's flex flow (position:absolute), so the
       centered message NEVER shifts when the (async) injury report fades in a beat later.
       Subtle dark card keeps it readable when it floats over live gameplay (no blackout). */
    inj.style.cssText='position:absolute;left:50%;bottom:7vh;transform:translateX(-50%);max-width:90vw;'
      +'color:#e8b4b4;font-size:26px;font-weight:600;line-height:1.55;text-align:center;'
      +'opacity:0;transition:opacity .5s ease;'
      +'background:rgba(8,0,0,.55);padding:14px 30px;border-radius:12px;'
      +'border:1px solid rgba(255,110,110,.14);box-shadow:0 8px 40px rgba(0,0,0,.5);';
    overlay.appendChild(vig); overlay.appendChild(txt); overlay.appendChild(sub); overlay.appendChild(inj);
    document.body.appendChild(overlay);
    /* Force every custom message font to fully LOAD AND LAY OUT by rendering hidden
       sample text in each one, kept permanently offscreen. This is more reliable than
       document.fonts.load (whose promise can resolve before the font is usable for
       layout), so the visible message never renders in a fallback and then swaps/resizes. */
    try{
      if(!warmEl){
        warmEl=document.createElement('div'); warmEl.id='dsWarm';
        warmEl.style.cssText='position:fixed;left:-99999px;top:0;opacity:0;pointer-events:none;white-space:nowrap;';
        ['Digital','Squada One','Play','Roboto Condensed','News Cycle','Overpass','Impact','Arial Black'].forEach(function(f){
          var s=document.createElement('span');
          s.style.cssText="font-family:'"+f+"';font-size:120px;font-weight:800;font-style:italic;";
          s.textContent='WASTEDwasted 0123';
          warmEl.appendChild(s);
        });
        document.body.appendChild(warmEl);
      }
    }catch(e){}
  }
  ds.show=function(o){
    o=o||{}; ensure(); clearTimers();
    /* ==null (not ||) so an explicit 0 stays 0 -- 0||120 would be 120, breaking an instant blackout */
    var fadeIn=(o.fadeInMs==null?120:o.fadeInMs), hold=(o.holdMs==null?4000:o.holdMs), fadeOut=(o.fadeOutMs==null?900:o.fadeOutMs);
    var bg=(o.bg==null?1:o.bg);
    overlay.style.background='rgba(0,0,0,'+bg+')';
    overlay.style.transition='opacity '+(fadeIn/1000)+'s linear';
    /* vignette layer: tinted edges over the black; fades in on its own delay */
    if(o.vignette){
      vig.style.background='radial-gradient(ellipse at center, rgba(0,0,0,0) 38%, '+hexRgba(o.tint||'#5a0000',bg)+' 128%)';
      vig.style.transition='none'; vig.style.opacity='0';
    } else {
      vig.style.transition='none'; vig.style.opacity='0'; vig.style.background='';
    }
    /* prime the message hidden + slightly enlarged; revealed AFTER the screen is black */
    txt.textContent=o.text||''; sub.textContent=o.sub||'';
    txt.style.color=o.textColor||'#c1121f';
    if(o.textSize){ txt.style.fontSize=o.textSize+'px'; }
    if(o.font){ overlay.style.fontFamily=o.font; }   /* txt + sub inherit it (fonts are pre-warmed on level load) */
    sub.style.color=o.subColor||'#dfe3e6';
    if(o.subSize){ sub.style.fontSize=o.subSize+'px'; }
    /* font: title carries the weight + letter spacing, both share italic */
    var w=(o.bold===false)?'400':'800', st=o.italic?'italic':'normal';
    txt.style.fontWeight=w; txt.style.fontStyle=st;
    txt.style.letterSpacing=(o.spacing==null?8:o.spacing)+'px'; sub.style.fontStyle=st;
    /* shadow / glow (symmetric halo, doubles as a readability shadow) */
    var sh='none';
    if(o.shadow){ var sc=hexRgba(o.shadowColor||'#000000',0.92), b=Math.round(6+(o.shadowStr==null?0.6:o.shadowStr)*46); sh='0 0 '+b+'px '+sc+', 0 0 '+Math.round(b*0.5)+'px '+sc; }
    txt.style.textShadow=sh; sub.style.textShadow=sh;
    /* vertical position: 0 top, 1 centre, 2 bottom */
    var p=(o.pos==null?1:o.pos);
    overlay.style.justifyContent=(p===0?'flex-start':(p===2?'flex-end':'center'));
    overlay.style.paddingTop=(p===0?'12vh':'0'); overlay.style.paddingBottom=(p===2?'12vh':'0');
    txt.style.transition='none'; sub.style.transition='none';
    txt.style.opacity='0'; sub.style.opacity='0';
    txt.style.transform='none'; sub.style.transform='none';   /* no scale/slide = no resize/move; clean fade only */
    /* injury report is populated ASYNC (after the deform query) via ds.showInjuries; prime hidden.
       With a message: anchor it at the bottom (out of the message's way, so it can't shift it).
       Without a message: it's the only thing on screen, so centre it. */
    inj.style.transition='none'; inj.style.opacity='0'; inj.innerHTML='';
    /* injury report position: 0 auto, 1 top, 2 centre, 3 bottom.
       AUTO = put it wherever the MESSAGE isn't, resolved to a concrete spot below.
       No message -> centre it (it's the only thing on screen). Message at the bottom
       -> go to the TOP: the old rule always used bottom:7vh, which sits directly under
       a bottom-anchored message (12vh) and grows upward into it = guaranteed overlap.
       Message at top/centre -> the bottom is clear. Never MOVES the message (the report
       is position:absolute, out of the flex flow) so it can't shift it like it used to. */
    var ip=(o.injPos==null?0:o.injPos);
    if(ip===0){
      if(!(o.text||o.sub)) ip=2;
      else ip=((o.pos==null?1:o.pos)===2)?1:3;
    }
    if(ip===1){ inj.style.top='9vh'; inj.style.bottom=''; inj.style.transform='translateX(-50%)'; }
    else if(ip===2){ inj.style.top='50%'; inj.style.bottom=''; inj.style.transform='translate(-50%,-50%)'; }
    else { inj.style.top=''; inj.style.bottom='7vh'; inj.style.transform='translateX(-50%)'; }
    void overlay.offsetWidth;              /* force reflow so the fade-in + resets apply */
    overlay.style.opacity='1';
    if(o.vignette){
      var vdelay=(o.vignetteAfterMs==null?0:o.vignetteAfterMs);  /* 0 = with the black */
      var vfin=Math.min((o.vigFadeInMs==null?0:o.vigFadeInMs), hold)/1000;  /* 0 = snap on */
      timers.push(setTimeout(function(){ vig.style.transition='opacity '+vfin+'s ease'; vig.style.opacity='1'; }, vdelay));
      /* Fade the vignette out so it FINISHES exactly as the black hold ends -- it's
         a child of the black overlay, so it must fade while the overlay is still
         solid or the overlay's own fade would hide it. Length is capped to the
         visible window (i.e. the blackout length). 0 = snap off at the end. */
      var visStart=vdelay+(o.vigFadeInMs||0), visEnd=fadeIn+hold;
      var vfoutMs=Math.min((o.vigFadeOutMs==null?0:o.vigFadeOutMs), Math.max(0, visEnd-visStart));
      /* a held passout keeps the vignette up until ds.release(); only auto-fade it for a timed blackout */
      if(!o.hold){ outT.push(setTimeout(function(){ vig.style.transition='opacity '+(vfoutMs/1000)+'s ease'; vig.style.opacity='0'; }, visEnd-vfoutMs)); }
    }
    if(o.text||o.sub){
      var delay=fadeIn+(o.textDelayMs==null?260:o.textDelayMs);  /* GTA-style beat after black */
      timers.push(setTimeout(function(){
        txt.style.transition='opacity .45s ease';   /* opacity only -- text stays at its final size/position */
        sub.style.transition='opacity .5s ease .12s';
        if(o.text){ txt.style.opacity='1'; }
        if(o.sub){ sub.style.opacity='.9'; }
      }, delay));
    }
    /* o.hold = keep the black up indefinitely (passed-out upside down); ds.release()
       ends it. Otherwise schedule the normal auto fade-out. */
    if(!o.hold){
      outT.push(setTimeout(function(){
        overlay.style.transition='opacity '+(fadeOut/1000)+'s ease';
        overlay.style.opacity='0';   /* vignette already handled its own fade-out above */
        txt.style.opacity='0'; sub.style.opacity='0'; inj.style.opacity='0';
      }, fadeIn+hold));
    }
  };
  /* injuries arrive AFTER the deform query (async), so they get their own reveal call */
  ds.showInjuries=function(injuries, injSize, injColor, revealMs){
    if(!inj || !injuries || !injuries.length) return;
    inj.style.fontSize=(injSize||26)+'px';
    inj.style.color=injColor||'#e8b4b4';
    var ih='<div style="font-size:.62em;letter-spacing:4px;opacity:.7;font-weight:700;margin-bottom:8px">INJURY REPORT</div>';
    for(var i=0;i<injuries.length;i++){ ih+='<div>'+injuries[i]+'</div>'; }
    inj.innerHTML=ih;
    inj.style.transition='none'; inj.style.opacity='0';
    void inj.offsetWidth;
    /* Collision nudge. Measured HERE because this is the first moment the report's real
       height is known (content is in, layout is settled, opacity 0 doesn't affect layout).
       If the report would land on the message, slide it clear -- down if there's room,
       otherwise up. Only the REPORT moves: it's position:absolute and out of the flex
       flow, so the message can never be shifted by this (that was the 1.0.2 bug).
       Runs for every placement, not just the fixed ones, so even Auto stays clear when a
       huge message font makes the text taller than its lane. try/catch = worst case we
       simply keep the placement we already had. */
    try{
      var mTop=null, mBot=null;
      [txt,sub].forEach(function(el){
        if(!el || !el.textContent) return;
        var r=el.getBoundingClientRect();
        if(!r.height) return;
        mTop=(mTop===null)?r.top:Math.min(mTop,r.top);
        mBot=(mBot===null)?r.bottom:Math.max(mBot,r.bottom);
      });
      if(mTop!==null){
        var ir=inj.getBoundingClientRect(), gap=28, vh=window.innerHeight;
        if(ir.top < mBot+gap && ir.bottom+gap > mTop){          /* they collide */
          var below=mBot+gap;
          var y=(below+ir.height<=vh-16) ? below                /* prefer just under it */
                                         : Math.max(16, mTop-gap-ir.height);  /* else above */
          inj.style.top=y+'px'; inj.style.bottom=''; inj.style.transform='translateX(-50%)';
        }
      }
    }catch(e){}
    timers.push(setTimeout(function(){ inj.style.transition='opacity .5s ease'; inj.style.opacity='.92'; }, (revealMs==null?200:revealMs)));
  };
  /* release a held blackout: fade everything back out over fadeOutMs */
  ds.release=function(fadeOutMs){
    clearTimers();
    var fo=(fadeOutMs==null?900:fadeOutMs)/1000;
    if(overlay){ overlay.style.transition='opacity '+fo+'s ease'; overlay.style.opacity='0'; }
    if(vig){ vig.style.transition='opacity '+fo+'s ease'; vig.style.opacity='0'; }
    if(txt)txt.style.opacity='0'; if(sub)sub.style.opacity='0'; if(inj)inj.style.opacity='0';
  };
  /* keep a TIMED blackout up (it became the drowning blackout): cancel its fade-out, and
     if that already began, bring the black (and vignette) back; ds.release() ends it */
  ds.hold=function(){
    for(var i=0;i<outT.length;i++){clearTimeout(outT[i]);} outT=[];
    if(overlay){ overlay.style.transition='opacity .3s linear'; overlay.style.opacity='1'; }
    if(vig&&vig.style.background){ vig.style.transition='opacity .3s ease'; vig.style.opacity='1'; }
  };
  /* clear it (reset / recover, level end): ms > 0 = lift the black over ms (the message and
     vignette go with it), otherwise at once. Sets its own speed: without that the black
     kept the last fade's (a drowning's 3 s fade to black made a reset lift slowly). */
  ds.hide=function(ms){ clearTimers(); if(!overlay) return;
    if(ms>0){ overlay.style.transition='opacity '+(ms/1000)+'s ease'; overlay.style.opacity='0'; return; }
    overlay.style.transition='none'; overlay.style.opacity='0';
    if(vig)vig.style.opacity='0'; if(txt)txt.style.opacity='0'; if(sub)sub.style.opacity='0'; };
  /* Damage vignette animates entirely in the browser at 60fps so it never steps
     in chunks. Both the opacity and the reach (radius) ease in and out; because
     the radius grows from the edge inward and recedes back out, the OUTER edges
     start darkening first and finish clearing last -- the look Kyle described. */
  var D={op:0,opT:0,cov:0,covT:0,color:'#c00',fade:1500,cap:1,coverMax:0,soft:0.5,raf:0,last:0};
  function nowMs(){ return (window.performance&&performance.now)?performance.now():Date.now(); }
  function dmgRender(){
    var op=D.op<0?0:(D.op>1?1:D.op), cov=D.cov<0?0:(D.cov>1?1:D.cov);
    if(op<=0.003){ if(dmgVig) dmgVig.style.opacity='0'; return; }
    /* Smoothstep multi-stop ramp. The alpha eases from 0 at the inner edge up to
       full with ZERO slope at BOTH ends (smoothstep f*f*(3-2f)), so neither the
       onset nor the point where it reaches full is a visible line (a plain linear
       ramp leaves a Mach-band edge you can pick out -- RainlessSky's complaint).
       Softness pushes the "reaches full" radius outward: at soft=1 it only hits
       full red in the very corner, so there is NO solid plateau to see an edge on;
       at soft=0 the band collapses to a hard ring (kept as a deliberate option).
       clearEdge (from coverage) is where the tint begins. */
    var soft=(D.soft==null?0.5:D.soft);
    var clearEdge=(1-cov)*100;
    var t1=clearEdge+soft*(100-clearEdge);
    var span=t1-clearEdge, N=8;
    var parts=[hexRgba(D.color,0)+' '+clearEdge.toFixed(1)+'%'];
    for(var i=1;i<=N;i++){
      var f=i/N, a=f*f*(3-2*f);
      parts.push(hexRgba(D.color,a.toFixed(3))+' '+(clearEdge+f*span).toFixed(1)+'%');
    }
    if(t1<99.5){ parts.push(hexRgba(D.color,1)+' 100%'); }
    dmgVig.style.background='radial-gradient(ellipse at center, '+parts.join(', ')+')';
    dmgVig.style.opacity=''+op;
  }
  function dmgTick(t){
    t=t||nowMs();
    var dt=D.last?Math.min(0.05,(t-D.last)/1000):0.016; D.last=t;
    var fadeSec=Math.max(0.05, D.fade/1000);
    D.opT=Math.max(0, D.opT - dt/fadeSec);                 /* strength fades toward 0 */
    D.covT=(D.cap>0)?(D.coverMax*(D.opT/D.cap)):0;          /* reach tracks strength -> recedes, outer clears last */
    var k=1-Math.exp(-dt/0.06);                             /* ~60ms smoothing kills the chunks */
    D.op+=(D.opT-D.op)*k; D.cov+=(D.covT-D.cov)*k;
    dmgRender();
    if(D.op>0.003 || D.opT>0){ D.raf=requestAnimationFrame(dmgTick); }
    else { D.raf=0; D.op=0; D.cov=0; if(dmgVig) dmgVig.style.opacity='0'; }
  }
  /* Each hit ADDS to the strength (up to cap) and refreshes the fade, so hitting
     again mid-effect stacks/re-brightens instead of waiting for it to finish. */
  ds.damage=function(boost,coverMax,color,fadeMs,cap,soft){
    ensure();
    D.cap=cap||1; D.coverMax=coverMax||0; D.soft=(soft==null?D.soft:soft);
    if(boost>0){ D.opT=Math.min(D.cap, D.opT+boost); D.color=color||D.color; D.fade=fadeMs||1500; }
    if(!D.raf){ D.last=0; D.raf=requestAnimationFrame(dmgTick); }
  };
  ds.clearDamage=function(){ D.op=0;D.opT=0;D.cov=0;D.covT=0; if(dmgVig) dmgVig.style.opacity='0'; };
  /* Heartbeat + tinnitus, made live with the browser's own audio (WebAudio): no sound files.
     GE says when and how loud (its volume setting x the player's Master volume); this only
     plays it. Each sound has its own output gain (s.g), so a new one or ds.quiet() fades just
     that one out. The heartbeat also pulses the screen edges with each beat, on a layer above
     the blackout, so the first beats show while the black is still lifting. */
  var H={ctx:null,hb:null,ring:null,pt:[],pulse:null};
  function audioCtx(){
    var AC=window.AudioContext||window.webkitAudioContext;
    if(!AC) return null;
    try{
      if(!H.ctx||H.ctx.state==='closed'){ H.ctx=new AC(); }
      if(H.ctx.state==='suspended'&&H.ctx.resume){ H.ctx.resume(); }
    }catch(e){ return null; }
    return H.ctx;
  }
  function newSound(ctx,vol){
    var s={ctx:ctx,g:ctx.createGain(),o:[]};
    s.g.gain.value=vol; s.g.connect(ctx.destination);
    return s;
  }
  /* one thump: a sine sweeping f0 -> f1 Hz, up to amp in 10 ms, gone again at t+dur */
  function thump(s,t,f0,f1,amp,dur){
    var c=s.ctx, o=c.createOscillator(), g=c.createGain();
    o.type='sine';
    o.frequency.setValueAtTime(f0,t);
    o.frequency.exponentialRampToValueAtTime(f1,t+dur);
    g.gain.setValueAtTime(0.0001,t);
    g.gain.linearRampToValueAtTime(amp,t+0.01);
    g.gain.exponentialRampToValueAtTime(0.0001,t+dur);
    o.connect(g); g.connect(s.g);
    o.start(t); o.stop(t+dur+0.05);
    s.o.push(o);
  }
  /* fade one sound out over ms (no click), then stop it */
  function fadeOff(s,ms){
    if(!s) return;
    try{
      var t=s.ctx.currentTime, end=t+Math.max(0.03,(ms||0)/1000);
      s.g.gain.cancelScheduledValues(t);
      s.g.gain.setValueAtTime(s.g.gain.value,t);
      s.g.gain.linearRampToValueAtTime(0,end);
      for(var i=0;i<s.o.length;i++){ try{ s.o[i].stop(end+0.02); }catch(e){} }
    }catch(e){}
  }
  function edgeLayer(color){
    if(!H.pulse||!document.body.contains(H.pulse)){
      H.pulse=document.createElement('div'); H.pulse.id='dsPulse';
      H.pulse.style.cssText='position:fixed;left:0;top:0;width:100vw;height:100vh;'
        +'pointer-events:none;opacity:0;z-index:2147483602;';
      document.body.appendChild(H.pulse);
    }
    /* edgeless: clear in the middle, easing (smoothstep) to full colour in the corners */
    var parts=[hexRgba(color,0)+' 45%'];
    for(var i=1;i<=8;i++){ var f=i/8, a=f*f*(3-2*f); parts.push(hexRgba(color,a.toFixed(3))+' '+(45+f*55).toFixed(1)+'%'); }
    H.pulse.style.background='radial-gradient(ellipse at center, '+parts.join(', ')+')';
    return H.pulse;
  }
  function stopPulses(ms){
    for(var i=0;i<H.pt.length;i++){ clearTimeout(H.pt[i]); } H.pt=[];
    if(H.pulse){ H.pulse.style.transition='opacity '+((ms||0)/1000)+'s ease'; H.pulse.style.opacity='0'; }
  }
  /* o: vol (0..1, Master included), ms (how long), a / b (beats per minute at first / by the
     end), pulse (edges on/off), color, str (how strongly the edges pulse). A new heartbeat
     replaces one still going. */
  ds.heart=function(o){
    o=o||{};
    if(H.hb){ fadeOff(H.hb,80); H.hb=null; }
    stopPulses(0);
    var len=Math.max(0.5,(o.ms==null?6000:o.ms)/1000);
    var a=Math.max(20,o.a||140), b=Math.max(20,o.b||70);
    var beats=[], t=0;
    while(t<len && beats.length<400){
      var f=t/len, e=(f<0.4)?1:1-(f-0.4)/0.6;   /* full, then fading out over the last 60% */
      e=e*e*(3-2*e);                            /* (eased, no sudden drop) */
      var iv=60/(a+(b-a)*f);                    /* the rate goes evenly from a to b */
      beats.push({t:t,e:e,gap:Math.min(0.27,0.42*iv)});   /* gap = lub to dub, shorter when it races */
      t+=iv;
    }
    var vol=(o.vol==null?0.6:o.vol), ctx=(vol>0)?audioCtx():null;
    if(ctx){
      var s=H.hb=newSound(ctx,Math.min(1,vol)), t0=ctx.currentTime+0.05;
      beats.forEach(function(bt){
        if(bt.e<0.02) return;
        /* lub (louder, lower) then dub, each with its 2nd harmonic so small speakers carry it */
        thump(s,t0+bt.t,110,45,0.65*bt.e,0.16); thump(s,t0+bt.t,220,90,0.23*bt.e,0.16);
        thump(s,t0+bt.t+bt.gap,120,50,0.45*bt.e,0.13); thump(s,t0+bt.t+bt.gap,240,100,0.16*bt.e,0.13);
      });
    }
    if(o.pulse){
      var p=edgeLayer(o.color||'#990505'), str=(o.str==null?0.5:o.str);
      beats.forEach(function(bt){
        if(bt.e<0.02) return;
        H.pt.push(setTimeout(function(){
          p.style.transition='opacity .07s ease-out'; p.style.opacity=(str*bt.e).toFixed(3);
          H.pt.push(setTimeout(function(){ p.style.transition='opacity .45s ease-in'; p.style.opacity='0'; },90));
        },50+bt.t*1000));
      });
    }
  };
  /* o: amp (Master included; capped here as well, so it can never be loud: 0.1, or 0.25 with
     loud = 'Cut game sound' is off, so it rings over the game sound), ms, hz.
     A steady ring: in quickly, holds a moment, then fades away. */
  ds.ring=function(o){
    o=o||{};
    if(H.ring){ fadeOff(H.ring,80); H.ring=null; }
    var amp=Math.min(o.loud?0.25:0.1,(o.amp==null?0.04:o.amp)), ctx=(amp>0)?audioCtx():null;
    if(!ctx) return;
    var len=Math.max(0.3,(o.ms==null?3000:o.ms)/1000), t=ctx.currentTime+0.02;
    var s=H.ring=newSound(ctx,1), osc=ctx.createOscillator(), g=ctx.createGain();
    osc.type='sine'; osc.frequency.setValueAtTime(o.hz||3500,t);
    g.gain.setValueAtTime(0.0001,t);
    g.gain.exponentialRampToValueAtTime(amp,t+Math.min(0.15,len*0.2));
    g.gain.setValueAtTime(amp,t+len*0.3);
    g.gain.exponentialRampToValueAtTime(0.0001,t+len);
    osc.connect(g); g.connect(s.g); osc.start(t); osc.stop(t+len+0.05);
    s.o.push(osc);
  };
  /* stop both, fading over ms (a new blackout, a reset), and the edge pulses with them.
     The death sound isn't one of them: it has its own stop (ds.stopSound). */
  ds.quiet=function(ms){
    if(H.hb){ fadeOff(H.hb,ms); H.hb=null; }
    if(H.ring){ fadeOff(H.ring,ms); H.ring=null; }
    stopPulses(ms);
  };
  /* Death sounds: the player's own sound files, through the same audio as the heartbeat (so
     the game's volume channels and 'Cut game sound' don't reach them). GE Lua names the files
     that can play (ds.preload), so they're loaded and decoded before a crash; ds.sound plays
     one with its own volume (Master included) and fades. A file that can't be loaded or
     decoded, or audio that won't start, is reported to GE Lua (DeathScreen.soundFailed), which
     then plays it on the game's intercom. Kept apart from the heartbeat and ringing: their
     ds.quiet() never stops it, and ds.stopSound() never stops them. */
  var S={buf:{},wait:{},tok:null,cur:null};
  function sndErr(e){ return String((e&&e.message)||e||'error').replace(/[^\w .,:()\/-]/g,'?').slice(0,120); }
  function soundFailed(id,why){
    try{ bngApi.engineLua('DeathScreen.soundFailed('+(Math.floor(+id)||0)+',"'+sndErr(why)+'")'); }catch(e){}
  }
  /* url -> cb(err, AudioBuffer): decoded once, then kept */
  function loadSound(url,cb){
    if(S.buf[url]){ cb(null,S.buf[url]); return; }
    if(S.wait[url]){ S.wait[url].push(cb); return; }
    var waiting=S.wait[url]=[cb], ended=false;
    function done(err,b){
      if(ended) return; ended=true;
      if(S.wait[url]===waiting) delete S.wait[url];
      if(b) S.buf[url]=b;
      for(var i=0;i<waiting.length;i++){ try{ waiting[i](err,b); }catch(e){} }
    }
    var ctx=audioCtx();
    if(!ctx){ done('no WebAudio in the page'); return; }
    if(!window.fetch){ done('no fetch in the page'); return; }
    try{
      /* (encodeURI leaves a '#' alone, which Windows allows in a file name: it would end the path) */
      fetch(encodeURI(url).replace(/#/g,'%23')).then(function(r){
        if(!r.ok) throw new Error('HTTP '+r.status);
        return r.arrayBuffer();
      }).then(function(ab){
        if(!ab||!ab.byteLength) throw new Error('the file is empty');
        var p=ctx.decodeAudioData(ab,function(b){ done(null,b); },function(e){ done('could not decode it: '+sndErr(e)); });
        if(p&&p.then){ p.then(function(b){ done(null,b); },function(e){ done('could not decode it: '+sndErr(e)); }); }
      }).catch(function(e){ done('could not load it: '+sndErr(e)); });
    }catch(e){ done('could not load it: '+sndErr(e)); }
  }
  /* keep these files loaded (the ones that can play now), forget the rest */
  ds.preload=function(urls){
    urls=urls||[]; var keep={}, i;
    for(i=0;i<urls.length;i++){ keep[urls[i]]=1; }
    for(var k in S.buf){ if(!keep[k]) delete S.buf[k]; }
    for(i=0;i<urls.length;i++){ loadSound(urls[i],function(){}); }
  };
  /* o: id (sent back if it fails), url, vol (0..3, Master included), fin / fout = seconds it
     fades in from silence at the start / out to silence at its end (0 = none). The fade-out
     never takes more than the last half, so a short sound like a gunshot keeps its punch.
     A new sound replaces one still playing. */
  ds.sound=function(o){
    o=o||{}; ds.stopSound(30);
    var tok=S.tok={};
    loadSound(o.url,function(err,b){
      if(S.tok!==tok) return;                /* stopped, or another sound took its place */
      S.tok=null;
      var ctx=err?null:audioCtx();
      if(!ctx||!b){ soundFailed(o.id,err||'no WebAudio in the page'); return; }
      var d=b.duration, v=Math.max(0,(o.vol==null?1:o.vol)), t=ctx.currentTime+0.02;
      var fi=Math.min(Math.max(0,o.fin||0),d), fo=Math.min(Math.max(0,o.fout||0),d/2);
      var s=S.cur=newSound(ctx,1), src=ctx.createBufferSource(), g=ctx.createGain();
      src.buffer=b;
      if(fi>0){ g.gain.setValueAtTime(0,t); g.gain.linearRampToValueAtTime(v,t+fi); }
      else{ g.gain.setValueAtTime(v,t); }
      if(fo>0){ g.gain.setValueAtTime(v,t+Math.max(fi,d-fo)); g.gain.linearRampToValueAtTime(0,t+d); }
      src.connect(g); g.connect(s.g); src.start(t);
      s.o.push(src);
      src.onended=function(){ if(S.cur===s) S.cur=null; };
      /* the page's audio may be paused (the browser waits for a click in the page): give it
         half a second to start, then hand the sound to GE Lua for the intercom */
      if(ctx.state!=='running'){
        setTimeout(function(){
          if(S.cur===s&&ctx.state!=='running'){ ds.stopSound(0); soundFailed(o.id,'the page audio is paused'); }
        },500);
      }
    });
  };
  /* stop the death sound (a reset, or the next sound), fading over ms so it doesn't click */
  ds.stopSound=function(ms){
    S.tok=null;
    if(S.cur){ fadeOff(S.cur,ms); S.cur=null; }
  };
  ds.toast=function(msg,color,ms){
    if(!toastEl){
      toastEl=document.createElement('div'); toastEl.id='dsToast';
      toastEl.style.cssText='position:fixed;bottom:9%;left:50%;transform:translateX(-50%);'
        +'z-index:2147483601;pointer-events:none;padding:10px 20px;border-radius:10px;'
        +'background:rgba(12,13,16,.93);color:#eef;font-family:Segoe UI,Roboto,sans-serif;'
        +'font-size:16px;font-weight:600;opacity:0;transition:opacity .25s;'
        +'box-shadow:0 6px 22px rgba(0,0,0,.5);border-left:4px solid #c9302c';
      document.body.appendChild(toastEl);
    }
    toastEl.style.borderLeftColor=color||'#c9302c';
    toastEl.textContent=msg; toastEl.style.opacity='1';
    if(toastT)clearTimeout(toastT);
    toastT=setTimeout(function(){toastEl.style.opacity='0';},(ms||1600));
  };
  /* full cleanup when the mod is disabled/unloaded: stop the animation loop, any
     heartbeat/ringing and the death sound (and close their audio), remove every element we
     added, and drop the global so a re-enable re-injects cleanly */
  ds.teardown=function(){
    clearTimers();
    ds.quiet(0);
    ds.stopSound(0); S.buf={}; S.wait={};
    if(H.ctx){ try{ var cp=H.ctx.close(); if(cp&&cp.catch){ cp.catch(function(){}); } }catch(e){} H.ctx=null; }
    if(D.raf){ cancelAnimationFrame(D.raf); D.raf=0; }
    if(toastT){ clearTimeout(toastT); toastT=0; }
    [overlay,dmgVig,toastEl,warmEl,H.pulse].forEach(function(el){ if(el&&el.parentNode){ el.parentNode.removeChild(el); } });
    overlay=vig=txt=sub=inj=dmgVig=toastEl=warmEl=H.pulse=null;
    try{ delete window.__DeathScreen; }catch(e){ window.__DeathScreen=null; }
  };
})();
]==]

-- force = send it even though we think it's already in. The game's UI page can be
-- reloaded under us, which wipes the overlay; the JS is a no-op if it's still there.
local function installUI(force)
    if uiInstalled and not force then return end
    pcall(function()
        if be and be.executeJS then
            be:executeJS(OVERLAY_JS)
            uiInstalled = true
        end
    end)
    if uiInstalled then SND.preload() end   -- a new page: load the death sounds ahead (only sent when needed)
end

-- Escape a Lua string into a JS single-quoted literal.
local function jsStr(s)
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\"):gsub("'", "\\'"):gsub("\r", ""):gsub("\n", "\\n")
    return "'" .. s .. "'"
end

-- An im.ArrayFloat(3) RGB as a "#rrggbb" string for the overlay.
local function hexOf(arr)
    local function to255(v)
        v = tonumber(v) or 0
        if v < 0 then v = 0 elseif v > 1 then v = 1 end
        return math.floor(v * 255 + 0.5)
    end
    return string.format("#%02x%02x%02x", to255(arr[0]), to255(arr[1]), to255(arr[2]))
end

local function showToast(msg, color)
    installUI()
    if not uiInstalled then return end
    pcall(function()
        be:executeJS("window.__DeathScreen && window.__DeathScreen.toast(" .. jsStr(msg) .. "," .. jsStr(color or "#c9302c") .. ");")
    end)
end

--------------------------------------------------------------------------------
-- TRIGGERING
--------------------------------------------------------------------------------
local isShowing   = false
local heldActive  = false -- a passout blackout that HOLDS until righted/reset (no auto-fade)
local activeTimer = 0     -- real-time seconds left before we allow another trigger
local lastReason  = ""    -- for the debug line in the settings window
local uiHiddenByTrigger = false  -- did WE auto-close the window for this blackout?

-- damage-window detection state
local lastVid     = -1
local lastDamage  = 0
local dmgWindow   = {}     -- { {t=, d=}, ... } within WINDOW_SEC
local recentDamage = 0     -- running sum of the window
local peakDamage  = 0      -- highest recentDamage seen since last reset (for tuning)
local uiClock     = 0      -- ever-increasing real-time clock
local cooldownTimer = 0    -- brief lock after a blackout so a tumbling wreck can't re-fire
local RETRIGGER_COOLDOWN = 2.0
-- deform-direction state in one table (keeps the file under LuaJIT's 200-locals-per-chunk cap):
-- snapT = snapshot cadence, queryT = post-crash query countdown, speed = latest km/h (gates the
-- snapshot), pend = { force, spd, fb } awaiting the async deform-direction result.
local DEF = { snapT = 0.5, queryT = 0, speed = 0, pend = nil, blackMs = 0 }

-- damage-vignette state (the swell/fade animation itself runs in the browser)
local frameDamageDelta = 0 -- new damage this frame (set by updateDetection)
local dmgAccum = 0         -- damage gathered since the last hit was fed to the UI
local dmgVigThrottle = 0   -- rate-limit for feeding hits to the browser animation
local dmgVigWasOn = false  -- so we clear the effect once when it's turned off

-- Sound cutoff: mute the gameplay audio channels during the blackout and restore
-- the player's volumes after. We mute every GAME channel but deliberately DO NOT
-- touch 'Gui'/'Ui' or 'Master' (the parent) -- our death sound is an 'AudioGui'
-- playOnce, and muting Master would kill it too, so we mute the children.
--
-- 'Other' and 'Intercom' are special: the player's own sound FILE can play through the
-- Intercom (see playDeathSound: "Play on the game's intercom", or a file the UI page
-- couldn't play), so muting it would silence that death sound -- the
-- exact "custom sounds get cut" bug. Other is left on with it (files streamed through
-- Other before 0.40; a cut that mutes Other too hasn't been tried with the intercom).
-- So we mute them only when NO custom file is the sound (kills the post-crash
-- hazard-blinker tick etc.), and skip them when a custom file IS the sound.
-- These are exactly the channels the game's own volume settings use.
-- No 'AudioChannelEffects': it isn't a volume channel (the game logs "channel not
-- found" for it every frame of the audio fade-back).
local MUTE_CHANNELS = {
    "AudioChannelPower", "AudioChannelForcedInduction", "AudioChannelTransmission",
    "AudioChannelSuspension", "AudioChannelSurface", "AudioChannelCollision",
    "AudioChannelAero", "AudioChannelEnvironment", "AudioChannelMusic",
    "AudioChannelOther", "AudioChannelIntercom", "AudioChannelLfe",
}
local soundCutActive = false
local savedVolumes = {}
-- fadeOut = seconds to fade the sound out instead of cutting it at once (onUpdate runs it);
-- to = cut it at once only down to this much of its volume (muffled hearing's drop), not to 0
local function muteGame(soundEv, fadeOut, to)
    local fading = fadeOut and fadeOut > 0
    SND.outT = 0
    pcall(function()
        if Engine and Engine.Audio then
            -- still coming back from the last blackout (a reset's smooth lift, a pass-out's
            -- swell): put the player's volumes back first, so those are what gets saved
            if soundCutActive then
                for ch, v in pairs(savedVolumes) do Engine.Audio.setChannelVolume(ch, v) end
                soundCutActive = false
            end
            savedVolumes = {}
            -- keep Other + Intercom alive when the sound about to play is the player's
            -- own FILE (not an "event:" FMOD event), since a file can play through those
            -- (on the intercom, or when the UI page can't play it).
            -- The caller passes the exact sound (main death sound, or the pass-out one).
            local ev = soundEv or (soundPtr[0] and ffi.string(soundEventBuf) or "")
            local keepFile = ev ~= "" and ev:sub(1, 6) ~= "event:"
            for _, ch in ipairs(MUTE_CHANNELS) do
                if not (keepFile and (ch == "AudioChannelOther" or ch == "AudioChannelIntercom")) then
                    savedVolumes[ch] = Engine.Audio.getChannelVolume(ch, false)
                    if not fading then Engine.Audio.setChannelVolume(ch, to and savedVolumes[ch] * to or 0.0) end
                end
            end
            soundCutActive = true
            SND.level = fading and 1 or (to or 0)
            if fading then SND.outT, SND.outDur = fadeOut, fadeOut end
        end
    end)
end
local function unmuteGame()
    if not soundCutActive then return end
    pcall(function()
        if Engine and Engine.Audio then
            for _, ch in ipairs(MUTE_CHANNELS) do
                if savedVolumes[ch] ~= nil then
                    Engine.Audio.setChannelVolume(ch, savedVolumes[ch])
                end
            end
        end
    end)
    soundCutActive = false
    SND.level = 1
end
-- set the muted channels to `scale` (0..1) of their saved volume -- used to SWELL
-- the game audio back in over time instead of snapping it on. Keeps soundCutActive
-- true (still "cut") until the fade finishes and unmuteGame() finalises it.
local function setGameVolumeScale(scale)
    if not soundCutActive then return end
    SND.level = scale
    pcall(function()
        if Engine and Engine.Audio then
            for _, ch in ipairs(MUTE_CHANNELS) do
                if savedVolumes[ch] ~= nil then
                    Engine.Audio.setChannelVolume(ch, savedVolumes[ch] * scale)
                end
            end
        end
    end)
end

-- Slow-motion (bullet-time) on crash, via the game's sim-time authority.
local slowmoActive = false
local slowmoTimer = 0
local function setSimSpeed(f)
    pcall(function() if simTimeAuthority then simTimeAuthority.set(f) end end)
end
local function restoreSpeed()
    if not slowmoActive then return end
    slowmoActive = false
    setSimSpeed(1)
end
-- Slow-mo game-speed + duration, optionally scaled by crash force ("Scale with crash
-- force" under slow-mo): at the trigger threshold -> "Min slow-mo length" + "Mildest
-- game speed"; at "Full-blast force" (and above) -> the full "Slow-mo length" + "Game
-- speed". No crashForce (a manual test) or scaling off -> the full set values.
local function slowmoParams(crashForce)
    local factor = SM.factor[0]
    local dur    = SM.dur[0]
    if SM.scale[0] and crashForce then
        local thr  = thresholdPtr[0]
        local full = math.max(thr + 1, SM.full[0])
        local t = (crashForce - thr) / (full - thr)
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
        local minDur = math.min(SM.minDur[0], SM.dur[0])
        dur = minDur + (SM.dur[0] - minDur) * t
        -- game speed is inverted (lower = deeper): the "mild" end is the HIGHER value,
        -- deepening toward the set "Game speed" as the crash gets harder.
        local mild = math.max(SM.minFactor[0], SM.factor[0])
        factor = mild + (SM.factor[0] - mild) * t
    end
    return factor, dur
end
-- Kick off bullet-time. Shared by the full death screen AND the blackout-off
-- "slow-mo only" path, so slow-mo no longer depends on the black screen.
local function triggerSlowmo(crashForce)
    if slowmoActive then return end
    local factor, dur = slowmoParams(crashForce)
    setSimSpeed(factor)
    slowmoActive = true
    slowmoTimer  = dur
end

-- Crash blur: a full-screen gaussian blur via the game's ScreenBlurFX -- the SAME
-- effect that blurs the game behind menus. Each render frame we add a full-screen
-- "blur rect". The blend shader (simpleBlendP.hlsl) lerps sharp->blurred by the
-- mask's RED channel, NOT alpha -- so intensity must go in RGB. Passing alpha only
-- (as the flowgraph node does) pins red at 1 = always full blur, which is why the
-- strength slider did nothing and it popped on instantly. Driving RGB fixes both:
-- strength scales, and ramping RGB gives a real fade. It's per-frame, so when we
-- stop adding it the blur just stops -- nothing to restore, no stuck-blur risk.
local blurActive = false
local blurLevel  = 0                    -- 0..1 animation ramp
local blurPhase  = "in"
local blurHold   = 0

-- Recovery blur state: separate from the crash blur so both can coexist. It has no
-- ramp-in -- it snaps to full the moment the black starts lifting, then eases to 0.
local recoveryBlurLevel = 0             -- 0..1, eases down as vision "returns"
local recoveryBlurArmed = false         -- set when a blackout triggers; fires once when it lifts
local function armRecoveryBlur()  recoveryBlurArmed = recoveryBlurPtr[0]; recoveryBlurLevel = 0 end
local function fireRecoveryBlur() recoveryBlurArmed = false; recoveryBlurLevel = 1 end

local function triggerBlur()
    if blurActive then return end
    blurActive = true
    blurPhase  = "in"
    blurHold   = BLUR.dur[0]
    -- snap straight to full if fade-in is off (or zero-length)
    if BLUR.fadeIn[0] and BLUR.fadeInDur[0] > 0 then
        blurLevel = 0
    else
        blurLevel = 1; blurPhase = "hold"
    end
end

local function updateBlur(dt)
    dt = dt or 0
    -- recovery blur eases from full to nothing over its own duration (runs on its own,
    -- independent of the crash blur below)
    if recoveryBlurLevel > 0 then
        recoveryBlurLevel = recoveryBlurLevel - dt / math.max(0.01, recoveryBlurDurPtr[0])
        if recoveryBlurLevel < 0 then recoveryBlurLevel = 0 end
    end
    if not blurActive then return end
    if blurPhase == "in" then
        blurLevel = blurLevel + dt / math.max(0.01, BLUR.fadeInDur[0])
        if blurLevel >= 1 then blurLevel = 1; blurPhase = "hold" end
    elseif blurPhase == "hold" then
        blurHold = blurHold - dt
        if blurHold <= 0 then
            blurPhase = "out"
            -- snap straight off if fade-out is disabled (or zero-length)
            if not (BLUR.fadeOut[0] and BLUR.fadeOutDur[0] > 0) then
                blurLevel = 0; blurActive = false
            end
        end
    else -- "out"
        blurLevel = blurLevel - dt / math.max(0.01, BLUR.fadeOutDur[0])
        if blurLevel <= 0 then blurLevel = 0; blurActive = false end
    end
end

-- applied every render frame: blur the whole screen at (ramp * strength). Both the
-- crash blur and the recovery blur feed this; we draw whichever is currently stronger.
-- Intensity goes in RGB because the blend uses the mask's .r channel (see above).
local function renderBlur()
    local crashAmt = (blurLevel > 0)        and (blurLevel * BLUR.amt[0])                 or 0
    local recAmt   = (recoveryBlurLevel > 0) and (recoveryBlurLevel * recoveryBlurAmtPtr[0]) or 0
    local amt = math.max(crashAmt, recAmt)
    if amt <= 0 then return end
    pcall(function()
        local fx = scenetree and scenetree.ScreenBlurFX
        if fx and fx.obj then
            amt = math.min(1, amt)
            fx.obj:addFrameBlurRect(0, 0, 1, 1, ColorF(amt, amt, amt, 1))
        end
    end)
end

local soundBackTimer = 0    -- >0: seconds until game audio returns while still black (senses-before-vision)
local soundBackFadeTimer = 0 -- >0: seconds left in the swell-back-in of the game audio
local soundBackFadeDur = 0   -- total length of that swell (for the progress ratio)
-- Bring the cut game sound back over `dur` seconds, starting from wherever it is now (a
-- fade-out may be part-way, or a swell already running); no dur (or 0) = at once. Stops a
-- fade-out that's still running. Nothing cut = nothing to do.
-- sq = muffled hearing's way back: the volume is the swell's progress squared, so it stays
-- quiet a while, then rises faster (its start is then the progress at this level, its root).
SND.back = function(dur, sq)
    SND.outT = 0
    SND.sq = sq and true or false
    if dur and dur > 0 and soundCutActive and SND.level < 1 then
        local from = sq and math.sqrt(math.max(0, SND.level)) or SND.level
        soundBackFadeDur = dur / (1 - from)   -- the swell in onUpdate then takes `dur` from this level to full
        soundBackFadeTimer = dur
    else
        soundBackFadeTimer = 0
        unmuteGame()
    end
end
-- Cut a playing sting short (e.g. the player resets mid-playback). A built-in event
-- sting is an SFX source (SND.id); a custom file plays in the UI page (SND.web) or on the
-- intercom (SND.ic).
local function stopDeathSound()
    SND.fadeT = 0
    if SND.web then
        SND.web = nil   -- so a late "it failed" from the page doesn't start it on the intercom either
        SND.js("stopSound(50)")
    end
    if SND.ic then
        local ch = SND.ic
        SND.ic = nil
        pcall(function() Engine.Audio.intercomStopPacenote(ch) end)
    end
    if not SND.id then return end
    pcall(function()
        local snd = scenetree.findObjectById(SND.id)
        if snd then snd:stop(0.05) end   -- tiny fade to avoid a click
    end)
    SND.id = nil
end

-- true when `name` is one of the player's own sound FILES (not a built-in "event:")
SND.isFile = function(name)
    return name ~= nil and name ~= "" and name:sub(1, 6) ~= "event:"
end
-- A picked filename -> the path the game can open, or nil if it isn't there. A bare
-- name lives in our sounds folder; be forgiving about the leading slash (try both).
SND.resolve = function(name)
    local src = name
    if not src:find("/", 1, true) then src = SOUND_DIR .. src end
    local found
    pcall(function()
        if FS:fileExists(src) then found = src; return end
        local alt = (src:sub(1, 1) == "/") and src:sub(2) or ("/" .. src)
        if FS:fileExists(alt) then found = alt end
    end)
    return found
end
-- the player's sound files in the sounds folder, A-Z (formats the game's FMOD reads)
SND.list = function()
    local out, seen = {}, {}
    pcall(function()
        if not (FS and FS:directoryExists(SOUND_DIR)) then return end
        for _, ext in ipairs(SND.EXTS) do
            for _, p in ipairs(FS:findFiles(SOUND_DIR, "*." .. ext, 0, false, true) or {}) do
                local name = tostring(p):match("([^/\\]+)$")
                if name and not seen[name:lower()] then
                    seen[name:lower()] = true
                    out[#out + 1] = name
                end
            end
        end
    end)
    table.sort(out, function(a, b) return a:lower() < b:lower() end)
    SND.ok = {}   -- the folder may have changed: re-check any "not found" warning
    return out
end
-- Dropdown of the sound files (no typing = no typos, no missing ".ogg"). Writes the
-- picked name into `buf` and returns true when the choice changed. `blankLabel`
-- (optional) adds an empty choice with that label. Rescans the folder every time it
-- opens, so a newly dropped file shows up without a restart.
SND.pick = function(label, buf, blankLabel)
    local cur = ffi.string(buf)
    local preview = (cur ~= "") and cur or (blankLabel or "(choose a sound file)")
    local changed = false
    if im.BeginCombo(label, preview) then
        if not SND.opened[label] then
            SND.opened[label] = true
            SND.files = SND.list()
        end
        if blankLabel and im.Selectable1(blankLabel, cur == "") then
            setBuf(buf, EVENT_CAP, ""); changed = true
        end
        for _, name in ipairs(SND.files) do
            if im.Selectable1(name, name == cur) then
                setBuf(buf, EVENT_CAP, name); changed = true
            end
        end
        if #SND.files == 0 then
            im.TextDisabled("No sound files yet - use 'Open sounds folder'.")
        end
        im.EndCombo()
    else
        SND.opened[label] = nil
    end
    -- the saved sound isn't in the folder (renamed/deleted, or a typo from before this
    -- was a dropdown): say so here instead of staying silent in-game
    if SND.isFile(cur) then
        if SND.ok[cur] == nil then SND.ok[cur] = (SND.resolve(cur) ~= nil) end
        if not SND.ok[cur] then
            im.TextColored(im.ImVec4(1.0, 0.45, 0.35, 1.0), "Not in the sounds folder: " .. cur)
        end
    end
    return changed
end

-- A resolved sound file -> the address the UI page loads it from (the game's own UI loads
-- files outside /ui/ the same way, root-relative: getURL('/licenses.txt')).
SND.url = function(src)
    return "/" .. (src:gsub("^/+", ""))
end
-- Tell the UI page which sound files can play right now (Death sound on, not on the
-- intercom; the pass-out / drowning ones only if those can play a sound), so it loads and
-- decodes them before a crash: decoding the first one took 235 ms in the 0.40.6 test, which
-- would make the sting late. Sent only when that list changes (preKey; "" for a new page).
SND.preload = function()
    if not uiInstalled then return end
    local urls, seen = {}, {}
    if soundPtr[0] and not SND.intercom[0] then
        local main = ffi.string(soundEventBuf)
        local names = { main }
        if PASSOUT.on[0] and PASSOUT.playSound[0] then names[#names + 1] = ffi.string(PASSOUT.soundBuf) end
        if PASSOUT.drown[0] and PASSOUT.drownPlaySound[0] then names[#names + 1] = ffi.string(PASSOUT.drownSoundBuf) end
        for _, name in ipairs(names) do   -- (a blank one, "(same as Death sound)", is skipped: it's the first)
            local src = SND.isFile(name) and SND.resolve(name)
            local url = src and jsStr(SND.url(src))
            if url and not seen[url] then seen[url] = true; urls[#urls + 1] = url end
        end
    end
    local key = table.concat(urls, ",")
    if key == SND.preKey then return end
    SND.preKey = key
    SND.js("preload([" .. key .. "])")
end
-- The UI page couldn't load, decode or start a sound file (ds.sound calls this through
-- bngApi.engineLua): play it on the game's intercom instead, and say why in the log. Only
-- for the sound still meant to play: not one stopped by a reset or replaced by the next.
SND.failed = function(id, why)
    local w = SND.web
    if not (w and w.id == tonumber(id)) then return end
    SND.web = nil
    log('W', "DeathScreen", "Death sound " .. w.name .. " couldn't play through the UI audio (" ..
        tostring(why or "no reason given") .. "), so it plays on the game's intercom instead.")
    pcall(function()
        local ch = Engine.Audio.intercomPlayPacenote({ filename = w.src })
        SND.ic = (type(ch) == "number") and ch or nil
    end)
end

-- Death sting. The sound setting is one of two things:
--   1. The player's own audio FILE (picked from the sounds folder, e.g. "hit.ogg").
--      Played by the game's UI page (ds.sound in OVERLAY_JS: the browser's own audio,
--      like the heartbeat), with this kind's own volume and fades, times the player's
--      Master volume. 'Cut game sound' can't reach it. With SND.intercom ticked, or if
--      the page can't play it (SND.failed), it plays through the game's intercom
--      instead (Engine.Audio.intercomPlayPacenote, the same call the rally co-driver
--      uses; since 0.40 the only way FMOD plays a loose file: playOnce accepts it and
--      stays silent). The intercom has no volume/fade of its own, so there a file plays
--      at the game's Intercom volume (Options > Audio). muteGame() leaves the Intercom
--      (and Other) unmuted for a file, so a cut never silences that either.
--   2. A built-in FMOD event ("event:>UI>..." plays 2D on the never-muted Gui
--      channel; any other "event:..." is a vehicle sound, played on the vehicle's
--      reference node and muted by the cut like other game sounds).
-- kind = "crash" (default), "flip" (pass-out) or "drown": whose fades a file gets.
local function playDeathSound(ev, vol, kind)
    pcall(function()
        ev = ev or ffi.string(soundEventBuf)   -- caller can pass a specific sound (e.g. the pass-out one)
        if ev == "" then return end
        vol = vol or soundVolPtr[0]            -- ...and its own volume (0 stays 0)

        local isEvent   = ev:sub(1, 6) == "event:"
        local isUIEvent = ev:find("event:>UI>", 1, true) == 1 or ev:find("event:UI", 1, true) == 1

        if isEvent and not isUIEvent then
            -- spatial vehicle / destruction event: play it on the vehicle side
            local veh = be:getPlayerVehicle(0)
            if veh then
                veh:queueLuaCommand(
                    "if sounds and sounds.playSoundOnceFollowNode then sounds.playSoundOnceFollowNode([[" ..
                    ev .. "]], 0, " .. string.format("%.3f", vol) .. ") end")
            end
            return
        end
        if not (Engine and Engine.Audio) then return end
        if not isEvent then
            local src = SND.resolve(ev)
            if not src then
                log('W', "DeathScreen", "Death sound file not found: " .. ev ..
                    "  (put it in the BeamNG userfolder's settings/DeathScreen/ folder)")
                return
            end
            stopDeathSound()   -- cut any still-playing sting first
            if not SND.intercom[0] then
                installUI()
                if uiInstalled then
                    local fx = SND.fx[kind] or SND.fx.crash
                    SND.seq = SND.seq + 1
                    SND.web = { id = SND.seq, src = src, name = ev }
                    SND.js(string.format("sound({id:%d,url:%s,vol:%.3f,fin:%.2f,fout:%.2f})",
                        SND.seq, jsStr(SND.url(src)), math.max(0, vol) * SND.master(),
                        fx.fin[0] and fx.finDur[0] or 0, fx.fout[0] and fx.foutDur[0] or 0))
                    return
                end
                log('W', "DeathScreen", "Death sound " .. ev ..
                    ": the game's UI page isn't there, so it plays on the game's intercom instead.")
            end
            local ch = Engine.Audio.intercomPlayPacenote({ filename = src })
            SND.ic = (type(ch) == "number") and ch or nil
            return
        end
        stopDeathSound()   -- cut any still-playing sting first
        local sfx = Engine.Audio.playOnce('AudioGui', ev, { volume = vol })
        SND.id = sfx and sfx.sourceId or nil
        -- optional fade-out: schedule a faded :stop() near the sound's natural end
        -- so it eases out instead of cutting off. sfx.len is in seconds (same field
        -- ambientSound.lua uses). Never more than its last half, like a file's.
        if SND.id and soundFadePtr[0] then
            local len = sfx and tonumber(sfx.len)
            local fadeDur = math.min(soundFadeDurPtr[0], (len or 0) / 2)
            if len and len > 0 and len < 3600 and len > fadeDur + 0.05 then
                SND.fadeT   = len - fadeDur
                SND.fadeAmt = fadeDur
            end
        end
    end)
end

-- Heartbeat + tinnitus (settings: SND.heart / SND.ring). GE decides when and how loud; the
-- UI page (ds.heart / ds.ring / ds.quiet in OVERLAY_JS) makes the sound and the edge pulse.
-- SND.live = one of them may still be playing, so a stop is only sent then.
-- The player's own Master volume (Options > Audio), 0..1. It's the setting itself, which a
-- sound cut never changes (ours only mutes the channels under Master), so a heartbeat while
-- the game sound is cut still plays at the player's level. Can't read it: full.
SND.master = function()
    local ok, v = pcall(function() return settings.getValue('AudioMasterVol') end)
    v = ok and tonumber(v) or 1
    return math.max(0, math.min(1, v))
end
SND.js = function(call)
    pcall(function() be:executeJS("window.__DeathScreen && window.__DeathScreen." .. call .. ";") end)
end
SND.heartNow = function()
    installUI()
    if not uiInstalled then return end
    local H = SND.heart
    SND.live = true
    SND.js(string.format("heart({vol:%.3f,ms:%d,a:%.1f,b:%.1f,pulse:%s,color:%s,str:%.3f})",
        math.max(0, math.min(1, H.vol[0])) * SND.master(), math.floor(H.len[0] * 1000 + 0.5),
        H.rateA[0], H.rateB[0], H.pulse[0] and "true" or "false", jsStr(hexOf(H.color)), H.str[0]))
end
-- wake = ringing as you come to (When it rings): the game sound is back by then, or about to
-- be, so it rings over it, as loud as with Cut game sound off
SND.ringNow = function(wake)
    installUI()
    if not uiInstalled then return end
    local R = SND.ring
    local loud = wake or not soundCutPtr[0]   -- the game sound isn't cut: it rings over it
    SND.live = true
    SND.js(string.format("ring({amp:%.4f,ms:%d,hz:%.0f,loud:%s})",
        math.max(0, math.min(1, R.vol[0])) * SND.RING_MAX * (loud and SND.RING_LOUD or 1) * SND.master(),
        math.floor(R.len[0] * 1000 + 0.5), R.hz[0], loud and "true" or "false"))
end
-- Stop both, fading over `sec` (default 0.1 s, so they don't click), and forget a heartbeat
-- still waiting for the black to lift (a reset ends the blackout without coming to).
SND.hush = function(sec)
    SND.wake, SND.ringWake = false, false
    if not SND.live then return end
    SND.live = false
    SND.js("quiet(" .. math.floor((sec or 0.1) * 1000 + 0.5) .. ")")
end
-- A blackout starts: what's still playing from the last one fades out with the screen, the
-- heartbeat waits for you to come to, a crash's ringing starts now and/or as you come to
-- (When it rings; without Muffled hearing always now), and the game sound goes muffled.
-- held = passing out or drowning: no ringing. cut = this blackout cuts the game sound.
SND.onBlackout = function(held, fade, cut)
    SND.hush(fade)
    SND.wake = true
    local R = SND.ring
    if not held and R.on[0] then
        local when = SND.muf.on[0] and R.when[0] or 0
        if when ~= 1 then SND.ringNow() end          -- at the crash (or both)
        if when ~= 0 then SND.ringWake = true end    -- as you come to (or both)
    end
    SND.muf.start(cut)
end
-- You come to: the black starts lifting (onUpdate) or a held blackout is released
-- (releasePassout). Once per blackout; the settings as they are at that moment.
SND.onWake = function()
    if SND.muf.phase == "hold" then SND.muf.back() end   -- muffled hearing: the sound starts coming back now (unless it already is)
    if not SND.wake then return end
    SND.wake = false
    if SND.heart.on[0] then SND.heartNow() end
    if SND.ringWake then SND.ringWake = false; SND.ringNow(true) end
end

-- Muffled hearing (settings: SND.muf). It uses the game's own inside-the-car sound filter, the
-- one its driver's view uses: the game's core_sounds sends the sound engine the global value
-- "g_CamOnboard" every other frame, worked out from the camera (0 outside the car, 1 in the
-- driver's view). While a muffle runs we send it every frame, after core_sounds
-- (M.dependencies), as the larger of the game's own value and 1, so the driver's view is
-- never less muffled than the game has it. Once it's over we stop sending, and the game's next
-- update puts its own value back. The filter is only on or off (in-game, 0.5 sounds like 1.0,
-- and easing the value down stays muffled, then jumps back), so it switches off in one go,
-- while the game sound is still quiet on its way back (at AT of its volume, where the change
-- isn't heard; a quick dip in the volume around it was still very noticeable in-game), and the
-- sound keeps rising. In the driver's view the game keeps the filter on anyway, so nothing
-- switches there: the sound just comes back slowly.
-- Phases: "hold" = the game sound cut (or dropped to DROP, for a blackout that doesn't cut
-- it), muffled, until it starts coming back: at 'Audio returns after' with 'Hear game before
-- you recover', otherwise as you come to; "back" = on its way back the muffled way (SND.back's
-- sq), over Hearing returns over, until it's at AT; nil = off.
SND.muf.start = function(cut)   -- a blackout starts; cut = it cuts the game sound
    local U = SND.muf
    if not U.on[0] then
        -- switched off since the last one, its sound still on the way back muffled: the new
        -- blackout takes the sound over (not cut: it comes straight back, clear)
        if U.phase then U.phase = nil; if not cut then SND.back() end end
        return
    end
    U.phase = "hold"
    if not cut then U.drop() end   -- not cut: it goes muffled and drops at once, sudden like the crash
end
-- The game sound down to DROP at once, from wherever it is (muteGame puts the player's volumes
-- back first if it's on its way back): a blackout that doesn't cut it (its start, or a crash
-- blackout carrying on as a drowning one that doesn't). A death sound FILE still playing keeps
-- its channels on (as in PASSOUT.handSound).
SND.muf.drop = function()
    soundBackFadeTimer = 0
    muteGame((SND.ic or SND.web) and "(file)" or "", nil, SND.muf.DROP)
end
-- The game sound starts coming back the muffled way, from wherever it is, over `dur` (no dur =
-- Hearing returns over). Hear game before you recover has nothing left to wait for.
SND.muf.back = function(dur)
    local U = SND.muf
    soundBackTimer = 0
    SND.back(dur or U.len[0], true)
    U.phase = soundCutActive and "back" or nil
end
-- A reset or recover (cancelDeathScreen, after its SND.back over the Lift time), or the level
-- ending (no lift: that SND.back has brought the sound back at once). With the game sound
-- muffled and on, it comes back over the Lift time the muffled way, the filter going off at AT;
-- with the sound silent (nothing to hear switch) or already back, off at once.
SND.muf.lift = function(lift)
    local U = SND.muf
    if U.phase and soundCutActive and SND.level > 0 then
        U.back(lift)
    else
        U.phase = nil
    end
end
-- "Test muffled hearing": the game sound out at once, as a blackout cuts it, and straight
-- back the muffled way, over Hearing returns over
SND.muf.test = function()
    muteGame((SND.ic or SND.web) and "(file)" or "")
    SND.muf.back()
end
-- The game's own value, worked out the way core_sounds does it: its inside modifier (a hidden
-- audio setting, 1 by default) to the 4th power while the camera is inside the player's car
-- (the driver's view and the other inside views), else 0.
SND.muf.game = function()
    local m = tonumber(settings.getValue('AudioInsideModifier')) or 1
    local inside = (core_camera and core_camera.isCameraInside(0, vec3(core_camera.getPositionXYZ()))) or 0
    return m * m * m * m * inside
end
-- every frame, after core_sounds (onPreRender; the sound's swell back runs in onUpdate, before
-- this, so its level is this frame's)
SND.muf.apply = function()
    local U = SND.muf
    if not U.phase then return end
    local off = U.phase == "back" and SND.level >= U.AT   -- back to AT: the filter off now, while it's quiet
    local ok, err = pcall(function()
        local v = U.game()
        if not off then v = math.max(v, 1) end
        Engine.Audio.getGlobalParams():setParameterValue("g_CamOnboard", v)
    end)
    if off or not ok then
        U.phase = nil                 -- over: nothing sent from now on (the sound keeps rising)
    end
    if not ok and not U.warned then   -- never guess the game's value: no muffle rather than a wrong one
        U.warned = true
        log('W', "DeathScreen", "Muffled hearing is off for now: couldn't set the game's sound filter (" .. tostring(err) .. ").")
    end
end

-- force = ignore the enabled flag (used by the Test button/keybind)
-- Builds the message (text + styling) portion of the JS opts string. Split out so its
-- ~15 text pointers don't count against triggerDeathScreen's upvalues (Lua caps at 60).
local function buildMessageOpts()
    if not showTextPtr[0] then return "" end
    local opts = ",text:" .. jsStr(ffi.string(textBuf))
        .. ",textColor:" .. jsStr(hexOf(colorArr))
        .. ",textSize:" .. math.floor(textSizePtr[0] + 0.5)
        .. ",textDelayMs:" .. math.floor(textDelayPtr[0] * 1000 + 0.5)
        .. ",subColor:" .. jsStr(hexOf(subColorArr))
        .. ",subSize:" .. math.floor(subSizePtr[0] + 0.5)
        .. ",pos:" .. textPosPtr[0]
        .. ",bold:" .. (textBoldPtr[0] and "true" or "false")
        .. ",italic:" .. (textItalicPtr[0] and "true" or "false")
        .. ",spacing:" .. math.floor(textSpacingPtr[0] + 0.5)
        .. ",font:" .. jsStr((FONTS[textFontPtr[0] + 1] or FONTS[1]).css)
    local sub = ffi.string(subBuf)
    if sub ~= "" then opts = opts .. ",sub:" .. jsStr(sub) end
    if textShadowPtr[0] then
        opts = opts .. ",shadow:true,shadowColor:" .. jsStr(hexOf(textShadowColorArr))
            .. ",shadowStr:" .. string.format("%.3f", textShadowStrPtr[0])
    end
    return opts
end

-- Tier 2: which side of the car took the hit, from the vehicle's velocity in its own
-- local frame at the trigger frame. Approximates impact side by direction of travel --
-- good for the common "you drove into something" case. Falls back to "front".
local ROLLOVER_Z = 0.35   -- up.z below this at impact = a rollover (on its side / roof)
local function impactDirection()
    local dir
    pcall(function()
        local veh = be:getPlayerVehicle(0)
        if not veh then return end
        local up = vec3(veh:getDirectionVectorUp())
        if up.z < ROLLOVER_Z then dir = "rollover"; return end
        -- delta-v = how the car got SLAMMED (approach velocity -> now). It points at the part
        -- that actually HIT, regardless of which way you were travelling (spins, clips, slides).
        -- approach velocity = the fastest sample in the damage window (just before the crush).
        local curVel = vec3(veh:getVelocity())
        local approachV, maxS = nil, -1
        for i = 1, #dmgWindow do
            local w = dmgWindow[i]
            if w.v and w.s and w.s > maxS then maxS = w.s; approachV = w.v end
        end
        local dv = approachV and (curVel - approachV) or (curVel * -1)   -- fallback: travel dir
        if dv:length() < 0.5 then dir = "front"; return end
        local fwd   = vec3(veh:getDirectionVector())
        local right = fwd:cross(up)
        local f, r = dv:dot(fwd), dv:dot(right)   -- dv points AWAY from the impact
        if math.abs(f) >= math.abs(r) then dir = (f <= 0) and "front" or "rear"
        else dir = (r <= 0) and "sideRight" or "sideLeft" end   -- driver = left (LHD)
    end)
    return dir
end

-- Pick the injury lines. `crashForce` sets the severity tier (1..4) over the trigger
-- threshold..full-blast range (nil Test = mid tier). `dir` picks the body region
-- (nil = random region, for a Test). `parts` reserved for Tier 3 (real part damage).
local function buildInjuryReport(crashForce, dir, injSpeed, cabin)
    local tone    = INJ.funny[0] and INJ.pools.funny or INJ.pools.clinical
    local ctxTone = INJ.funny[0] and INJ.context.funny or INJ.context.clinical
    local region  = dir or ({ "front", "rear", "sideLeft", "sideRight", "rollover" })[math.random(5)]
    local poolRegion = (region == "sideLeft" or region == "sideRight") and "side" or region
    -- severity tier from crash force (over threshold..full-blast range)
    local tier
    if crashForce then
        local thr  = thresholdPtr[0]
        local full = math.max(thr + 1, scaleFullPtr[0])
        local t = (crashForce - thr) / (full - thr)
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
        tier = 1 + math.floor(t * 3.999)
    else
        tier = math.random(2, 4)
    end
    if tier < 1 then tier = 1 elseif tier > 4 then tier = 4 end
    -- Speed matters, and DIRECTION changes survivability: a frontal crash (crumple zone +
    -- airbags) is far more survivable than a side/rollover at the same speed. Per-region
    -- speed tiers; injury tier = the harsher of the damage tier and the speed tier.
    if injSpeed then
        local th = INJ.sevSpeed[poolRegion] or INJ.sevSpeed.front
        local sc = INJ.tough[0]   -- survivability: higher = need more speed to reach each tier
        local st = (injSpeed >= th[3] * sc and 4) or (injSpeed >= th[2] * sc and 3) or (injSpeed >= th[1] * sc and 2) or 1
        if st > tier then tier = st end
    end
    -- Cabin-intrusion modulation (real deformation in the SEAT band; crumple-only crashes read
    -- 0.03-0.08 there). Front/rear have crumple zones: cabin intact = you live -- up to the speed
    -- where the deceleration alone is lethal (~200 km/h, scaled by Survivability). Sides have NO
    -- crumple (the rigid door transmits the hit), so no such mercy there. And crush that actually
    -- reaches the seat is always at least serious.
    if cabin then
        if (poolRegion == "front" or poolRegion == "rear") and cabin < 0.12 and tier > 3
            and (not injSpeed or injSpeed < 200 * INJ.tough[0]) then tier = 3 end
        if cabin >= 0.22 and tier < 3 then tier = 3 end
    end
    local rp = tone[poolRegion] or tone.front
    local n = math.min(tier, 3)                          -- up to 3 region injuries
    local chosen = {}
    local function drawFrom(src, k)                       -- k distinct random picks appended to chosen
        local order = {}
        for i = 1, #src do order[i] = i end
        for i = 1, math.min(k, #src) do
            local j = math.random(i, #src)
            order[i], order[j] = order[j], order[i]
            chosen[#chosen + 1] = src[order[i]]
        end
    end
    local primary   = (tier >= 3) and rp.major or rp.minor
    local secondary = (tier >= 3) and rp.minor or rp.major
    drawFrom(primary, n)
    if #chosen < n then drawFrom(secondary, n - #chosen) end   -- backfill if the band was short
    if tier == 4 and INJ.showFatal[0] and tone.fatal then chosen[#chosen + 1] = tone.fatal[math.random(#tone.fatal)] end
    local ctx = ctxTone[region] or ctxTone[poolRegion]         -- lead with the detected impact
    if ctx and INJ.showDir[0] then table.insert(chosen, 1, ctx) end
    return chosen
end

-- Deformation-based impact direction (Tier 3). While driving we keep a rolling pre-crash node
-- snapshot (snapshotDeform -> VE globals _dsSnap/_dsSnapPrev, body nodes only). On a crash we
-- freeze it and queryDeform() diffs the crushed state against it -- the baseline cancels, leaving
-- only crash movement -> a deformation centroid. onDeformResult() turns cy (front/back) + cz
-- (rollover) into the direction. Left/right isn't separable (car is long+narrow), so side /
-- ambiguous hits fall back to the delta-v guess (which keeps the driver/passenger flavour).
local function showInjuriesFor(force, dir, spd, cabin, elapsedMs)
    local list = buildInjuryReport(force, dir, spd, cabin)
    if not list or #list == 0 then return end
    local parts = {}
    for i = 1, #list do parts[i] = jsStr(list[i]) end
    -- Absolute delay measured from the crash, capped to land INSIDE the death screen's real
    -- on-screen window (DEF.blackMs = fadeIn+hold, already crash-force-scaled). This applies
    -- with the blackout off too: the overlay is merely transparent then, and it still tears
    -- itself (and the report) down at fadeIn+hold -- so an uncapped delay would reveal the
    -- report into an already-hidden overlay and nobody would ever see it.
    -- elapsedMs = time already spent before this call (the deform read).
    local totalMs = math.floor(INJ.delay[0] * 1000 + 0.5)
    if DEF.blackMs > 0 then
        -- Reserve a READABLE window at the end, not just a sliver: the report has its own
        -- 0.5s fade-in, so a small margin meant it was still fading in when the overlay tore
        -- it down (it flashed and vanished). 500ms fade-in + ~1s to actually read it.
        local capMs = DEF.blackMs - 1500
        if capMs < 0 then capMs = 0 end
        if totalMs > capMs then totalMs = capMs end
    end
    local revealMs = totalMs - (elapsedMs or 0)
    if revealMs < 0 then revealMs = 0 end
    pcall(function()
        be:executeJS("window.__DeathScreen && window.__DeathScreen.showInjuries([" ..
            table.concat(parts, ",") .. "]," .. math.floor(INJ.size[0] + 0.5) .. "," .. jsStr(hexOf(INJ.color)) .. "," .. revealMs .. ");")
    end)
end
local function onDeformResult(cx, cy, cz, tot, b1, b2, b3, b4, b5)
    if not DEF.pend then return end
    local p = DEF.pend; DEF.pend = nil
    local dir
    if tot and tot > 0.5 and cy then     -- clear deformation -> trust it for front / rear / rollover
        if cz and cz > 0.85 then dir = "rollover"
        elseif cy < -0.35 then dir = "front"
        elseif cy > 0.4 then
            -- door hits masquerade as "rear": doors are rigid (impact beams), so the soft rear
            -- quarter takes the visible crush. If the impulse was clearly LATERAL, it was a side hit.
            if p.fb == "sideLeft" or p.fb == "sideRight" then dir = p.fb else dir = "rear" end
        end
    end
    showInjuriesFor(p.force, dir or p.fb, p.spd, b3, 500)   -- b3 = seat-band crush -> cabin-intrusion severity; 500ms = the deform-read delay already spent
end
local function snapshotDeform()
    local veh = be:getPlayerVehicle(0)
    if not veh then return end
    pcall(function()
        veh:queueLuaCommand([[
            local nodes = v and v.data and v.data.nodes
            if not nodes then return end
            local fwd, up = obj:getDirectionVector(), obj:getDirectionVectorUp()
            local right = fwd:cross(up)
            _dsSnapPrev = _dsSnap
            _dsSnap = {}
            for _, n in pairs(nodes) do
                if n.cid and not n.wheelID then
                    local p = obj:getNodePosition(n.cid)
                    _dsSnap[n.cid] = { p:dot(right), p:dot(fwd), p:dot(up) }
                end
            end
        ]])
    end)
end
local function queryDeform()
    local veh = be:getPlayerVehicle(0)
    if not veh then onDeformResult(0, 0, 0, 0); return end
    pcall(function()
        veh:queueLuaCommand([[
            local snap = _dsSnapPrev or _dsSnap
            local nodes = v and v.data and v.data.nodes
            if not snap or not nodes then
                obj:queueGameEngineLua('if extensions.DeathScreen and extensions.DeathScreen.onDeformResult then extensions.DeathScreen.onDeformResult(0,0,0,0) end'); return
            end
            local fwd, up = obj:getDirectionVector(), obj:getDirectionVectorUp()
            local right = fwd:cross(up)
            -- longitudinal extent from rest positions (front = most-negative y per our probes)
            local minY, maxY = 1e9, -1e9
            for _, n in pairs(nodes) do
                if n.pos and n.cid and not n.wheelID then
                    if n.pos.y < minY then minY = n.pos.y end
                    if n.pos.y > maxY then maxY = n.pos.y end
                end
            end
            local len = maxY - minY
            if len < 0.01 then len = 0.01 end
            local cx, cy, cz, tot = 0, 0, 0, 0
            local b1, b2, b3, b4, b5 = 0, 0, 0, 0, 0   -- deformation by fifth of the car, nose->tail
            for _, n in pairs(nodes) do
                if n.cid and n.pos and not n.wheelID and snap[n.cid] then
                    local p = obj:getNodePosition(n.cid)
                    local s = snap[n.cid]
                    local dx, dy, dz = p:dot(right) - s[1], p:dot(fwd) - s[2], p:dot(up) - s[3]
                    local mag = math.sqrt(dx * dx + dy * dy + dz * dz)
                    cx, cy, cz, tot = cx + n.pos.x * mag, cy + n.pos.y * mag, cz + n.pos.z * mag, tot + mag
                    local bi = math.floor(((n.pos.y - minY) / len) * 5) + 1
                    if bi < 1 then bi = 1 elseif bi > 5 then bi = 5 end
                    if bi == 1 then b1 = b1 + mag elseif bi == 2 then b2 = b2 + mag
                    elseif bi == 3 then b3 = b3 + mag elseif bi == 4 then b4 = b4 + mag
                    else b5 = b5 + mag end
                end
            end
            if tot < 0.001 then
                obj:queueGameEngineLua('if extensions.DeathScreen and extensions.DeathScreen.onDeformResult then extensions.DeathScreen.onDeformResult(0,0,0,0) end')
            else
                obj:queueGameEngineLua(string.format('if extensions.DeathScreen and extensions.DeathScreen.onDeformResult then extensions.DeathScreen.onDeformResult(%.3f,%.3f,%.3f,%.2f,%.3f,%.3f,%.3f,%.3f,%.3f) end',
                    cx / tot, cy / tot, cz / tot, tot, b1 / tot, b2 / tot, b3 / tot, b4 / tot, b5 / tot))
            end
        ]])
    end)
end

--------------------------------------------------------------------------------
-- RESPAWN PROTECTION + BLOCKED CONTROLS
--------------------------------------------------------------------------------
-- Respawn protection: after a reset, recover, spawn or car switch, nothing fires for
-- DRIVER.protect seconds (e.g. someone rear-ending you right after you respawn online).
-- It holds back the same things as the post-blackout cooldown: the death screen, slow-mo
-- on its own and passing out. The crash blur and damage flash still react. It has its own
-- timer (counted down in onUpdate) so lowering the slider can cut it short.
DRIVER.protectNow = function()
    DRIVER.left = DRIVER.protect[0]
end
-- When respawn protection or the 2 s lock after a death screen ends, forget the crash damage
-- and sudden stop from during it. Both are held for WINDOW_SEC, so a hit it held back could
-- otherwise black you out the moment it ends. Only hits after it count.
DRIVER.forget = function()
    dmgWindow = {}; recentDamage = 0   -- the damage it held back...
    STOP.reset()                       -- ...and the sudden stop that came with it
end

-- Blocked controls run in the car's own Lua, through the game's per-input source switch
-- (input.setAllowedInputSource; the force-feedback calibration uses it to keep your wheel
-- from steering). While "DeathScreen" is the only allowed source, the player's steering,
-- throttle, brake, clutch and parking brake don't reach the car, but the game still
-- records them (input.lastInputs), so on release whatever you're holding takes effect at
-- once. Zeros sent under our own source let go of the pedals and the wheel; the parking
-- brake keeps its setting. A parked car's handbrake key TOGGLES (input.toggleEvent), which
-- skips the source switch, so that is held off too. The handbrake is only re-applied on
-- release if it was pressed while dead (a stale value could undo a toggled-on handbrake).
DRIVER.BLOCK_CMD = [[
    if not (input and input.setAllowedInputSource and input.state) then return end
    for _, t in ipairs({"steering", "throttle", "brake", "clutch", "parkingbrake"}) do
        input.setAllowedInputSource(t, "DeathScreen", true)
    end
    for _, t in ipairs({"steering", "throttle", "brake", "clutch"}) do
        local s = input.state[t]
        if s then input.event(t, 0, s.filter, s.angle, s.lockType, s.osClockHP, "DeathScreen") end
    end
    local held = input.lastInputs and input.lastInputs["local"]
    if held then held.parkingbrake = nil end
    if not _dsToggleEvent and input.toggleEvent then
        local toggle = input.toggleEvent
        _dsToggleEvent = toggle
        input.toggleEvent = function(t, ...) if t ~= "parkingbrake" then return toggle(t, ...) end end
    end
]]
DRIVER.UNBLOCK_CMD = [[
    if not (input and input.allowedInputSources and input.state) then return end
    local held = (input.lastInputs and input.lastInputs["local"]) or {}
    for _, t in ipairs({"steering", "throttle", "brake", "clutch", "parkingbrake"}) do
        local a = input.allowedInputSources[t]
        if a and a.DeathScreen then
            a.DeathScreen = nil
            if next(a) == nil then input.setAllowedInputSource(t, nil) end
            local s = input.state[t]
            if s and held[t] ~= nil then input.event(t, held[t], s.filter, s.angle, s.lockType, s.osClockHP) end
        end
    end
    if _dsToggleEvent then input.toggleEvent = _dsToggleEvent; _dsToggleEvent = nil end
]]
-- block the player's car once per death screen; DRIVER.vid remembers which car, so the
-- right one is released even after a car switch
DRIVER.blockNow = function()
    if not DRIVER.block[0] or DRIVER.vid then return end
    local veh = be:getPlayerVehicle(0)
    if not veh then return end
    DRIVER.vid = be:getPlayerVehicleID(0)
    pcall(function() veh:queueLuaCommand(DRIVER.BLOCK_CMD) end)
end
DRIVER.unblock = function()
    local vid = DRIVER.vid
    if not vid then return end
    DRIVER.vid = nil
    pcall(function()
        local veh = be:getObjectByID(vid)
        if veh then veh:queueLuaCommand(DRIVER.UNBLOCK_CMD) end
    end)
end

-- "Hazard lights after a crash": switched on in the car's own Lua with the game's hazard
-- switch (electrics.set_warn_signal, what the hazard key uses), only when a crash or an
-- upside-down pass-out triggers, and left alone if they're already on (switching them on
-- again would restart the blink). That's all: the game itself switches hazards (and turn
-- signals) off on every reset and recover/rewind (0.40.6 lua/vehicle/ai.lua,
-- resetInternalStates), so the mod never switches them off or keeps track of them.
DRIVER.HAZ_ON_CMD = [[
    if not (electrics and electrics.set_warn_signal and electrics.values) then return end
    if (electrics.values.hazard_enabled or 0) == 1 then return end
    electrics.set_warn_signal(true)
]]
DRIVER.hazardsNow = function()
    if not DRIVER.hazards[0] then return end
    local veh = be:getPlayerVehicle(0)
    if not veh then return end
    pcall(function() veh:queueLuaCommand(DRIVER.HAZ_ON_CMD) end)
end

local function triggerDeathScreen(force, crashForce, held, injSpeed, drown)
    if isShowing then return end
    -- crash blackout is gated by 'Enable blackout'; a pass-out (held) is its own trigger
    -- and only needs the global 'Enabled', so it works even with the blackout turned off
    if not force and not enabledPtr[0] then return end
    if not force and not held and not (blackoutPtr[0] or showTextPtr[0] or INJ.on[0]) then return end   -- need black, message, or injury to show

    installUI(true)   -- forced: re-sends the overlay in case the UI page was reloaded (no-op if it's there)
    if not uiInstalled then return end

    -- Optionally scale the blackout with how hard the crash was (Kyle's idea):
    -- at the trigger threshold -> "Min blackout" length + "Min darkness"; at
    -- "Full-blast force" (and above) -> the full "Blackout length" + "Darkness".
    -- A manual test uses the full one.
    local holdSec = durationPtr[0]
    local darkVal = blackoutPtr[0] and opacityPtr[0] or 0   -- no blackout = transparent; message/injury still show over gameplay
    if blackoutPtr[0] and scalePtr[0] and crashForce then
        local thr  = thresholdPtr[0]
        local full = math.max(thr + 1, scaleFullPtr[0])
        local t = (crashForce - thr) / (full - thr)
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
        local minDur = math.min(scaleMinPtr[0], durationPtr[0])
        holdSec = minDur + (durationPtr[0] - minDur) * t
        local minDark = math.min(scaleMinDarkPtr[0], opacityPtr[0])
        darkVal = minDark + (opacityPtr[0] - minDark) * t
    end

    -- A passout is a faint, not an impact: fade to black GRADUALLY (its own timer),
    -- instead of the crash's near-instant snap. Drowning has its own (slower) fade.
    local fadeInMs  = math.floor((held and (drown and PASSOUT.drownFadeIn[0] or PASSOUT.fadeIn[0]) or fadeInPtr[0]) * 1000 + 0.5)
    local holdMs    = math.floor(holdSec * 1000 + 0.5)
    local fadeOutMs = math.floor(fadeOutPtr[0] * 1000 + 0.5)
    -- The overlay (and with it the injury report) is torn down at fadeIn+hold whether or not
    -- the blackout is on -- "blackout off" only makes it transparent, it still hosts the text.
    -- Stash the REAL visible window so the injury delay can be capped inside it (holdSec is
    -- already crash-force-scaled here, so this follows a shortened blackout too).
    DEF.blackMs = fadeInMs + holdMs

    local opts = "{fadeInMs:" .. fadeInMs
        .. ",holdMs:" .. holdMs
        .. ",fadeOutMs:" .. fadeOutMs
        .. ",bg:" .. string.format("%.3f", darkVal)
    if vignettePtr[0] then
        opts = opts .. ",vignette:true,tint:" .. jsStr(hexOf(tintArr))
        opts = opts .. ",vignetteAfterMs:" .. (vignetteAfterPtr[0] and (fadeInMs + 120) or 0)
        opts = opts .. ",vigFadeInMs:"  .. (vigFadeInPtr[0]  and math.floor(vigFadeInDurPtr[0]  * 1000 + 0.5) or 0)
        opts = opts .. ",vigFadeOutMs:" .. (vigFadeOutPtr[0] and math.floor(vigFadeOutDurPtr[0] * 1000 + 0.5) or 0)
    end
    if held then opts = opts .. ",hold:true" end   -- passout: hold the black until released
    if INJ.on[0] then opts = opts .. ",injPos:" .. INJ.pos[0] end   -- injury report position (0 auto)
    opts = opts .. buildMessageOpts()   -- message text/style opts (own fn: keeps triggerDeathScreen under the 60-upvalue cap)
    opts = opts .. "}"

    -- Player has the game UI hidden (Alt+U)? Our overlay lives inside the CEF layer, so it
    -- would draw nothing. Bring CEF back for the duration -- BEFORE the show below, so the
    -- layer is live by the time the overlay fades in. Latched, and any pending restore from
    -- a previous screen is cancelled so it can't fire mid-blackout and black us out again.
    UIAPPS.restoreT = 0
    if UIAPPS.forceCef[0] and not UIAPPS.cefForced then
        pcall(function()
            if ui_visibility and ui_visibility.getCef and not ui_visibility.getCef() then
                UIAPPS.cefForced = true
                ui_visibility.setCef(true)
            end
        end)
    end

    pcall(function()
        be:executeJS("window.__DeathScreen && window.__DeathScreen.show(" .. opts .. ");")
    end)

    isShowing   = true
    heldActive  = held or false
    PASSOUT.drowning = drown or false   -- a drowning hold lifts out of the water, not by flipping back over
    PASSOUT.forced   = force or false   -- Test button / other mods: never kept black under water
    PASSOUT.waitT    = 0                -- not kept black in the water (see PASSOUT.updateDrown)
    activeTimer = (fadeInMs + holdMs + fadeOutMs) / 1000 + 0.25   -- (ignored while heldActive)
    DRIVER.blockNow()   -- "Block controls while dead" (released in onUpdate as the screen clears)
    if not force and not drown then DRIVER.hazardsNow() end   -- "Hazard lights after a crash": crash or upside-down pass-out, not the Test button or drowning
    -- Hide the game's UI apps for the duration (the minimap otherwise sits on top of the
    -- black). Latched so the restore in restoreHiddenUI() only fires if we actually hid them.
    if UIAPPS.hide[0] and not UIAPPS.hidden then
        UIAPPS.hidden = true
        pcall(function() if guihooks then guihooks.trigger('ShowApps', false) end end)
    end
    if hideUIPtr[0] and windowOpen[0] then   -- get the settings window out of the shot
        windowOpen[0] = false
        uiHiddenByTrigger = true
    end
    soundBackFadeTimer = 0
    -- Which sound this trigger plays: the main death sound on a crash; on a pass-out
    -- (only if opted in) the pass-out sound, or the main one if that field is blank.
    -- Drowning has its own opt-in, sound and volume (a blank sound = the main one too).
    -- Resolved up front so the sound-cut's channel handling and the playback agree.
    local soundEv, soundVol = "", soundVolPtr[0]
    local optIn = PASSOUT.playSound[0]
    if drown then optIn = PASSOUT.drownPlaySound[0] end   -- drowning's own switch
    if soundPtr[0] and (not held or optIn) then
        soundEv = ffi.string(soundEventBuf)
        if held then
            local ps = ffi.string(drown and PASSOUT.drownSoundBuf or PASSOUT.soundBuf)
            if ps ~= "" then soundEv = ps end
            soundVol = drown and PASSOUT.drownSoundVol[0] or PASSOUT.soundVol[0]   -- each has its own volume
        end
    end
    local cut = soundCutPtr[0]
    if drown then cut = PASSOUT.drownCut[0] end   -- drowning has its own sound settings
    if cut then
        muteGame(soundEv, drown and PASSOUT.drownSndOut[0])   -- drowning can fade it out instead of cutting it at once
        -- hear-before-you-see only for a timed blackout; a held passout stays cut until release
        soundBackTimer = (not held and soundBackPtr[0]) and math.max(0.05, soundBackAtPtr[0]) or 0
    else
        soundBackTimer = 0
    end
    if soundEv ~= "" then playDeathSound(soundEv, soundVol, held and (drown and "drown" or "flip") or "crash") end
    if SM.on[0] and not held then triggerSlowmo(crashForce) end   -- no indefinite slow-mo for a held passout
    armRecoveryBlur()   -- fires when the black starts lifting (handled in onUpdate / on release)
    SND.onBlackout(held, fadeInMs / 1000, cut)   -- heartbeat waits for you to come to; a crash's ringing; muffle
    -- Injury report: on a real crash, query deformation for the direction then show it async
    -- (onDeformResult); a manual Test has no crash, so show one immediately with a random region.
    if INJ.on[0] and not held then
        if crashForce and INJ.deform[0] then
            DEF.pend = { force = crashForce, spd = injSpeed, fb = impactDirection() }
            DEF.queryT = 0.5
        elseif crashForce then
            showInjuriesFor(crashForce, impactDirection(), injSpeed, 0)   -- impulse-only mode (deform detection off)
        else
            showInjuriesFor(nil, nil, injSpeed, 0)
        end
    end
    -- clear the window so the same crash can't re-trigger the instant the cooldown ends
    dmgWindow = {}
    recentDamage = 0
end

-- Slow-mo WITHOUT the blackout: a crash still triggers bullet-time even though the
-- death screen is off (Need for Speed Shift / GRID style). Mirrors the death-screen
-- cooldown + damage-window clear so a tumbling wreck can't re-fire it every frame.
local function triggerSlowmoOnly(crashForce)
    if isShowing or slowmoActive then return end
    triggerSlowmo(crashForce)
    cooldownTimer = RETRIGGER_COOLDOWN
    dmgWindow = {}
    recentDamage = 0
end

--------------------------------------------------------------------------------
-- DAMAGE VIGNETTE  (FPS-style edge flash on any crash; independent of blackout)
--------------------------------------------------------------------------------
-- feed a "hit" to the browser animation: it ADDS `boost` to the strength (up to
-- `cap`), reaching in up to `coverMax`, then fades on its own. Because it's
-- additive, hitting again mid-effect stacks like it used to.
local function sendDamageHit(boost, coverMax, cap)
    installUI()
    if not uiInstalled then return end
    pcall(function()
        be:executeJS("window.__DeathScreen && window.__DeathScreen.damage(" ..
            string.format("%.3f", boost) .. "," .. string.format("%.3f", coverMax) .. "," ..
            jsStr(hexOf(DVIG.color)) .. "," .. math.floor(DVIG.fade[0] * 1000 + 0.5) .. "," ..
            string.format("%.3f", cap) .. "," .. string.format("%.3f", DVIG.soft[0]) .. ");")
    end)
end

local function dmgClear()
    if not uiInstalled then return end
    pcall(function() be:executeJS("window.__DeathScreen && window.__DeathScreen.clearDamage();") end)
end

local function updateDamageVignette(dt)
    if not (enabledPtr[0] and DVIG.on[0]) then   -- global master + own toggle
        if dmgVigWasOn then dmgClear(); dmgVigWasOn = false end
        dmgAccum = 0
        return
    end
    dmgVigWasOn = true
    dmgAccum = dmgAccum + (frameDamageDelta or 0)
    dmgVigThrottle = dmgVigThrottle - (dt or 0)
    if dmgVigThrottle <= 0 then
        dmgVigThrottle = 0.04
        -- only feed a hit when fresh damage arrived (and not under a blackout).
        -- boost is based on THIS batch of damage (dmgAccum) so repeated hits add up.
        if dmgAccum > 0 and not isShowing then
            local cap = DVIG.max[0]
            local hitP = math.min(1, dmgAccum / math.max(1, DVIG.full[0]))
            sendDamageHit(hitP * cap, DVIG.cover[0], cap)
        end
        dmgAccum = 0
    end
end

--------------------------------------------------------------------------------
-- DETECTION  (runs every frame in onUpdate)
--------------------------------------------------------------------------------
-- Sudden stop: feed this frame's velocity (m/s vector) and it works out the biggest
-- change against any sample from the last STOP.dt seconds. Vector difference, so a
-- side hit or a bounce off a wall counts too, not just braking straight down. The
-- result is held for the crash window (WINDOW_SEC) so a stop that happened a moment
-- before the damage piled up still counts. Fixed arrays, so no per-frame garbage.
STOP.update = function(now, vx, vy, vz)
    local S = STOP
    local i = S.i % S.N + 1
    S.i = i
    S.t[i], S.x[i], S.y[i], S.z[i] = now, vx, vy, vz
    if S.n < S.N then S.n = S.n + 1 end
    local best2, j = 0, i
    for k = 2, S.n do
        j = (j - 2) % S.N + 1                          -- one sample further back (wraps)
        if k > 2 and now - S.t[j] > S.dt then break end  -- (always use the previous one: low fps)
        local dx, dy, dz = vx - S.x[j], vy - S.y[j], vz - S.z[j]
        local d2 = dx * dx + dy * dy + dz * dz
        if d2 > best2 then best2 = d2 end
    end
    local kmh = math.sqrt(best2) * 3.6
    if kmh >= S.peak or now - S.peakT > WINDOW_SEC then S.peak = kmh; S.peakT = now end
    if kmh > S.best then S.best = kmh end
end
-- forget the velocity history (vehicle switch / reset / repair: a teleport isn't a crash)
STOP.reset = function()
    STOP.n = 0; STOP.peak = 0; STOP.peakT = 0
end

local function updateDetection(dtReal)
    uiClock = uiClock + (dtReal or 0)
    frameDamageDelta = 0     -- reset each frame; set below when new damage arrives

    local vid = be:getPlayerVehicleID(0)
    if vid == nil or vid < 0 then return end
    local mo = map and map.objects and map.objects[vid]
    if not mo then return end

    local dmg = mo.damage or 0

    -- (re)sync on vehicle switch / spawn so pre-existing damage isn't counted
    if vid ~= lastVid then
        lastVid = vid
        lastDamage = dmg
        dmgWindow = {}
        recentDamage = 0
        peakDamage = 0        -- fresh vehicle, fresh peak
        STOP.reset(); STOP.best = 0
        DRIVER.protectNow()   -- respawn protection: a new or switched-to car
        return
    end

    local delta = dmg - lastDamage
    lastDamage = dmg
    -- damage dropped => the car was repaired/reset; resync and clear the peak
    if delta < 0 then
        dmgWindow = {}
        recentDamage = 0
        peakDamage = 0
        STOP.reset(); STOP.best = 0
        DRIVER.protectNow()   -- respawn protection: repaired / reset / replaced
        return
    end

    local speed = (mo.vel and mo.vel:length() * 3.6) or 0
    DEF.speed = speed
    if mo.vel then STOP.update(uiClock, mo.vel.x, mo.vel.y, mo.vel.z) end

    if delta > 0 then
        frameDamageDelta = delta     -- feed the damage vignette
        dmgWindow[#dmgWindow + 1] = { t = uiClock, d = delta, s = speed, v = mo.vel and vec3(mo.vel) or nil }
        recentDamage = recentDamage + delta
    end

    -- evict entries older than the window
    local cutoff = uiClock - WINDOW_SEC
    while dmgWindow[1] and dmgWindow[1].t < cutoff do
        recentDamage = recentDamage - dmgWindow[1].d
        table.remove(dmgWindow, 1)
    end
    if recentDamage < 0 then recentDamage = 0 end

    if recentDamage > peakDamage then peakDamage = recentDamage end

    if isShowing then return end

    -- Crash blur fires on its OWN (usually lower) threshold, so it triggers on
    -- ordinary crashes -- not just death-screen-level ones. Works with the blackout
    -- off (but still respects the global master); triggerBlur() self-guards so a
    -- sustained crash won't re-fire it.
    if enabledPtr[0] and BLUR.on[0] and recentDamage >= BLUR.trig[0] then
        triggerBlur()
    end

    if recentDamage >= thresholdPtr[0] then
        -- Use the fastest speed during the crash window (the approach speed) for
        -- BOTH the "min speed" gate and the readout: by the trigger frame the car
        -- has already crushed into the wall and slowed, so the current speed reads
        -- too low and could wrongly fail the gate on a hard, fast-stopping crash.
        local impactSpeed = speed
        for i = 1, #dmgWindow do
            if dmgWindow[i].s and dmgWindow[i].s > impactSpeed then impactSpeed = dmgWindow[i].s end
        end
        -- and (optionally) a real sudden stop in the same crash window, so damage that
        -- piles up without a hard impact (heavy vehicle, slow crush) doesn't count
        local stopOk = (not STOP.on[0]) or STOP.peak >= STOP.kmh[0]
        if impactSpeed >= minSpeedPtr[0] and stopOk and enabledPtr[0] and cooldownTimer <= 0 and DRIVER.left <= 0 then
            if blackoutPtr[0] or showTextPtr[0] or INJ.on[0] then   -- black screen, OR just the message/injury over gameplay
                lastReason = string.format("%.0f dmg @ %d km/h, stop %d km/h", recentDamage,
                    math.floor(impactSpeed + 0.5), math.floor(STOP.peak + 0.5))
                triggerDeathScreen(false, recentDamage, nil, impactSpeed)
            elseif SM.on[0] then                         -- no overlay content, only slow-mo: bullet-time alone
                lastReason = string.format("slow-mo: %.0f dmg @ %d km/h, stop %d km/h", recentDamage,
                    math.floor(impactSpeed + 0.5), math.floor(STOP.peak + 0.5))
                triggerSlowmoOnly(recentDamage)
            end
        end
    end
end

--------------------------------------------------------------------------------
-- SETTINGS WINDOW  (imgui)
--------------------------------------------------------------------------------
local THEME = {
    { im.Col_WindowBg,         im.ImVec4(0.06, 0.03, 0.03, 0.97) },
    { im.Col_PopupBg,          im.ImVec4(0.09, 0.04, 0.04, 0.98) },  -- dropdown / tooltip background (match the window's dark red)
    { im.Col_TitleBg,          im.ImVec4(0.12, 0.04, 0.04, 0.95) },
    { im.Col_TitleBgActive,    im.ImVec4(0.35, 0.08, 0.08, 0.98) },
    { im.Col_Border,           im.ImVec4(0.70, 0.20, 0.20, 0.45) },
    { im.Col_Text,             im.ImVec4(0.94, 0.90, 0.90, 1.00) },
    { im.Col_TextDisabled,     im.ImVec4(0.60, 0.50, 0.50, 1.00) },
    { im.Col_FrameBg,          im.ImVec4(0.20, 0.07, 0.07, 0.60) },
    { im.Col_FrameBgHovered,   im.ImVec4(0.30, 0.10, 0.10, 0.70) },
    { im.Col_FrameBgActive,    im.ImVec4(0.40, 0.12, 0.12, 0.80) },
    { im.Col_Button,           im.ImVec4(0.45, 0.12, 0.12, 0.90) },
    { im.Col_ButtonHovered,    im.ImVec4(0.62, 0.16, 0.16, 0.95) },
    { im.Col_ButtonActive,     im.ImVec4(0.78, 0.20, 0.20, 1.00) },
    { im.Col_SliderGrab,       im.ImVec4(0.82, 0.25, 0.25, 0.90) },
    { im.Col_SliderGrabActive, im.ImVec4(0.96, 0.36, 0.36, 1.00) },
    { im.Col_CheckMark,        im.ImVec4(0.96, 0.36, 0.36, 1.00) },
    { im.Col_Header,           im.ImVec4(0.30, 0.09, 0.09, 0.85) },
    { im.Col_HeaderHovered,    im.ImVec4(0.45, 0.13, 0.13, 0.90) },
    { im.Col_HeaderActive,     im.ImVec4(0.55, 0.16, 0.16, 1.00) },
}

local function pushTheme()
    local nCol, nVar = 0, 0
    for _, c in ipairs(THEME) do
        if pcall(im.PushStyleColor2, c[1], c[2]) then nCol = nCol + 1 end
    end
    if pcall(im.PushStyleVar1, im.StyleVar_WindowRounding, 8) then nVar = nVar + 1 end
    if pcall(im.PushStyleVar1, im.StyleVar_FrameRounding,  5) then nVar = nVar + 1 end
    if pcall(im.PushStyleVar1, im.StyleVar_GrabRounding,   4) then nVar = nVar + 1 end
    return nCol, nVar
end

local function popTheme(nCol, nVar)
    if nVar > 0 then pcall(im.PopStyleVar, nVar) end
    if nCol > 0 then pcall(im.PopStyleColor, nCol) end
end

-- A small "(?)" you hover for an explanation, so the window isn't a wall of text.
local function helpMarker(tip)
    if not tip then return end
    im.SameLine()
    im.TextDisabled("(?)")
    if im.IsItemHovered() then
        im.BeginTooltip()
        im.PushTextWrapPos(im.GetFontSize() * 24)
        im.TextUnformatted(tip)          -- unformatted so '%' in tips is safe
        im.PopTextWrapPos()
        im.EndTooltip()
    end
end

-- Checkbox with an optional hover "(?)". Returns true when toggled.
local function checkbox(label, ptr, tip)
    local changed = im.Checkbox(label, ptr)
    helpMarker(tip)
    return changed
end

-- Collapsible section header. Returns true when the section is open, and REMEMBERS
-- the open/closed state across restarts: we force imgui to our stored state each
-- frame (Cond_Always) then read back the header's result, so a user click flips it
-- and we persist the change. `defaultOpen` only seeds the very first run.
local function section(label, defaultOpen)
    local cur = sectionOpen[label]
    if cur == nil then cur = (defaultOpen == true); sectionOpen[label] = cur end
    im.SetNextItemOpen(cur, im.Cond_Always)
    -- "##section" = the header's own ImGui ID (it shows only the label), so a header never clashes
    -- with a widget of the same name, like the Sound section and the death sound's Sound list
    local open = im.CollapsingHeader1(label .. "##section")
    if open ~= cur then
        sectionOpen[label] = open
        sectionDirty = true
    end
    return open
end

-- true once the user has bound a key to the settings-toggle action, so we can hide
-- the "bind a key" reminders the moment they do it. getControlForAction returns the
-- bound control (or nil); its cache is invalidated whenever bindings change, so this
-- updates live within a frame or two of binding in the controls menu.
local function settingsKeybindBound()
    local ok, ctrl = pcall(function()
        return core_input_bindings and core_input_bindings.getControlForAction
            and core_input_bindings.getControlForAction("toggleDeathScreenUI")
    end)
    return ok and ctrl ~= nil
end

-- A slider you can RIGHT-CLICK to type an exact value into (same as redline).
-- Right-click swaps it for an input box until it loses focus, then the typed
-- value is clamped back into [minv, maxv]. Optional hover "(?)". The bar is
-- narrowed so the label + marker have room. Returns true when the value changed.
local editField = nil
local function slider(id, label, ptr, minv, maxv, fmt, tip)
    im.PushItemWidth(im.GetContentRegionAvailWidth() * 0.52)
    local changed = false
    if editField == id then
        if im.InputFloat(label, ptr, 0, 0, "%.3f") then changed = true end
        if im.IsItemDeactivated() then
            ptr[0] = math.max(minv, math.min(maxv, ptr[0]))
            editField = nil
            changed = true
        end
    else
        if im.SliderFloat(label, ptr, minv, maxv, fmt) then changed = true end
        if im.IsItemHovered() and im.IsMouseClicked(1) then editField = id end
    end
    im.PopItemWidth()
    helpMarker(tip)
    return changed
end

-- "Heartbeat and tinnitus" section (on SND, not a new local: the main chunk is at LuaJIT's
-- 200-locals cap). Drawn by drawEffects, between Sound and Damage flash.
SND.drawUI = function()
    local dirty = false
    if section("Heartbeat and tinnitus", false) then
        local H, R, U, adv = SND.heart, SND.ring, SND.muf, not UIAPPS.simple
        if checkbox("Heartbeat on recovery", H.on,
            "As you come to after any blackout (a crash, passing out or drowning), you hear your heart pounding and slowing down, and the screen edges pulse with each beat. The game's UI makes the sound itself (no sound file needed), so 'Cut game sound' never silences it. It follows your Master volume (Options > Audio) and plays on Windows' default sound output. Preview it with 'Test death screen' at the bottom, or 'Test heartbeat' in the Advanced view.") then dirty = true end
        if H.on[0] then
            if slider("hbvol", "Heartbeat volume", H.vol, 0.0, 1.0, "%.2f",
                "How loud the heartbeat is. It also follows your Master volume: Master at 0 = silent.") then dirty = true end
            if adv then
                if slider("hblen", "Heartbeat length", H.len, 1.0, 20.0, "%.1f s",
                    "How long you hear it after you come to. It fades out towards the end.") then dirty = true end
                if slider("hbrate", "Heart rate at first", H.rateA, 40.0, 200.0, "%.0f bpm",
                    "How fast it beats as you come to (beats per minute).") then dirty = true end
                if slider("hbcalm", "Heart rate at the end", H.rateB, 40.0, 200.0, "%.0f bpm",
                    "How fast it beats by the end. Lower than at first = it calms down; the same = a steady beat.") then dirty = true end
                if checkbox("Pulse the screen edges", H.pulse,
                    "The screen edges pulse with each beat, fading with it. Off = sound only.") then dirty = true end
                if H.pulse[0] then
                    if im.ColorEdit3("Pulse color", H.color) then dirty = true end
                    im.SameLine()
                    if im.Button("Reset##pulsecol") then
                        for i = 0, 2 do H.color[i] = im.Float(H.DEF_COLOR[i + 1]) end
                        dirty = true
                    end
                    if slider("hbstr", "Pulse strength", H.str, 0.05, 1.0, "%.2f",
                        "How strongly the edges pulse.") then dirty = true end
                end
                if im.Button("Test heartbeat") then SND.heartNow() end
            end
        end
        if checkbox("Tinnitus after a crash", R.on,
            "A short, quiet ringing in your ears after a crash (not after passing out or drowning). It starts with the crash, rings while the screen is black and fades as your hearing comes back. Made by the game's UI like the heartbeat, so 'Cut game sound' doesn't silence it, and it follows your Master volume.") then dirty = true end
        if R.on[0] then
            if slider("tinvol", "Tinnitus volume", R.vol, 0.0, 1.0, "%.2f",
                "How loud the ringing is. Capped so it can't hurt your ears: at 1.00 it's a tenth of full loudness. With 'Cut game sound' off it rings 2.5 times louder (up to a quarter), so you hear it over the game sound. It also follows your Master volume.") then dirty = true end
            if adv then
                if slider("tinlen", "Tinnitus length", R.len, 0.5, 15.0, "%.1f s",
                    "How long it rings. It fades out over most of that time.") then dirty = true end
                if slider("tinhz", "Tinnitus pitch", R.hz, 1000.0, 8000.0, "%.0f Hz",
                    "How high the ringing is. Lower it if it's unpleasant.") then dirty = true end
                -- As you come to and Both need the muffle (over the full game sound it can't be heard):
                -- without it they're greyed out, one already picked stays picked, and it rings at the crash.
                local noMuf = not U.on[0]
                im.Text("When it rings:"); im.SameLine()
                if im.RadioButton2("At the crash##ring", R.when, 0) then dirty = true end
                if noMuf then im.BeginDisabled() end
                im.SameLine(); if im.RadioButton2("As you come to##ring", R.when, 1) then dirty = true end
                im.SameLine(); if im.RadioButton2("Both##ring", R.when, 2) then dirty = true end
                if noMuf then im.EndDisabled() end
                im.SameLine(); helpMarker("At the crash: it starts with the crash and rings while the screen is black. As you come to: it starts as the black lifts, so you hear it as the game sound comes back, as loud as with 'Cut game sound' off. Both: at the crash and again as you come to. As you come to and Both need Muffled hearing on recovery (under Sound): without it, it rings at the crash.")
                if noMuf then   -- (wrapped at the window's edge)
                    im.PushTextWrapPos(0); im.TextDisabled("As you come to and Both need Muffled hearing on recovery (under Sound); without it, it rings at the crash."); im.PopTextWrapPos()
                end
                if im.Button("Test tinnitus") then SND.ringNow() end
            end
        end
    end
    return dirty
end

-- Under each death sound's picker: its volume, fade in and fade out, where they work. kind =
-- "crash" / "flip" / "drown" (SND.fx). A file in the UI page gets all three; a file on the
-- intercom none (it has no volume or fades of its own), and the crash sound then says the
-- Intercom volume decides. A built-in "event:" sound saved before the dropdown keeps what
-- 1.0.5 showed: its volume, and for the crash sound its fade-out. The fades show in the
-- Advanced view only (adv). FX_LABELS: each sound's fade rows have names of their own.
SND.FX_LABELS = {
    crash = { "Fade in sound", "Fade-in length", "Fade out sound", "Fade-out length" },
    flip  = { "Fade in pass-out sound", "Pass-out fade-in length", "Fade out pass-out sound", "Pass-out fade-out length" },
    drown = { "Fade in drowning sound", "Drowning fade-in length", "Fade out drowning sound", "Drowning fade-out length" },
}
SND.drawFx = function(kind, volId, volLabel, volHelp, adv)
    local fx = SND.fx[kind]
    local name = ffi.string(fx.buf)
    if name == "" then name = ffi.string(soundEventBuf) end   -- "(same as Death sound)"
    if name == "" then return false end
    local file, dirty, L = SND.isFile(name), false, SND.FX_LABELS[kind]
    if file and SND.intercom[0] then
        if kind == "crash" then im.TextDisabled("Loudness: the game's Intercom volume (Options > Audio).") end
        return false
    end
    if slider(volId, volLabel, fx.vol, 0.0, 3.0, "%.2f", volHelp) then dirty = true end
    if not adv then return dirty end
    if file then   -- fading in needs the UI page
        if checkbox(L[1], fx.fin,
            "Start the sound silent and bring it up to full volume, instead of full volume straight away.") then dirty = true end
        if fx.fin[0] then
            if slider("sndfin_" .. kind, L[2], fx.finDur, 0.1, 10.0, "%.1f s",
                "How long the sound takes to come up to full volume.") then dirty = true end
        end
    end
    if file or kind == "crash" then
        if checkbox(L[3], fx.fout,
            "Ease the sound out near its end instead of cutting off abruptly.") then dirty = true end
        if fx.fout[0] then
            if slider((kind == "crash") and "sfade" or ("sndfout_" .. kind), L[4], fx.foutDur, 0.1, 10.0, "%.1f s",
                "How long the fade-out at the end takes. It never takes more than the last half of the sound, so a short sound like a gunshot keeps its punch.") then dirty = true end
        end
    end
    return dirty
end
-- "Test sound" under the pass-out / drowning sound: plays it the way passing out / drowning would.
SND.test = function(kind)
    local fx = SND.fx[kind]
    local name = ffi.string(fx.buf)
    if name == "" then name = ffi.string(soundEventBuf) end
    if name ~= "" then playDeathSound(name, fx.vol[0], kind) end
end

-- "Sound" section, between Effects and Heartbeat and tinnitus: every sound setting in one
-- place, in three groups. Game sound: cutting the game sound and how it comes back. Death
-- sounds: the crash sound and, under it, the pass-out and drowning sounds (they only play while
-- Death sound is on). While drowning: drowning's own sound cut. On SND, not a new local (the
-- main chunk is at LuaJIT's 200-locals cap); drawn by drawEffects.
SND.drawSound = function()
    local dirty = false
    if section("Sound", true) then
        local U, adv = SND.muf, not UIAPPS.simple
        im.SeparatorText("Game sound")
        if checkbox("Cut game sound", soundCutPtr,
            "Mutes engine, tyres, crash, hazard-blinker and other game audio while the screen is black. A custom death sound still plays over it.") then dirty = true end
        if soundCutPtr[0] and adv then
            if checkbox("Hear game before you recover", soundBackPtr,
                "Brings the game audio back BEFORE the screen clears -- you hear the world again while everything is still black, like your hearing returning before your sight.") then dirty = true end
            if soundBackPtr[0] then
                if slider("sback", "Audio returns after", soundBackAtPtr, 0.1, 8.0, "%.1f s",
                    "How long after the crash the game audio comes back (while still black). Keep it shorter than the Blackout length, otherwise the audio just returns as the screen is already clearing.") then dirty = true end
                -- muffled hearing brings the sound back over its own time: greyed out, the value kept
                local muf = U.on[0]
                if muf then im.BeginDisabled() end
                if slider("sbackfade", "Audio fade-in", soundBackFadePtr, 0.0, 5.0, "%.1f s",
                    "How long the game audio takes to swell back in when it returns. 0 = snaps on instantly; higher = a gradual return, like your hearing easing back.") then dirty = true end
                if muf then   -- (the note wraps at the window's edge)
                    im.EndDisabled(); im.PushTextWrapPos(0); im.TextDisabled(U.NOTE); im.PopTextWrapPos()
                end
            end
        end
        if checkbox("Muffled hearing on recovery", U.on,
            "After any blackout (a crash, passing out or drowning), your hearing comes back slowly: the game sound comes back quiet and muffled, as if you were inside a closed car, clears once it's back to a fifth of its volume, and keeps rising to full. The game's filter is only on or off, so it switches off while the sound is still quiet, where you don't hear the change. With 'Hear game before you recover' on, the sound starts coming back at 'Audio returns after', while the screen is still black; otherwise as you come to. With 'Cut game sound' off, the sound goes muffled and drops to a tenth at once as the screen goes black, then comes back the same way as you come to. A reset or recover brings it back over the Lift time (at once with 'Smooth lift on reset' off). It uses the game's own inside-the-car sound filter: in the driver's view the game already muffles the sound this way, so there you only hear it come back slowly.") then dirty = true end
        if U.on[0] then
            if slider("muflen", "Hearing returns over", U.len, 0.5, 20.0, "%.1f s",
                "How long the game sound takes to come back after a blackout. It's muffled until it's back to a fifth of its volume. While Muffled hearing is on, this takes the place of 'Audio fade-in' and 'Drowning audio fade-in'.") then dirty = true end
            if adv and im.Button("Test muffled hearing") then SND.muf.test() end
        end

        im.SeparatorText("Death sounds")
        if checkbox("Death sound", soundPtr,
            "Play a sound the moment it triggers. Passing out and drowning play a sound too while this is on: their own sound settings show below it in the Advanced view.") then dirty = true end
        if soundPtr[0] then
            if SND.pick("Sound", soundEventBuf) then dirty = true end
            helpMarker("Your OWN sound: put a sound file (.ogg, .wav, .mp3 or .flac) in the sounds folder (button below), then pick it here. The list refreshes every time you open it. It plays even with 'Cut game sound' on.")
            if im.Button("Open sounds folder") then
                -- open the settings/DeathScreen folder in the OS file explorer so people
                -- know exactly where to drop their .ogg (create it first if it's not there)
                pcall(function()
                    if FS and not FS:directoryExists(SOUND_DIR) then FS:directoryCreate(SOUND_DIR, true) end
                    if Engine and Engine.Platform then Engine.Platform.exploreFolder(SOUND_DIR) end
                end)
            end
            helpMarker("Opens the folder where your sound files go, in Windows Explorer. Drop a file in, then pick it in a Sound list.")
            if adv then
                if checkbox("Play on the game's intercom", SND.intercom,
                    "Off: your sound files play through the game's UI, like the heartbeat, with their own volume and fades, and follow your Master volume. They play on Windows' default sound device. On: they play on the game's intercom instead, on the device picked in the game's audio options, at the Intercom volume (Options > Audio); the volume and fades here don't apply then. Also for the pass-out and drowning sounds. If a file can't play through the game's UI, it plays on the intercom by itself.") then dirty = true end
            end
            if SND.drawFx("crash", "svol", "Volume",
                "How loud the sound plays. 1.0 = normal, higher = louder. It also follows your Master volume.", adv) then dirty = true end
            if im.Button("Test sound") then playDeathSound() end
            -- the pass-out and drowning sounds, while those blackouts are on
            if adv and PASSOUT.on[0] then
                if checkbox("Play death sound on pass-out", PASSOUT.playSound,
                    "When you pass out from being upside down, also play a sound (crashes still use the Death sound above). Off = stay silent on a pass-out. Shows while 'Pass out when upside down' is on.") then dirty = true end
                if PASSOUT.playSound[0] then
                    if SND.pick("Pass-out sound", PASSOUT.soundBuf, "(same as Death sound)") then dirty = true end
                    helpMarker("Optional: a DIFFERENT sound for passing out, e.g. faint.ogg, from the same sounds folder. '(same as Death sound)' reuses your main Death sound.")
                    if SND.drawFx("flip", "flipvol", "Pass-out volume",
                        "How loud the pass-out sound plays (1.0 = normal). Separate from the crash Death sound's volume. It also follows your Master volume.", true) then dirty = true end
                    if im.Button("Test pass-out sound") then SND.test("flip") end
                end
            end
            if adv and PASSOUT.drown[0] then
                if checkbox("Play death sound on drowning", PASSOUT.drownPlaySound,
                    "When you drown, also play a sound (pick it below; by default your Death sound). It has its own sound, so it works with passing out off. Off = stay silent when you drown. Shows while 'Drowning blackout' is on.") then dirty = true end
                if PASSOUT.drownPlaySound[0] then
                    if SND.pick("Drowning sound", PASSOUT.drownSoundBuf, "(same as Death sound)") then dirty = true end
                    helpMarker("Optional: a DIFFERENT sound for drowning, e.g. gasp.ogg, from the same sounds folder. '(same as Death sound)' reuses your main Death sound.")
                    if SND.drawFx("drown", "drownvol", "Drowning volume",
                        "How loud the drowning sound plays (1.0 = normal). Separate from the crash and pass-out volumes. It also follows your Master volume.", true) then dirty = true end
                    if im.Button("Test drowning sound") then SND.test("drown") end
                end
            end
        end

        if adv and PASSOUT.drown[0] then   -- drowning's own sound cut, while Drowning blackout is on
            im.SeparatorText("While drowning")
            if checkbox("Cut game sound while drowning", PASSOUT.drownCut,
                "Mutes the game audio while you're drowning. A death sound still plays over it. Off = you keep hearing the game.") then dirty = true end
            if PASSOUT.drownCut[0] then
                if slider("drownsout", "Drowning audio fade-out", PASSOUT.drownSndOut, 0.0, 5.0, "%.1f s",
                    "How long the game audio takes to fade away as you drown. The default 3 s matches the Drowning fade, so the sound goes with the screen. 0 = cuts at once.") then dirty = true end
                local muf = U.on[0]   -- (as the Audio fade-in under Cut game sound)
                if muf then im.BeginDisabled() end
                if slider("drownsback", "Drowning audio fade-in", PASSOUT.drownSndBack, 0.0, 5.0, "%.1f s",
                    "How long the game audio takes to swell back when the car gets out of the water. 0 = snaps back at once.") then dirty = true end
                if muf then   -- (the note wraps at the window's edge)
                    im.EndDisabled(); im.PushTextWrapPos(0); im.TextDisabled(U.NOTE); im.PopTextWrapPos()
                end
            end
        end
    end
    return dirty
end

-- The "Effects", "Sound", "Heartbeat and tinnitus" and "Damage flash" sections live in their
-- own functions so the upvalues they reference don't count against drawSettingsWindow (Lua
-- caps a function at 60 upvalues, and the settings window was blowing past it).
local function drawEffects()
    local dirty = false
    local adv = not UIAPPS.simple
    --------------------------------------------------------------------------
    if section("Effects", true) then
        if checkbox("Slow-motion on crash", SM.on,
            "Briefly slows the game down when you crash, for a dramatic replay. Works even with the blackout turned off, if you just want the slow-mo (like Need for Speed Shift / RaceDriver GRID).") then dirty = true end
        if SM.on[0] then
            if slider("smf", "Game speed", SM.factor, 0.05, 1.0, "%.2f",
                "How slow it goes. 0.30 = 30 percent speed. Lower is more dramatic. (With 'Scale slow-mo with crash force' on, this is the deepest, for a full-blast crash.)") then dirty = true end
            if adv then
                if slider("smd", "Slow-mo length", SM.dur, 0.0, 10.0, "%.1f s",
                    "How long the slow-motion lasts (real seconds). (With 'Scale slow-mo with crash force' on, this is the full length, for a full-blast crash.)") then dirty = true end
                if checkbox("Scale slow-mo with crash force", SM.scale,
                    "Bigger crashes get longer and deeper slow-mo. 'Slow-mo length' and 'Game speed' above become the full-blast values; set a Min equal to its max to not scale that one. Works with the blackout off too.") then dirty = true end
                if SM.scale[0] then
                    if slider("slmind", "Min slow-mo length", SM.minDur, 0.0, 10.0, "%.1f s",
                        "Shortest slow-mo, for a crash that just barely triggers.") then dirty = true end
                    if slider("slminf", "Mildest game speed", SM.minFactor, 0.05, 1.0, "%.2f",
                        "Game speed for a barely-triggering crash. Higher = milder on small crashes; it deepens toward 'Game speed' as crashes get harder.") then dirty = true end
                    if slider("slfull", "Slow-mo full-blast force", SM.full, 1000.0, 500000.0, "%.0f",
                        "Crash force at or above which slow-mo hits its full length and depth. Watch 'Biggest so far' after a big crash to pick a value.") then dirty = true end
                end
            end
        end

        if checkbox("Crash blur", BLUR.on,
            "Blurs the whole screen for a moment on a crash, like being dazed. Uses the game's own full-screen blur. Turn off the death screen to see it clearly, or use 'Test blur' in the Advanced view.") then dirty = true end
        if BLUR.on[0] and adv then
            if slider("blura", "Blur strength", BLUR.amt, 0.05, 1.0, "%.2f",
                "How blurry it gets. Lower = subtler, 1.0 = full menu-grade blur.") then dirty = true end
            if slider("blurd", "Blur length", BLUR.dur, 0.1, 8.0, "%.1f s",
                "How long the blur holds at full before easing off (not counting the fades).") then dirty = true end
            if checkbox("Blur fade in", BLUR.fadeIn,
                "Ease the blur in. Off = it snaps on instantly.") then dirty = true end
            if BLUR.fadeIn[0] then
                if slider("blurfin", "Blur fade-in time", BLUR.fadeInDur, 0.0, 5.0, "%.1f s",
                    "How long the blur takes to ramp in.") then dirty = true end
            end
            if checkbox("Blur fade out", BLUR.fadeOut,
                "Ease the blur out. Off = it snaps off instantly.") then dirty = true end
            if BLUR.fadeOut[0] then
                if slider("blurfout", "Blur fade-out time", BLUR.fadeOutDur, 0.0, 5.0, "%.1f s",
                    "How long the blur takes to ramp out after the hold.") then dirty = true end
            end
            if slider("blurt", "Trigger at damage", BLUR.trig, 1000.0, 300000.0, "%.0f",
                "Crash force that sets the blur off. Lower = even small bumps blur. Watch 'Biggest so far' in the trigger section to pick a value. (Its own threshold, separate from the death screen.)") then dirty = true end
            if im.Button("Test blur") then triggerBlur() end
        end

        if checkbox("Blur on recovery (after blackout)", recoveryBlurPtr,
            "As the blackout fades back in, the screen starts blurry and sharpens -- like regaining your vision. Fires when the black lifts, so it needs the death screen. Use 'Test death screen' to preview.") then dirty = true end
        if recoveryBlurPtr[0] and adv then
            if slider("rblura", "Recovery strength", recoveryBlurAmtPtr, 0.05, 1.0, "%.2f",
                "How blurry your vision is when it first comes back.") then dirty = true end
            if slider("rblurd", "Clear time", recoveryBlurDurPtr, 0.1, 8.0, "%.1f s",
                "How long the blur takes to clear as your vision returns.") then dirty = true end
        end
    end

    --------------------------------------------------------------------------
    if SND.drawSound() then dirty = true end   -- Sound
    if SND.drawUI() then dirty = true end      -- Heartbeat and tinnitus

    --------------------------------------------------------------------------
    -- (called "Damage vignette (any crash)" before 1.0.6: the same settings and keys)
    if section("Damage flash (any crash)", true) then
        if checkbox("Enable damage flash", DVIG.on,
            "FPS-style: ANY crash (even a light one, no death screen needed) flashes a colored vignette at the screen edges that fades away. The bigger the hit, the stronger it flashes.") then dirty = true end
        if DVIG.on[0] and adv then
            if im.ColorEdit3("Flash color", DVIG.color) then dirty = true end
            im.SameLine()
            if im.Button("Reset##dmgcol") then
                DVIG.color[0] = im.Float(DEFAULT_DMGCOLOR[1])
                DVIG.color[1] = im.Float(DEFAULT_DMGCOLOR[2])
                DVIG.color[2] = im.Float(DEFAULT_DMGCOLOR[3])
                dirty = true
            end
            if slider("dvmax", "Max strength", DVIG.max, 0.1, 1.0, "%.2f",
                "How opaque the flash can get on the hardest hit. Lower = subtler. Set to 1.0 (with Coverage 1.0) so the biggest crashes reach fully solid.") then dirty = true end
            if slider("dvcover", "Coverage", DVIG.cover, 0.0, 1.0, "%.2f",
                "How far it reaches in from the edges on the hardest hit. 0 = a thin rim, 1 = closes right in to the centre. Smaller hits reach in proportionally less. For a 'knocked out' look, set Coverage AND Max strength to 1.0 with a black color -- hard crashes then close all the way to solid black, while light ones stay a partial rim.") then dirty = true end
            if slider("dvsoft", "Softness", DVIG.soft, 0.0, 1.0, "%.2f",
                "How gradual the edge fade is. Low = a tight, defined ring. High = the red keeps deepening all the way to the corners, reaching full only at the very edge, so there's NO visible line where it starts fading -- a smooth, edgeless tint. Push toward 1.0 if you can still see where the fade begins.") then dirty = true end
            if slider("dvfull", "Full at damage", DVIG.full, 1000.0, 300000.0, "%.0f",
                "Crash force that flashes it to full strength. Lower = even small hits flash strongly. (Uses the same 'crash force' as the readout above.)") then dirty = true end
            if slider("dvfade", "Fade time", DVIG.fade, 0.2, 5.0, "%.1f s",
                "How long the flash takes to fade away after a hit.") then dirty = true end
        end
    end
    return dirty
end

-- Injury report section (own fn: keeps drawSettingsWindow under the 60-upvalue cap).
local function drawInjury()
    local dirty = false
    if section("Injury report", false) then
        local adv = not UIAPPS.simple
        local EXP = "Injuries are estimated from the car's real crash deformation and impact physics. Most crashes read right, but odd multi-hit or corner crashes can misread. Pure roleplay flavour - not a medical sim."
        if adv then
            im.TextColored(im.ImVec4(0.95, 0.75, 0.35, 1.0), "Experimental")
            helpMarker(EXP)
        end
        if checkbox("Show injury report", INJ.on,
            "After a crash, lists the 'injuries' you sustained - where you got hit, how hard, and whether the crush reached your seat. Pure roleplay flavour. Off by default.") then dirty = true end
        if not adv then   -- (the Simple view: on the switch's own row, to save a row)
            im.SameLine(); im.TextColored(im.ImVec4(0.95, 0.75, 0.35, 1.0), "Experimental")
            helpMarker(EXP)
        end
        if INJ.on[0] then
            if checkbox("Darkly funny", INJ.funny,
                "Tone of the report. Off = clinical (\"Fractured rib\"). On = dark humour (\"Spleen has left the chat\").") then dirty = true end
        end
        if INJ.on[0] and adv then
            if checkbox("Deformation-based detection", INJ.deform,
                "Reads the car's ACTUAL crush to tell where you got hit and whether the cabin was intruded (recommended). Tiny background cost while driving. Off = a lighter guess from the impact impulse only.") then dirty = true end
            if checkbox("Show impact direction", INJ.showDir,
                "Lead the report with the detected impact ('Frontal impact', 'Driver's-side impact', 'Rollover'...). Off = just the injuries.") then dirty = true end
            if slider("injsize", "Injury text size", INJ.size, 10.0, 60.0, "%.0f px",
                "Font size of the injury lines.") then dirty = true end
            if im.ColorEdit3("Injury text color", INJ.color) then dirty = true end
            im.SameLine()
            if im.Button("Reset##injcol") then
                INJ.color[0] = im.Float(DEFAULT_INJCOLOR[1]); INJ.color[1] = im.Float(DEFAULT_INJCOLOR[2]); INJ.color[2] = im.Float(DEFAULT_INJCOLOR[3])
                dirty = true
            end
            im.Text("Position:"); im.SameLine()
            if im.RadioButton2("Auto##injpos", INJ.pos, 0) then dirty = true end
            im.SameLine(); if im.RadioButton2("Top##injpos", INJ.pos, 1) then dirty = true end
            im.SameLine(); if im.RadioButton2("Center##injpos", INJ.pos, 2) then dirty = true end
            im.SameLine(); if im.RadioButton2("Bottom##injpos", INJ.pos, 3) then dirty = true end
            im.SameLine(); helpMarker("Where the report sits on screen. Auto = wherever the message isn't (the opposite end from your message position), or centred when there's no message. If a position would land on the message, the report slides just clear of it - the message itself never moves.")
            -- Picking the message's own spot is allowed; it just gets nudged clear when shown.
            -- Flag it here so "Center" not being exactly centred isn't a surprise.
            if showTextPtr[0] and INJ.pos[0] >= 1 and (INJ.pos[0] - 1) == textPosPtr[0] then
                im.TextColored(im.ImVec4(0.95, 0.75, 0.35, 1.0), "Shares the message's spot - will shift clear.")
            end
            if slider("injdelay", "Show after", INJ.delay, 0.3, 6.0, "%.1f s",
                "How long after the crash the report fades in. It's automatically capped so the report always has time to be READ before the screen clears - push this past your Blackout length and it just settles near the end instead of flashing by. Want a genuinely longer delay? Raise the Blackout length, that's what this is capped against. (With deformation detection on, it also can't beat the ~0.5s the game needs to read the crush first.)") then dirty = true end
            if slider("injtough", "Survivability", INJ.tough, 0.5, 2.0, "%.2fx",
                "How well you shrug off crashes. Higher = survive harder hits (e.g. with a roll cage), lower = fragile. 1.0 = default. Frontal crashes are always more survivable than side/rollover.") then dirty = true end
            if checkbox("Allow fatal injuries", INJ.showFatal,
                "On = the worst crashes can end with a 'deceased' line. Off = you always 'survive' (still lists the injuries, just no death).") then dirty = true end
        end
    end
    return dirty
end

-- "Tinted edges while black" (under Blackout) and its settings, split out so their pointers
-- don't count against drawSettingsWindow's upvalues (Lua caps a function at 60). Called "Edge
-- vignette" under Effects before 1.0.6: the same settings and keys.
local function drawEdges(adv)
    local dirty = false
    if checkbox("Tinted edges while black", vignettePtr,
        "Add a dark tint around the screen edges while it's black, instead of flat black.") then dirty = true end
    if vignettePtr[0] and adv then
        if im.ColorEdit3("Edge color", tintArr) then dirty = true end
        im.SameLine()
        if im.Button("Reset##tint") then
            tintArr[0] = im.Float(DEFAULT_TINT[1])
            tintArr[1] = im.Float(DEFAULT_TINT[2])
            tintArr[2] = im.Float(DEFAULT_TINT[3])
            dirty = true
        end
        if checkbox("Appear after blackout", vignetteAfterPtr,
            "On: the tint waits until the screen is fully black, then comes in. Off: it comes in together with the black.") then dirty = true end
        if checkbox("Edges fade in", vigFadeInPtr,
            "Fade the tint in. Off = it snaps on instantly.") then dirty = true end
        if vigFadeInPtr[0] then
            if slider("vfin", "Edges fade-in time", vigFadeInDurPtr, 0.0, 5.0, "%.1f s",
                "How long the tint takes to fade in.") then dirty = true end
        end
        if checkbox("Edges fade out", vigFadeOutPtr,
            "Fade the tint out when the death screen ends. Off = it vanishes instantly.") then dirty = true end
        if vigFadeOutPtr[0] then
            if slider("vfout", "Edges fade-out time", vigFadeOutDurPtr, 0.0, 5.0, "%.1f s",
                "How long the tint takes to fade out. It finishes right as the black hold ends, and is capped to the Blackout length.") then dirty = true end
        end
    end
    return dirty
end

-- "Message" section, split out so its (many) text pointers don't count against
-- drawSettingsWindow's upvalues (Lua caps a function at 60).
local function drawMessage()
    local dirty = false
    if section("Message", false) then
        if checkbox("Show message", showTextPtr,
            "Show a big message (like GTA's WASTED) once the screen is black.") then dirty = true end
        if showTextPtr[0] then
            if im.InputText("Title", textBuf, TEXT_CAP) then dirty = true end
        end
        if showTextPtr[0] and not UIAPPS.simple then
            if im.ColorEdit3("Title color", colorArr) then dirty = true end
            im.SameLine()
            if im.Button("Reset##color") then
                colorArr[0] = im.Float(DEFAULT_COLOR[1]); colorArr[1] = im.Float(DEFAULT_COLOR[2]); colorArr[2] = im.Float(DEFAULT_COLOR[3])
                dirty = true
            end
            if slider("tsize", "Title size", textSizePtr, 20.0, 240.0, "%.0f px",
                "Font size of the title.") then dirty = true end

            if im.InputText("Subtitle", subBuf, SUB_CAP) then dirty = true end
            if im.ColorEdit3("Subtitle color", subColorArr) then dirty = true end
            im.SameLine()
            if im.Button("Reset##subcolor") then
                subColorArr[0] = im.Float(DEFAULT_SUBCOLOR[1]); subColorArr[1] = im.Float(DEFAULT_SUBCOLOR[2]); subColorArr[2] = im.Float(DEFAULT_SUBCOLOR[3])
                dirty = true
            end
            if slider("ssize", "Subtitle size", subSizePtr, 10.0, 200.0, "%.0f px",
                "Font size of the subtitle.") then dirty = true end

            if im.BeginCombo("Font", (FONTS[textFontPtr[0] + 1] or FONTS[1]).name) then
                for i = 1, #FONTS do
                    if im.Selectable1(FONTS[i].name, textFontPtr[0] == i - 1) then
                        textFontPtr[0] = i - 1; dirty = true
                    end
                end
                im.EndCombo()
            end
            helpMarker("Font for the message. All are standard fonts your system has.")
            if checkbox("Bold", textBoldPtr, "Heavy weight vs normal for the message.") then dirty = true end
            im.SameLine()
            if checkbox("Italic", textItalicPtr, "Slant the message text.") then dirty = true end
            if slider("tspace", "Letter spacing", textSpacingPtr, 0.0, 40.0, "%.0f px",
                "Space between the title's letters.") then dirty = true end

            if checkbox("Shadow / glow", textShadowPtr, "A soft halo behind the text so it pops off the black.") then dirty = true end
            if textShadowPtr[0] then
                if im.ColorEdit3("Shadow color", textShadowColorArr) then dirty = true end
                im.SameLine()
                if im.Button("Reset##shcolor") then
                    textShadowColorArr[0] = im.Float(DEFAULT_SHADOW[1]); textShadowColorArr[1] = im.Float(DEFAULT_SHADOW[2]); textShadowColorArr[2] = im.Float(DEFAULT_SHADOW[3])
                    dirty = true
                end
                if slider("shstr", "Shadow spread", textShadowStrPtr, 0.0, 1.0, "%.2f",
                    "How far the halo/glow spreads. Higher = softer, wider.") then dirty = true end
            end

            im.Text("Position:"); im.SameLine()
            if im.RadioButton2("Top", textPosPtr, 0) then dirty = true end
            im.SameLine(); if im.RadioButton2("Center", textPosPtr, 1) then dirty = true end
            im.SameLine(); if im.RadioButton2("Bottom", textPosPtr, 2) then dirty = true end

            if slider("tdelay", "Text delay", textDelayPtr, 0.0, 3.0, "%.2f s",
                "Waits this long after the screen is black, then the text slams in (GTA-style).") then dirty = true end
        end
    end
    return dirty
end

-- Presets section. Both views: a dropdown of your presets + Load (picking alone loads nothing,
-- so a slip of the mouse can't replace your settings). Advanced also: a name box + Save, the
-- presets folder, and the list with Load / X (X asks first). Load / Save / delete each persist
-- on their own, so nothing to return.
local function drawPresets()
    if section("Presets", false) then
        local names = {}
        for k in pairs(presets) do names[#names + 1] = k end
        table.sort(names)
        if UIAPPS.pick and not presets[UIAPPS.pick] then UIAPPS.pick = nil end   -- its file is gone
        if UIAPPS.del and not presets[UIAPPS.del] then UIAPPS.del = nil end
        im.PushItemWidth(im.GetContentRegionAvailWidth() * 0.58)
        if im.BeginCombo("##presetpick", UIAPPS.pick or ((#names == 0) and "(no presets yet)" or "(choose a preset)")) then
            for _, name in ipairs(names) do
                if im.Selectable1(name, name == UIAPPS.pick) then UIAPPS.pick = name end
            end
            im.EndCombo()
        end
        im.PopItemWidth()
        im.SameLine()
        local none = (UIAPPS.pick == nil)
        if none then im.BeginDisabled() end
        if im.Button("Load##pick") and not none then loadPreset(UIAPPS.pick) end
        if none then im.EndDisabled() end
        helpMarker("Pick a preset, then click Load to switch to it. It replaces your settings, except your own setup: Enabled, the window options at the top and 'Play on the game's intercom' stay as they are. Each preset is a file in your presets folder: to share one, send someone the file; to add someone else's, drop it in that folder (the Advanced view has a button that opens it).")
        if UIAPPS.note and presets[UIAPPS.noteFor] then
            im.TextColored(im.ImVec4(1.0, 0.45, 0.35, 1.0), UIAPPS.note)
        end
        if not UIAPPS.simple then
            im.PushItemWidth(im.GetContentRegionAvailWidth() * 0.58)
            im.InputText("##presetname", presetNameBuf, PRESET_CAP)
            im.PopItemWidth()
            im.SameLine()
            if im.Button("Save preset") then
                savePreset(ffi.string(presetNameBuf):match("^%s*(.-)%s*$"))
            end
            helpMarker("Type a name and hit Save to store your current settings as a preset (all but your own setup: Enabled, the window options at the top and 'Play on the game's intercom'). Load one to switch to it instantly. Great for a 'cinematic' set vs a 'subtle' set, etc.")
            if im.Button("Open presets folder") then
                ensurePresetDir()
                pcall(function() if Engine and Engine.Platform then Engine.Platform.exploreFolder(PRESETS_DIR) end end)
            end
            helpMarker("Each preset is its own file in here. To SHARE one, send someone the file; to add someone else's, drop it in this folder - it shows up in the list live, no restart needed.")
            if #names == 0 then
                im.TextDisabled("No presets saved yet.")
            else
                for _, name in ipairs(names) do
                    if UIAPPS.del == name then   -- the X asks first, like Reset all to defaults
                        im.TextColored(im.ImVec4(1.00, 0.82, 0.40, 1.00), "Delete '" .. name .. "'?")
                        if im.Button("Yes, delete##pdel") then deletePreset(name); UIAPPS.del = nil end
                        im.SameLine()
                        if im.Button("Cancel##pdel") then UIAPPS.del = nil end
                    else
                        if im.Button("Load##p_" .. name) then loadPreset(name) end
                        im.SameLine()
                        if im.Button("X##p_" .. name) then UIAPPS.del = name end
                        im.SameLine()
                        im.Text(name)
                    end
                end
            end
        end
    end
end

local function drawSettingsWindow()
    local nCol, nVar = pushTheme()
    -- Cap the window height to the screen so it never overflows small resolutions
    -- (e.g. 1366x768) -- with all the sections expanded the content is taller than the
    -- window, so imgui adds a vertical scrollbar instead of running off the bottom.
    local vp = im.GetMainViewport()
    if vp then
        im.SetNextWindowSizeConstraints(im.ImVec2(340, 120),
            im.ImVec2(100000, math.max(240, vp.Size.y * 0.92)))
    end
    im.SetNextWindowSize(im.ImVec2(430, 0), im.Cond_FirstUseEver)
    if im.Begin("Death Screen", windowOpen) then
        local dirty = false
        local adv = not UIAPPS.simple

        -- Simple | Advanced (UIAPPS.simple): the view you're in is filled red. Switching only shows
        -- or hides rows; it never changes a setting.
        local C, half = UIAPPS.COL, im.GetContentRegionAvailWidth() * 0.5
        for i = 1, 2 do
            local here = ((i == 1) == UIAPPS.simple)
            if i == 2 then im.SameLine(0, 0) end
            im.PushStyleColor2(im.Col_Button, here and C.on or C.off)
            im.PushStyleColor2(im.Col_ButtonHovered, here and C.on or C.hover)
            im.PushStyleColor2(im.Col_ButtonActive, C.on)
            im.PushStyleColor2(im.Col_Text, here and C.text or C.dim)
            if im.Button((i == 1) and "Simple##view" or "Advanced##view",
                         im.ImVec2((i == 1) and half or im.GetContentRegionAvailWidth(), 0)) and not here then
                UIAPPS.simple = (i == 1)
                dirty = true
            end
            im.PopStyleColor(4)
        end

        if checkbox("Enabled", enabledPtr,
            "Global master switch for the whole mod. When OFF, nothing happens on a crash at all -- no blackout, no crash blur, no damage flash. Turn individual effects on/off in their own sections.") then dirty = true end
        if adv then
            if checkbox("Hide window during death screen", hideUIPtr,
                "Auto-hides this settings window while a death screen is playing (so it's not in your shot), then reopens it when the blackout ends.") then dirty = true end
            if checkbox("Hide UI apps during death screen", UIAPPS.hide,
                "Hides the game's UI apps (minimap, gauges...) while the death screen is playing, then brings them back. The minimap in particular draws on top of the blackout, so it stays visible without this. Turn it off if you already play with your UI apps hidden - otherwise they'll be switched back on after a crash.") then dirty = true end
            if checkbox("Show even with the game UI hidden", UIAPPS.forceCef,
                "If you play with the whole game UI turned off (Alt+U), the death screen can't draw at all - it lives inside that UI layer. With this on, the UI layer is switched back on just for the death screen and off again straight after, so you get the blackout without getting your HUD back. Your Alt+U state is left exactly as you had it.") then dirty = true end
            im.TextDisabled("Tip: right-click any slider to type an exact value.")
        end
        if not settingsKeybindBound() then
            im.TextColored(im.ImVec4(1.00, 0.82, 0.40, 1.00),
                "Reopen via Options > Controls > Death Screen.")
        end

        --------------------------------------------------------------------------
        drawPresets()

        --------------------------------------------------------------------------
        if section("Blackout", true) then
            if checkbox("Enable blackout", blackoutPtr,
                "Black out the screen after a hard crash (the core death-screen effect). Turn this OFF to keep only the other effects -- e.g. crash blur and the damage flash -- with no blackout. (The global 'Enabled' switch above still has to be on.)") then dirty = true end
            if slider("dur",  "Blackout length", durationPtr, 0.5, 15.0, "%.1f s",
                "How long the screen stays fully black. This also sets how long the message and the injury report stay on screen - including when 'Enable blackout' is OFF, where the screen isn't darkened but this still times the message/report.") then dirty = true end
            if adv then
                if slider("fin",  "Fade to black", fadeInPtr, 0.0, 3.0, "%.2f s",
                    "How fast the screen goes black on impact. 0 = instant.") then dirty = true end
                if slider("fout", "Fade back in", fadeOutPtr, 0.0, 5.0, "%.2f s",
                    "How gently the screen fades back to normal afterwards.") then dirty = true end
                if checkbox("Smooth lift on reset", DRIVER.lift,
                    "When you reset or recover during any blackout (crash, passing out or drowning), the black lifts over the Lift time below instead of vanishing at once, and the game sound fades back with it. Your controls work straight away. Off = it clears at once.") then dirty = true end
                if DRIVER.lift[0] then
                    if slider("lift", "Lift time", DRIVER.liftTime, 0.1, 5.0, "%.1f s",
                        "How long the black takes to lift after a reset or recover. Keep it short if you reset a lot, e.g. in races.") then dirty = true end
                end
                if slider("dark", "Darkness", opacityPtr, 0.3, 1.0, "%.2f",
                    "1.0 = fully black. Lower lets a bit of the game show through.") then dirty = true end
                if checkbox("Scale blackout with crash force", scalePtr,
                    "Bigger crashes get a longer and darker blackout. 'Blackout length' and 'Darkness' above become the maximums. Set a Min equal to its max to not scale that one.") then dirty = true end
                if scalePtr[0] then
                    if slider("smin", "Min blackout", scaleMinPtr, 0.1, 15.0, "%.1f s",
                        "Shortest blackout, for a crash that just barely triggers.") then dirty = true end
                    if slider("smindark", "Min darkness", scaleMinDarkPtr, 0.1, 1.0, "%.2f",
                        "Lightest darkness, for a crash that just barely triggers. Lower = greyer / more see-through on small crashes. Set equal to 'Darkness' to keep it fully black always.") then dirty = true end
                    if slider("sfull", "Blackout full-blast force", scaleFullPtr, 1000.0, 500000.0, "%.0f",
                        "Crash force at or above which you get the full 'Blackout length' and 'Darkness'. Watch 'Biggest so far' after a big crash to pick a good value.") then dirty = true end
                end
            end
            if drawEdges(adv) then dirty = true end   -- Tinted edges while black (own function: keeps upvalues under Lua's 60 limit)
            if checkbox("Block controls while dead", DRIVER.block,
                "While the death screen is up, your steering, throttle, brake, clutch and parking brake do nothing: the car coasts with the pedals released and the steering let go, and the parking brake stays as it was. Everything else still works (reset, recover, camera, menus, gears, lights...). You get control back as the screen starts to clear, and anything you're still holding works straight away.") then dirty = true end
            if checkbox("Hazard lights after a crash", DRIVER.hazards,
                "When a crash or passing out upside down sets off the death screen, your car's hazard lights come on (the same switch as the hazard key). Resetting switches them off, like it always does. The Test button leaves them alone. These are your car's real lights, so other players online will likely see them.") then dirty = true end
        end

        --------------------------------------------------------------------------
        if section("When it triggers", true) then
            -- Crash sensitivity: Low / Medium / High set Crash severity + Sudden stop together
            -- (STOP.LEVELS); "Custom" (greyed) when the two numbers match no level
            local lv = 3
            for i, L in ipairs(STOP.LEVELS) do
                if math.abs(thresholdPtr[0] - L.th) < 0.5 and math.abs(STOP.kmh[0] - L.kmh) < 0.05 then lv = i - 1 end
            end
            STOP.lvl[0] = lv
            im.Text("Crash sensitivity:"); im.SameLine()
            local pick = im.RadioButton2("Low##sens", STOP.lvl, 0)
            im.SameLine(); if im.RadioButton2("Medium##sens", STOP.lvl, 1) then pick = true end
            im.SameLine(); if im.RadioButton2("High##sens", STOP.lvl, 2) then pick = true end
            if lv == 3 then
                im.SameLine(); im.BeginDisabled(); im.RadioButton2("Custom##sens", STOP.lvl, 3); im.EndDisabled()
            end
            im.SameLine(); helpMarker("How big a crash has to be for the death screen. Low: only big crashes count. High: smaller crashes count too. Medium is the default. Each level sets Crash severity and Sudden stop together (both in the Advanced view); Min speed and 'Needs a sudden stop' stay as they are. Custom: you've set those two numbers yourself, and picking a level replaces them.")
            local L = pick and STOP.LEVELS[STOP.lvl[0] + 1]
            if L then thresholdPtr[0] = L.th; STOP.kmh[0] = L.kmh; dirty = true end
            if adv then
                if slider("sev", "Crash severity", thresholdPtr, 500.0, 500000.0, "%.0f",
                    "How hard a crash has to be to trigger. Higher = only bigger crashes count. Use the readout below to tune it. (Crash sensitivity above sets this and Sudden stop together.)") then dirty = true end
                if slider("spd", "Min speed", minSpeedPtr, 0.0, 60.0, "%.0f km/h",
                    "Won't trigger unless you were going at least this fast. Blocks false alarms from fire or slow crushing.") then dirty = true end
                if checkbox("Needs a sudden stop", STOP.on,
                    "Only count a crash that really stops you hard: you have to lose a lot of speed in a split second, like in a real crash. Crash damage on its own depends on the car (a heavy truck racks up big numbers from a slow bump), so this stops small knocks from killing you and feels the same in every car. Off = crash damage alone decides.") then dirty = true end
                if STOP.on[0] then
                    if slider("stopkmh", "Sudden stop", STOP.kmh, 5.0, 150.0, "%.0f km/h",
                        "How much speed you must lose in a split second (0.15 s) for it to count. 25 = a proper crash. Lower = more crashes count, higher = only brutal ones. Watch 'Biggest sudden stop' below to tune it.") then dirty = true end
                end
            end
            if checkbox("Pass out when upside down", PASSOUT.on,
                "A second way to trigger the blackout: if you're left upside down (on the roof) for long enough, the driver passes out. The black screen HOLDS until you're flipped back over or you reset. No crash needed. Works even with 'Enable blackout' OFF (pass-out blackouts without crash blackouts) - only the global 'Enabled' has to be on.") then dirty = true end
            if PASSOUT.on[0] then
                if slider("fliptime", "Upside-down time", PASSOUT.time, 1.0, 30.0, "%.1f s",
                    "How long you have to be upside down before you pass out. Righting the car resets the timer.") then dirty = true end
                if adv then
                    if slider("flipang", "Upside-down angle", PASSOUT.angle, 90.0, 170.0, "%.0f deg",
                        "How far the car must tip before it counts as upside down. 90 = resting on its side, 170 = must be almost dead upside down. Default 120 = well onto the roof. Lower = passes out more easily.") then dirty = true end
                    if slider("flipfin", "Pass-out fade", PASSOUT.fadeIn, 0.0, 5.0, "%.1f s",
                        "How slowly the screen fades to black as you pass out. Unlike a crash (a sudden snap), this is a gradual faint. 0 = instant.") then dirty = true end
                    if slider("flipfout", "Pass-out come-to fade", PASSOUT.fadeOut, 0.0, 5.0, "%.1f s",
                        "How slowly your vision returns when you're flipped back over or reset. 0 = instant.") then dirty = true end
                end
            end
            if checkbox("Drowning blackout", PASSOUT.drown,
                "If nearly your whole car is under water for long enough, the screen slowly fades to black and stays black until you reset, recover, or the car gets out of the water. Getting out brings your vision back with the recovery blur, like after passing out. If you crash into the water, the crash blackout's sound waits while the car is in the water; if the car is still under water when that blackout is about to end, it just stays black. No hazard lights. Only your own car: on foot nothing happens. Off = the mod doesn't check for water at all.") then dirty = true end
            if PASSOUT.drown[0] then
                if slider("drowntime", "Underwater time", PASSOUT.drownTime, 1.0, 30.0, "%.1f s",
                    "How long nearly the whole car has to be under water before the screen starts fading. Getting out of the water starts the count again.") then dirty = true end
                if adv then
                    if slider("drownfin", "Drowning fade", PASSOUT.drownFadeIn, 0.0, 10.0, "%.1f s",
                        "How slowly the screen fades to black as you drown. 0 = instant.") then dirty = true end
                    if slider("drownfout", "Drowning come-to fade", PASSOUT.drownFadeOut, 0.0, 5.0, "%.1f s",
                        "How slowly your vision comes back when the car gets out of the water. 0 = instant.") then dirty = true end
                end
            end
            if adv then
                if slider("protect", "Respawn protection", DRIVER.protect, 0.0, 30.0, "%.1f s",
                    "After you reset, recover, spawn or switch cars, no death screen for this long - e.g. when someone rear-ends you right after you respawn online. It also holds back slow-mo, passing out and drowning. The crash blur and damage flash still show. 0 = off.") then dirty = true end
                im.Dummy(im.ImVec2(0, 3))
                im.Text(string.format("Current crash force: %.0f", recentDamage))
                im.Text(string.format("Biggest so far: %.0f", peakDamage))
                im.SameLine()
                if im.Button("Reset##peak") then peakDamage = 0; STOP.best = 0 end
                helpMarker("Do a light tap and note the biggest number, then a real crash and note that. Set 'Crash severity' between the two. Clears when you reset your vehicle.")
                im.Text(string.format("Biggest sudden stop: %.0f km/h", STOP.best))
                helpMarker("The most speed you lost in a split second since your last reset. A light tap shows a small number, a real crash a big one - set 'Sudden stop' between them.")
            end
        end

        --------------------------------------------------------------------------
        if drawMessage() then dirty = true end   -- Message section (own function: keeps upvalues under Lua's 60 limit)
        if drawInjury() then dirty = true end    -- Injury report section (own function, same reason)

        --------------------------------------------------------------------------
        if drawEffects() then dirty = true end   -- Effects, Sound, Heartbeat and tinnitus, Damage flash (own function: keeps upvalues under Lua's 60 limit)

        --------------------------------------------------------------------------
        im.Separator()
        if im.Button("Test death screen", im.ImVec2(im.GetContentRegionAvailWidth(), 0)) then
            lastReason = "manual test"
            triggerDeathScreen(true)
        end

        if adv and lastReason ~= "" then
            im.Dummy(im.ImVec2(0, 2))
            im.TextDisabled("Last trigger: " .. lastReason)
        end

        --------------------------------------------------------------------------
        im.Dummy(im.ImVec2(0, 4))
        if not resetConfirm then
            if im.Button("Reset all to defaults") then resetConfirm = true end
        else
            im.TextColored(im.ImVec4(1.00, 0.82, 0.40, 1.00), "Reset every setting to its default?")
            if im.Button("Yes, reset") then
                resetAllDefaults()
                resetConfirm = false
            end
            im.SameLine()
            if im.Button("Cancel") then resetConfirm = false end
        end

        --------------------------------------------------------------------------
        -- Footer: version + the official download pages (M.OFFICIAL). A note under a
        -- link says when a button didn't work; "Copied." clears itself after ~2.5 s.
        im.Dummy(im.ImVec2(0, 6))
        im.Separator()
        im.TextDisabled("Death Screen v" .. M.VERSION .. " - official downloads:")
        for i, link in ipairs(M.OFFICIAL) do
            im.TextDisabled("  " .. link.name)
            if link.canOpen then
                im.SameLine()
                if im.SmallButton("Open##dsLink" .. i) then
                    -- openWebBrowser: the call the game's own menus use for web links
                    local ok = pcall(openWebBrowser, link.url)
                    link.note, link.noteUntil = nil, nil
                    if not ok then
                        link.note = "Couldn't open your browser - use Copy link."
                        log('W', "DeathScreen", "Couldn't open the browser for " .. link.url)
                    end
                end
            end
            im.SameLine()
            if im.SmallButton("Copy link##dsLink" .. i) then
                local ok = pcall(setClipboard, link.url)
                link.note = ok and "Copied." or "Couldn't copy the link."
                link.noteUntil = ok and (os.clock() + 2.5) or nil
            end
            if link.note and (not link.noteUntil or os.clock() < link.noteUntil) then
                im.TextDisabled("    " .. link.note)
            end
        end

        if dirty or sectionDirty then saveSettings(); sectionDirty = false end
    end
    im.End()
    popTheme(nCol, nVar)
end

-- First-run popup: a small separate window shown once (until dismissed) so a fresh
-- installer knows how to reopen the settings window after closing it. BeamNG only
-- binds keys in its own Controls menu, so we can't capture a key here -- the "Open
-- Options" button jumps to the game's Options menu (same call the game's own Options
-- keybind uses); the user then binds 'Death Screen: Settings' there.
local function drawFirstRunNotice()
    if noticeSeen or isShowing or settingsKeybindBound() then return end
    local nCol, nVar = pushTheme()                 -- match the death-screen window's red look
    local vp = im.GetMainViewport()                -- centre it on screen
    if vp then
        im.SetNextWindowPos(
            im.ImVec2(vp.Pos.x + vp.Size.x * 0.5, vp.Pos.y + vp.Size.y * 0.5),
            im.Cond_Always, im.ImVec2(0.5, 0.5))
    end
    im.SetNextWindowSize(im.ImVec2(360, 0), im.Cond_Always)
    if im.Begin("Death Screen - quick setup") then
        im.TextWrapped("This window opened automatically the first time. To reopen it after you close it, bind a key to 'Death Screen: Settings' under Options > Controls > Death Screen.")
        if UIAPPS.simple then   -- (a player updating from 1.0.5 starts in Advanced: then it would be wrong)
            im.Dummy(im.ImVec2(0, 4))
            im.TextWrapped("The settings start in Simple view. Switch to Advanced at the top of the settings window to see every setting.")
        end
        im.Dummy(im.ImVec2(0, 8))
        if im.Button("Open controls") then
            pcall(function()
                -- menus are routed from Lua and Options is one screen with a category param
                -- (the old menu.options.controls.bindings state is a blank page now). Same
                -- call the game's own main menu makes.
                local v2 = not (ui_menuManager and ui_menuManager.isPauseV2Enabled)
                    or ui_menuManager.isPauseV2Enabled()
                ui_router.navigate((getMissionFilename() ~= "" and v2) and "pause.options" or "options",
                    { category = "controls" })
            end)
            noticeSeen = true
            saveSettings()
        end
        im.SameLine()
        if im.Button("Got it - don't show again") then
            noticeSeen = true
            saveSettings()
        end
    end
    im.End()
    popTheme(nCol, nVar)
end

--------------------------------------------------------------------------------
-- LIFECYCLE
--------------------------------------------------------------------------------
-- lift = seconds to lift the black over (nil = clear it at once)
local function hideOverlayJS(lift)
    pcall(function()
        if uiInstalled and be and be.executeJS then
            be:executeJS("window.__DeathScreen && window.__DeathScreen.hide(" .. math.floor((lift or 0) * 1000 + 0.5) .. ");")
        end
    end)
end

-- reopen the settings window if WE hid it for the blackout
-- Undo everything the death screen hid. Called from ALL THREE teardown paths
-- (cancelDeathScreen, releasePassout, and the normal blackout end), which is exactly why
-- the UI-app restore lives here rather than at each call site: a missed path would leave
-- the player's minimap/gauges gone for good, with nothing in our UI to explain it.
-- Note the app restore sits OUTSIDE the uiHiddenByTrigger guard -- that guard is only
-- about our own settings window, and the two are hidden independently.
-- `delay` (seconds) defers putting the GAME's UI back, for callers that end the screen while
-- the black is still fading out (the passout release): restoring instantly would snap the
-- apps back and, with forced CEF, kill the overlay mid-fade instead of letting it ease off.
-- No delay = restore now, which is what the reset/unload paths and the natural end want.
local function restoreHiddenUI(delay)
    if uiHiddenByTrigger then
        windowOpen[0] = true
        uiHiddenByTrigger = false
    end
    if delay and delay > 0 and (UIAPPS.hidden or UIAPPS.cefForced) then
        UIAPPS.restoreT = delay
        return
    end
    UIAPPS.restoreT = 0
    if UIAPPS.hidden then
        UIAPPS.hidden = false
        pcall(function() if guihooks then guihooks.trigger('ShowApps', true) end end)
    end
    if UIAPPS.cefForced then
        UIAPPS.cefForced = false
        -- setCef only (never set()): puts the web UI back exactly as Alt+U had it and
        -- leaves their imgui alone, since we never touched it.
        pcall(function() if ui_visibility and ui_visibility.setCef then ui_visibility.setCef(false) end end)
    end
end

-- fully tear down an active death screen: clear the black overlay, restore audio
-- and time scale, stop the sting, and bring the window back. Safe to call anytime
-- (each piece no-ops if it wasn't active). Used when the player resets/recovers.
-- lift = seconds over which the black lifts and the game sound comes back ("Smooth lift on
-- reset"); nil = both at once (smooth lift off, level end, mod off). Everything else ends at
-- once either way: the death screen is over, so the controls work while the black lifts.
local function cancelDeathScreen(lift)
    hideOverlayJS(lift)
    isShowing = false
    heldActive = false
    PASSOUT.drowning = false
    PASSOUT.waitT = 0
    activeTimer = 0
    soundBackTimer = 0
    SND.back(lift)           -- the game sound: back over the lift, or at once
    SND.muf.lift(lift)       -- muffled hearing: off as the sound comes back over the lift (at a fifth), or at once
    restoreSpeed()
    stopDeathSound()
    SND.hush(lift)           -- heartbeat / ringing: fade out with the lift, and no heartbeat for this blackout
    blurActive = false
    blurLevel = 0            -- stop the blur (it's per-frame, nothing else to undo)
    recoveryBlurLevel = 0
    recoveryBlurArmed = false
    restoreHiddenUI(lift and lift + 0.15)   -- the game's UI apps only once the black is gone
    DRIVER.unblock()         -- give the controls back (reset, map change, mod off...)
end

local wasWindowOpen = false
-- set true when OUR mod is disabled (detected in onModDeactivated); makes onUpdate a
-- no-op and then unloads us, since a "manual" mod extension isn't auto-unloaded on disable
local deactivated = false
-- Only draw our imgui when we're actually in gameplay -- NOT the main menu and NOT on a
-- loading screen. We QUERY this each frame (the onUiChangedState hook isn't broadcast to
-- arbitrary extensions, so relying on it left the window hidden forever). The game itself
-- treats the main menu as getMissionFilename()=="" (see core_gamestate.sendShowMainMenu),
-- and core_gamestate.loading() is a read-only "is a loading screen up" check.
-- NEVER call core_gamestate.loadingScreenActive() here: despite the name it is not a query,
-- it is the UI's "my loading screen is now up" signal. Calling it every frame (1.0.0-1.0.3)
-- spammed the log with "ui told us loading screen is now loaded", cost players FPS, and
-- told the game a loading screen was up when it wasn't. pcall on plain function refs (no
-- closure) so this per-frame check allocates nothing.
local function inGameplay()
    local ok, mission = pcall(getMissionFilename)
    if not ok or mission == nil or mission == "" then return false end
    local gs = core_gamestate
    if gs and type(gs.loading) == "function" then
        local ok2, busy = pcall(gs.loading)
        if ok2 and busy then return false end
    end
    return true
end

-- "Pass out" trigger: if the car is left upside down (roof-down) long enough, the
-- driver blacks out -- and unlike a crash blackout it HOLDS until you're flipped back
-- over or you reset. The vehicle's up-vector points to world-up (z near 1) when upright
-- and flips to z near -1 on its roof. The pass-out point is user-set as an ANGLE
-- (PASSOUT.angle, degrees from upright): up.z below cos(angle) means "upside down".
-- Come to once rolled back past that + a small hysteresis gap so it doesn't flicker.
local FLIP_HYST = 0.3         -- up.z gap between passing out and coming to (anti-flicker)
local flipTimer = 0
local function readUpZ()
    local z
    pcall(function()
        local veh = be:getPlayerVehicle(0)
        if veh then z = vec3(veh:getDirectionVectorUp()).z end
    end)
    return z
end

-- end a held passout blackout: fade the black back out, regain vision, return audio
local function releasePassout()
    if not heldActive then return end
    local drowned = PASSOUT.drowning   -- drowning has its own Come-to fade and sound fade-in
    heldActive = false
    PASSOUT.drowning = false
    isShowing  = false
    flipTimer  = 0
    local fadeOut = drowned and PASSOUT.drownFadeOut[0] or PASSOUT.fadeOut[0]
    pcall(function()
        be:executeJS("window.__DeathScreen && window.__DeathScreen.release(" ..
            math.floor(fadeOut * 1000 + 0.5) .. ");")
    end)
    if recoveryBlurPtr[0] then fireRecoveryBlur() end   -- vision returns as the black lifts
    SND.onWake()                                        -- the heartbeat as you come to (and muffled hearing's sound back)
    if not SND.muf.phase then
        SND.back(drowned and PASSOUT.drownSndBack[0] or soundBackFadePtr[0])   -- bring the muted audio back (swell if set)
    end
    -- the black is still easing out here, so hold the game's UI back until it's actually
    -- gone (+ a beat) instead of popping it in over the fade
    restoreHiddenUI(fadeOut + 0.15)
    cooldownTimer = RETRIGGER_COOLDOWN
end

local function updateFlipout(dt)
    local thr = math.cos(PASSOUT.angle[0] * math.pi / 180)   -- up.z below this = "upside down"
    -- holding a passout blackout: release the instant we're flipped back (or lose the vehicle)
    if heldActive then
        if PASSOUT.drowning then return end   -- a drowning blackout lifts out of the water (PASSOUT.updateDrown)
        local z = readUpZ()
        if (not z) or z > thr + FLIP_HYST then
            if z and PASSOUT.under then   -- flipped back, but still under water: stays black, as drowning
                PASSOUT.drowning = true
                PASSOUT.handSound()
                lastReason = "drowned (underwater)"
                return
            end
            releasePassout()
        end
        return
    end
    if not (enabledPtr[0] and PASSOUT.on[0]) or isShowing or cooldownTimer > 0 or DRIVER.left > 0 then   -- passout is independent of 'Enable blackout'
        flipTimer = 0
        return
    end
    local z = readUpZ()
    if z and z < thr then
        flipTimer = flipTimer + (dt or 0)
        if flipTimer >= PASSOUT.time[0] then
            flipTimer = 0
            lastReason = "passed out (upside down)"
            triggerDeathScreen(false, nil, true)   -- HELD full blackout until righted / reset
        end
    else
        flipTimer = 0                    -- righted itself (or only on its side): reset
    end
end

-- "Drowning blackout": once (nearly) the whole car has been under water for drownTime
-- seconds, fade slowly to black and HOLD it like the pass-out, until a reset or recover
-- (cancelDeathScreen) or the car is out of the water, which brings you round the way a
-- pass-out does (releasePassout). A crash blackout about to lift with the car in the water
-- stays black instead and waits up to drownTime for the car to go under, then carries on as
-- the drowning blackout (or lifts as it would have); a pass-out flipped back under water
-- stays black as the drowning blackout too.
-- Only the player's own car, only while the setting is on (off = no water checks at all),
-- never on foot (walking mode drives a "unicycle" vehicle). The check runs in the car's own
-- Lua a few times a second: one node first (its reference node, low in the middle), the
-- whole car only while that one is wet. The car answers with the share of its nodes under
-- water (M.onWater). The command only uses locals, so the game logs no new globals.
-- Its fade to black, Come-to fade and sound are its own settings (PASSOUT.drown*).
PASSOUT.UNDER = 0.9        -- this share of the car's nodes under water counts as under water
PASSOUT.OUT   = 0.5        -- below this share it's out of the water again (the gap stops flicker)
PASSOUT.waitT = 0          -- >0: a crash blackout kept black in the water, seconds left to go under
PASSOUT.WATER_CMD = [[
    local ref = v and v.data and v.data.refNodes and v.data.refNodes[0] and v.data.refNodes[0].ref
    local wet = 0
    if ref and obj:inWater(ref) then
        local n, w = 0, 0
        for _, node in pairs(v.data.nodes) do
            if node.cid then
                n = n + 1
                if obj:inWater(node.cid) then w = w + 1 end
            end
        end
        if n > 0 then wet = w / n end
    end
    obj:queueGameEngineLua('if extensions.DeathScreen and extensions.DeathScreen.onWater then extensions.DeathScreen.onWater(' .. obj:getId() .. ',' .. string.format('%.3f', wet) .. ') end')
]]
-- forget the water state; vid = the car checked from now on (nil = none)
PASSOUT.dry = function(vid)
    PASSOUT.vid, PASSOUT.under, PASSOUT.underT, PASSOUT.pollT, PASSOUT.wet = vid, false, 0, 0, 0
end
-- A crash blackout's "Hear game before you recover" waits while the car is in the water
-- (its reference node, low in the middle, is wet) and the blackout could still be kept as the drowning
-- blackout, so the sound never comes back just to be cut again. It comes back once that's
-- settled: the black starts lifting (not kept, or the wait for the car to go under is over),
-- or the car is out of the water. Kept as the drowning blackout, it stays cut
-- (soundBackTimer = 0 at the hand-over).
PASSOUT.waitSound = function()
    return PASSOUT.vid ~= nil and (PASSOUT.wet or 0) > 0 and isShowing and not heldActive
        and not PASSOUT.forced and activeTimer > fadeOutPtr[0] + 0.25
end
-- A blackout that becomes the drowning blackout (a crash blackout kept black, a pass-out
-- flipped back under water) follows the drowning's sound settings from then on: cut = the
-- sound stays cut (if it wasn't, it fades out now; if it was on its way back, it fades out
-- again from there); not cut = it comes back. With Muffled hearing it's muffled again until
-- you come to from the drowning, and not cut = at muffled hearing's drop (SND.muf.drop).
PASSOUT.handSound = function()
    if SND.muf.on[0] then SND.muf.phase = "hold" end
    if PASSOUT.drownCut[0] then
        -- a death sound FILE still playing keeps its channels on (muteGame's keepFile): one in
        -- the UI page may still fail over to the intercom
        if not soundCutActive then muteGame((SND.ic or SND.web) and "(file)" or "", PASSOUT.drownSndOut[0])
        elseif soundBackFadeTimer > 0 or SND.level > 0 then   -- (or at muffled hearing's drop)
            soundBackFadeTimer = 0
            local t = PASSOUT.drownSndOut[0]
            if t > 0 then SND.outDur, SND.outT = t / math.max(0.01, SND.level), t
            else setGameVolumeScale(0) end
        end
    elseif SND.muf.phase then
        SND.muf.drop()
    elseif soundCutActive then
        SND.back(PASSOUT.drownSndBack[0])
    end
end
-- how much of the car is under water, for the log
PASSOUT.pct = function() return math.floor((PASSOUT.wet or 0) * 100 + 0.5) .. "%" end
-- the crash blackout carries on as the drowning blackout: black until the car is out of the
-- water or a reset, with the drowning's sound settings
PASSOUT.handOver = function()
    PASSOUT.waitT = 0
    heldActive, PASSOUT.drowning = true, true
    soundBackTimer = 0
    PASSOUT.handSound()
    lastReason = "drowned (underwater)"
    log('I', "DeathScreen", "The car is under water (" .. PASSOUT.pct() .. "): the crash blackout carries on as the drowning blackout.")
end
-- the car didn't go under in time (or it's out of the water, or the water checks stopped):
-- the black lifts the way it would have, from now
PASSOUT.lift = function(why)
    PASSOUT.waitT = 0
    activeTimer = math.min(activeTimer, fadeOutPtr[0] + 0.25)
    SND.js("release(" .. math.floor(fadeOutPtr[0] * 1000 + 0.5) .. ")")
    log('I', "DeathScreen", "Crash blackout in the water: " .. why .. ", so the black lifts.")
end
PASSOUT.updateDrown = function(dt)
    local veh, vid = nil, nil
    if enabledPtr[0] and PASSOUT.drown[0] then
        veh = be:getPlayerVehicle(0)
        if veh and veh:getJBeamFilename() ~= "unicycle" then vid = be:getPlayerVehicleID(0) end
    end
    if vid ~= PASSOUT.vid then
        -- setting off, on foot, or another car now: a drowning blackout can't tell any more
        -- when you're out of the water, so it lifts
        if heldActive and PASSOUT.drowning then releasePassout() end
        if PASSOUT.waitT > 0 then PASSOUT.lift("the water checks stopped") end
        PASSOUT.dry(vid)
    end
    if not vid then return end
    PASSOUT.pollT = PASSOUT.pollT - (dt or 0)
    if PASSOUT.pollT <= 0 then
        PASSOUT.pollT = 0.25
        pcall(function() veh:queueLuaCommand(PASSOUT.WATER_CMD) end)
    end
    if heldActive and PASSOUT.drowning then
        if not PASSOUT.under then releasePassout() end   -- out of the water: come to, like after a pass-out
        return
    end
    if PASSOUT.under then PASSOUT.underT = PASSOUT.underT + (dt or 0) end
    if isShowing then
        if heldActive or PASSOUT.forced then return end   -- a pass-out, or the Test button's: never kept
        if PASSOUT.waitT > 0 then
            -- kept black in the water: once the car is under, it's the drowning blackout;
            -- out of the water, or not under within the Underwater time, the black lifts
            PASSOUT.waitT = PASSOUT.waitT - (dt or 0)
            if PASSOUT.under then PASSOUT.handOver()
            elseif PASSOUT.wet <= 0 then PASSOUT.lift("the car is out of the water")
            elseif PASSOUT.waitT <= 0 then
                PASSOUT.lift("the car wasn't under within " .. string.format("%.1f", PASSOUT.drownTime[0]) .. " s (" .. PASSOUT.pct() .. ")")
            end
        elseif PASSOUT.wet > 0 and activeTimer <= fadeOutPtr[0] + 0.55
                and activeTimer > fadeOutPtr[0] + 0.25 then
            -- a crash blackout about to lift (in the last 0.3 s before its fade-out starts) with
            -- the car in the water: it stays black (one blackout, never black, lifting, black
            -- again), as the drowning blackout if the car is under, else until it is (onUpdate
            -- doesn't count the blackout down meanwhile). Never once the black has started
            -- lifting, and never the Test button's.
            SND.js("hold()")
            if PASSOUT.under then PASSOUT.handOver()
            else
                PASSOUT.waitT = PASSOUT.drownTime[0]
                log('I', "DeathScreen", "Crash blackout in the water (" .. PASSOUT.pct() .. " under): kept black for up to "
                    .. string.format("%.1f", PASSOUT.drownTime[0]) .. " s for the car to go under.")
            end
        end
        return
    end
    if not PASSOUT.under or PASSOUT.underT < PASSOUT.drownTime[0] or cooldownTimer > 0 or DRIVER.left > 0 then return end
    lastReason = "drowned (underwater)"
    triggerDeathScreen(false, nil, true, nil, true)   -- held, slow fade, no hazard lights
end
M.onWater = function(vid, wet)   -- the car's answer to PASSOUT.WATER_CMD
    if vid ~= PASSOUT.vid then return end   -- a late answer from a car we no longer check
    wet = tonumber(wet) or 0
    PASSOUT.wet = wet   -- > 0: the car is in the water at all (PASSOUT.waitSound)
    if wet >= PASSOUT.UNDER then
        PASSOUT.under = true
    elseif wet < PASSOUT.OUT then
        PASSOUT.under, PASSOUT.underT = false, 0
    end
end

local function onUpdate(dtReal)
    if deactivated then
        -- our mod was disabled: stop everything and unload ourselves (deferred here so
        -- we're outside the onModDeactivated hook iteration). Once unloaded, onUpdate
        -- stops being called at all.
        pcall(function() extensions.unload("DeathScreen") end)
        return
    end
    updateDetection(dtReal)
    updateFlipout(dtReal)
    PASSOUT.updateDrown(dtReal)
    updateDamageVignette(dtReal)
    updateBlur(dtReal)
    -- keep a rolling pre-crash node snapshot while driving fast enough to crash (deform direction);
    -- free when the injury report is off, when parked/slow, or while a death screen is up
    if windowOpen[0] then   -- live-refresh the preset list from the Presets/ folder while the window is open
        presetPollT = presetPollT - (dtReal or 0)
        -- (and the "Not in the sounds folder" notes: a file just added clears its note)
        if presetPollT <= 0 then presetPollT = 1.0; refreshPresets(); SND.ok = {} end
    end
    if INJ.on[0] and INJ.deform[0] and not isShowing and DEF.speed > 8 then   -- low gate: slow door-hit lineups still get a snapshot
        DEF.snapT = DEF.snapT - (dtReal or 0)
        if DEF.snapT <= 0 then DEF.snapT = 0.5; snapshotDeform() end
    end
    if DEF.queryT > 0 then   -- fire the deform query ~0.5s after a crash -> onDeformResult shows the report
        DEF.queryT = DEF.queryT - (dtReal or 0)
        if DEF.queryT <= 0 then DEF.queryT = 0; queryDeform() end
    end

    -- senses-before-vision: bring the game audio back while the screen is still black
    if soundBackTimer > 0 then
        soundBackTimer = soundBackTimer - (dtReal or 0)
        if soundBackTimer <= 0 and PASSOUT.waitSound() then
            soundBackTimer = 0.01         -- in the water: waits until it's settled whether you drown
        elseif soundBackTimer <= 0 then
            soundBackTimer = 0
            local fade = soundBackFadePtr[0]
            if SND.muf.phase == "hold" then
                SND.muf.back()            -- muffled hearing: back its own way, over Hearing returns over
            elseif fade > 0 then
                soundBackFadeDur = fade   -- swell it back in over this many seconds
                soundBackFadeTimer = fade
                SND.sq = false
            else
                unmuteGame()              -- instant: hear the world again at once
            end
        end
    end
    -- deferred restore of the game's UI (apps / forced CEF), armed by restoreHiddenUI(delay)
    -- when a screen ended while its black was still fading out
    if UIAPPS.restoreT > 0 then
        UIAPPS.restoreT = UIAPPS.restoreT - (dtReal or 0)
        if UIAPPS.restoreT <= 0 then restoreHiddenUI() end   -- no arg = restore now
    end
    -- swell the game audio back up from silence to the player's volume
    if soundBackFadeTimer > 0 then
        soundBackFadeTimer = soundBackFadeTimer - (dtReal or 0)
        if soundBackFadeTimer <= 0 then
            soundBackFadeTimer = 0
            unmuteGame()                  -- finished: snap to the exact saved volumes, clear the cut
        else
            local x = 1 - soundBackFadeTimer / soundBackFadeDur
            setGameVolumeScale(SND.sq and x * x or x)   -- (muffled hearing's: quiet a while, then faster)
        end
    end
    -- fade the game audio out (a drowning blackout set to fade it instead of cutting it)
    if SND.outT > 0 then
        SND.outT = SND.outT - (dtReal or 0)
        setGameVolumeScale(math.max(0, SND.outT / SND.outDur))
    end

    if isShowing and not heldActive then   -- a held passout doesn't tick down; it's released by updateFlipout
        if PASSOUT.waitT <= 0 then             -- (kept black in the water: it waits, PASSOUT.updateDrown)
            activeTimer = activeTimer - (dtReal or 0)
        end
        -- fire the recovery blur right as the black starts lifting (the fade-back phase),
        -- so the world is blurry as it appears and then sharpens = regaining vision
        if recoveryBlurArmed and activeTimer <= fadeOutPtr[0] + 0.25 then
            fireRecoveryBlur()
        end
        if SND.wake and activeTimer <= fadeOutPtr[0] + 0.25 then
            SND.onWake()          -- the heartbeat, at the same moment: you're coming to
        end
        if activeTimer <= 0 then
            isShowing = false
            soundBackTimer = 0
            if not (SND.sq and soundBackFadeTimer > 0) then   -- (muffled hearing's carries on coming back)
                soundBackFadeTimer = 0
                unmuteGame()      -- restore audio when the blackout ends
            end
            cooldownTimer = RETRIGGER_COOLDOWN
            restoreHiddenUI()     -- bring the settings window back if we hid it
        end
    elseif cooldownTimer > 0 and not heldActive then
        cooldownTimer = cooldownTimer - (dtReal or 0)
        if cooldownTimer <= 0 then DRIVER.forget() end   -- lock over: a crash during it can't fire late
    end
    -- respawn protection counts down, never longer than the slider says: lowering the slider
    -- (or Reset all to defaults, or loading a preset) cuts a running one short at once
    if DRIVER.left > 0 then
        DRIVER.left = math.min(DRIVER.left, DRIVER.protect[0]) - (dtReal or 0)
        if DRIVER.left <= 0 then DRIVER.forget() end     -- protection over: same
    end
    -- blocked controls come back as the screen starts to clear (the recovery-blur moment),
    -- or at once if the screen ended another way, blocking was switched off, or the player
    -- is in a different car now
    if DRIVER.vid and (not DRIVER.block[0] or not isShowing
            or (not heldActive and activeTimer <= fadeOutPtr[0] + 0.25)
            or be:getPlayerVehicleID(0) ~= DRIVER.vid) then
        DRIVER.unblock()
    end

    if slowmoActive then
        slowmoTimer = slowmoTimer - (dtReal or 0)   -- real time, unaffected by the slow-mo itself
        if slowmoTimer <= 0 then restoreSpeed() end
    end

    if SND.fadeT > 0 then
        SND.fadeT = SND.fadeT - (dtReal or 0)
        if SND.fadeT <= 0 then
            SND.fadeT = 0
            pcall(function()
                local snd = SND.id and scenetree.findObjectById(SND.id)
                if snd then snd:stop(SND.fadeAmt) end   -- ease it out at the end
            end)
            SND.id = nil
        end
    end

    if inGameplay() then
        installUI()   -- inject the overlay + warm up the message fonts EARLY (self-guards),
                      -- so fonts are fully loaded well before any crash (no first-render swap)
        drawFirstRunNotice()   -- one-time keybind help for fresh installs (self-guards)

        if windowOpen[0] then
            drawSettingsWindow()
        elseif wasWindowOpen and not uiHiddenByTrigger then
            -- Genuine user close (not our auto-hide): flush settings so the window
            -- remembers being closed and any live text edits persist.
            saveSettings()
        end
        wasWindowOpen = windowOpen[0]
    end
end

local function onExtensionLoaded()
    loadSettings()
    refreshPresets()   -- load presets from the Presets/ folder (loadSettings migrated any legacy ones)
    log('I', "DeathScreen", "Death Screen loaded. Bind keys under Options > Controls > Death Screen.")
end

local function onExtensionUnloaded()
    cancelDeathScreen()           -- never leave the game muted / slowed / blacked out
    -- remove the injected overlay/DOM + stop the browser animation loop so disabling
    -- the mod leaves no trace (and a re-enable re-injects cleanly)
    pcall(function()
        if be and be.executeJS then
            be:executeJS("window.__DeathScreen && window.__DeathScreen.teardown();")
        end
    end)
    uiInstalled = false
end

-- A "manual"-mode mod extension (required by the game for mod scripts) is NOT auto-
-- unloaded when the mod is disabled, so our effects would keep running with no way to
-- reach the settings. onModDeactivated fires for EVERY mod; our own files are unmounted
-- BEFORE it fires, so if OUR extension file is gone, WE were the one disabled -> stop
-- immediately and flag onUpdate to unload us.
-- true while our own extension file is still mounted. Checks BOTH slash forms because
-- FS:fileExists is inconsistent about the leading slash (see the sound-path code) -- if
-- we only checked one form and it returned false while mounted, we'd wrongly unload
-- ourselves whenever ANY other mod is disabled. If FS is unavailable we assume mounted.
local function ownFileMounted()
    if not FS or not FS.fileExists then return true end
    return FS:fileExists("/lua/ge/extensions/DeathScreen.lua")
        or FS:fileExists("lua/ge/extensions/DeathScreen.lua")
end

local function onModDeactivated()
    pcall(function()
        if not ownFileMounted() then       -- our files unmounted -> WE were disabled
            cancelDeathScreen()
            if be and be.executeJS then
                be:executeJS("window.__DeathScreen && window.__DeathScreen.teardown();")
            end
            uiInstalled = false
            deactivated = true
        end
    end)
end

-- Resetting/recovering the vehicle ends an active death screen: cut the sting,
-- bring the audio + time scale back, clear the black screen, and reopen the
-- window if we hid it. Also resets the tuning peak so the next run reads fresh.
-- With "Smooth lift on reset" the black lifts and the audio comes back over its Lift time.
-- A recover (rewind) fires this at its start and again when it ends: the second one just
-- carries on from where the lift and the audio are.
local function onVehicleResetted(vid)
    if vid ~= be:getPlayerVehicleID(0) then return end
    cancelDeathScreen(DRIVER.lift[0] and DRIVER.liftTime[0] or nil)   -- "Smooth lift on reset"
    PASSOUT.dry(PASSOUT.vid)   -- drowning: the time under water starts again
    DRIVER.protectNow()   -- respawn protection starts now
    peakDamage = 0
    dmgWindow = {}
    recentDamage = 0
    dmgAccum = 0
    STOP.reset(); STOP.best = 0   -- a reset/recover jumps the speed to 0: that isn't a crash
    dmgClear()   -- clear the damage flash on reset
    local mo = map and map.objects and map.objects[vid]
    lastDamage = (mo and mo.damage) or 0
end

-- keep the black screen from surviving a level change
local function onClientEndMission()
    cancelDeathScreen()
    lastVid = -1
    dmgWindow = {}
    recentDamage = 0
end

--------------------------------------------------------------------------------
-- PUBLIC API  (called from keybinds in DeathScreen.json)
--------------------------------------------------------------------------------
M.toggleUI = function() windowOpen[0] = not windowOpen[0]; saveSettings() end
M.test     = function() lastReason = "manual test"; triggerDeathScreen(true) end
M.testBlur = function() triggerBlur() end
M.trigger  = function() triggerDeathScreen(true) end   -- lets other mods force it
M.toggleEnabled = function()
    enabledPtr[0] = not enabledPtr[0]
    saveSettings()
    showToast(enabledPtr[0] and "Death Screen: ON" or "Death Screen: OFF",
              enabledPtr[0] and "#2fd94b" or "#c9302c")
end

M.onUpdate = onUpdate
M.onPreRender = function(dtReal)    -- each render frame: the full-screen crash blur, and muffled hearing
    renderBlur()
    SND.muf.apply()                  -- (after the game's core_sounds: M.dependencies)
end
M.onExtensionLoaded = onExtensionLoaded
M.onDeformResult = onDeformResult   -- async deform-direction result from the vehicle
M.onExtensionUnloaded = onExtensionUnloaded
M.onVehicleResetted = onVehicleResetted
M.onStopRecovering = function() DRIVER.protectNow() end   -- recover (rewind) ended: respawn protection
M.onClientEndMission = onClientEndMission
M.onModDeactivated = onModDeactivated   -- shut down cleanly when our mod is disabled
-- the game's UI page was (re)loaded: our injected overlay is gone with the old page, so
-- re-inject it on the next gameplay frame (else it only worked until the first UI reload)
M.onUiReady = function() uiInstalled = false; SND.preKey = "" end   -- (the new page has no sounds loaded yet either)
-- the UI page couldn't play a death sound file: GE plays it on the intercom (SND.failed)
M.soundFailed = function(id, why) SND.failed(id, why) end
M.onInit = function() setExtensionUnloadMode(M, "manual") end

return M
