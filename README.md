# Death Screen

A client-side BeamNG.drive mod that blacks out your screen for a moment when you crash hard - a cinematic knockout, GTA "WASTED"-style - then brings you back to your senses. Purely visual (except the optional hazard lights, which switch on your car's real hazards), and every part is tunable in-game.

Works in singleplayer freeroam and in multiplayer (no server-side setup needed). Made for BeamNG.drive 0.40.6; older versions aren't supported.

## Features

- **Severity-based blackout** on a hard crash - reads how much damage energy your car dumps in a split second and how suddenly it stops, so brushing a wall at speed or bumping something in a heavy truck doesn't set it off. **Crash sensitivity** (Low / Medium / High) tunes it in one click.
- **Scales with the crash** (optional) - bigger hits get a longer, darker blackout.
- **Crash blur** - the whole screen goes blurry like being dazed.
- **Blur on recovery** - your vision comes back blurry and sharpens as the black lifts.
- **Damage flash** - an FPS-style colored edge flash on *any* crash, even light ones.
- **Cut game sound** during the blackout, with the world's audio returning *before* your vision does.
- **Pass out when upside down** - left on your roof too long and the driver blacks out, no crash needed.
- **Drowning blackout** (optional) - if your car ends up under water, the screen slowly fades to black and stays black until you reset, recover or get out of the water.
- **Respawn protection** - for a few seconds after you reset, recover or spawn, nothing can kill you, so getting rear-ended straight after a respawn online doesn't black you out again.
- **Smooth lift on reset** - reset or recover during a blackout and the black lifts over a second while the game sound fades back, instead of cutting off at once. Your controls work straight away.
- **Block controls while dead** (optional) - your steering, throttle, brake, clutch and parking brake do nothing until the screen starts to clear.
- **Hazard lights after a crash** (optional) - your car's hazard lights come on when the death screen fires and go off when you reset. They're your car's real lights, so other players online will likely see them.
- **Heartbeat, muffled hearing and tinnitus** (optional) - as you come to after a blackout you hear your heart pounding and slowing down, with the screen edges pulsing on each beat, and the game sound comes back slowly, muffled at first; after a crash, a short, quiet ringing in your ears. No sound files needed.
- **Injury report (experimental)** - reads your car's *real crash deformation* to list the injuries you'd have sustained: where you got hit, whether the crumple zones saved you, and how badly.
- Optional **slow-motion** (scales with the crash, works with *or* without the blackout), a **custom death sound** (with its own volume and fades), and a fully-styled **on-screen message** (17 fonts, title + subtitle colors and sizes, glow, and screen position).
- **Presets** - save your settings under a name and switch between them (a "cinematic" set, a "subtle" set...).
- One **global master switch**, per-effect toggles, and a **reset all to defaults** button.
- Full in-game settings window: a **Simple** view with the essentials and an **Advanced** view with every setting, hover tooltips and right-click-to-type sliders.

## Install

**From the BeamNG repository (recommended):** search for **Death Screen** in-game under *Repository*, or on the BeamNG resources site, and install with one click.

**Manual:** drop the mod's `.zip` into `%localappdata%\BeamNG\BeamNG.drive\current\mods`. It's client-side, so it also works in multiplayer - just install it as a client mod.

## Controls

Bind these under **Options > Controls > Death Screen** (they ship unbound so they never clash with your existing keys):

| Action | What it does |
| --- | --- |
| Death Screen: Settings | Open/close the settings window |
| Death Screen: On/Off | Toggle the whole mod on or off (quick toast) |
| Death Screen: Test | Trigger the blackout to preview / tune it |
| Death Screen: Test Blur | Trigger the crash blur to preview it |

On a fresh install the settings window opens on its own, in the Simple view, and a small centered popup explains how to bind a key to reopen it later (with an **Open controls** button that jumps straight to the bindings page) and where to switch to the Advanced view. The popup goes away the moment you bind a key. Once you close the window it stays closed and remembers that - so the keybind is how you get it back.

## Settings

The window is split into collapsible sections. Hover the **(?)** on any option for an explanation, right-click any slider to type an exact value, and use **Reset all to defaults** (bottom of the window) to undo your tuning. Section layout and window size are remembered across restarts.

### Simple and Advanced views

A **Simple | Advanced** switch sits at the top of the window. The view you're in is filled red.

- **Simple** shows each effect's on/off switch and the few settings most players change. **Advanced** shows every setting.
- Switching only hides or shows rows. It never changes a setting, and a setting hidden in Simple keeps working as you set it.
- A new install starts in Simple. If you're updating from 1.0.5 or older, you start in Advanced, so nothing you've set seems to disappear. After that, the window remembers the view you last picked.
- The view isn't part of presets, and **Reset all to defaults** leaves it alone.

In the tables below, **View** says where a setting shows: **Simple** = in both views, **Advanced** = only in the Advanced view. An indented setting only shows while the one above it is on.

### Top level

| Setting | View | Default | What it does |
| --- | --- | --- | --- |
| Enabled | Simple | on | **Global master.** Off = nothing happens on a crash at all (no blackout, blur, or damage flash). |
| Hide window during death screen | Advanced | on | Auto-closes the settings window while the death screen plays, then reopens it after. |
| Hide UI apps during death screen | Advanced | on | Hides the game's UI apps (minimap, gauges...) while the death screen plays, then brings them back. The minimap otherwise draws on top of the blackout. Turn it off if you already play with your UI apps hidden, or they'll be switched back on after a crash. |
| Show even with the game UI hidden | Advanced | off | If you play with the whole game UI off (Alt+U), the death screen can't draw - it lives inside that UI layer. This switches the layer back on just for the death screen and off again right after, so you get the blackout without getting your HUD back. Your Alt+U state is left as you had it. |

### Presets

Save your current setup under a name, then switch between presets instantly - e.g. a "cinematic" set and a "subtle" set.

- **Both views:** pick a preset from the dropdown and click **Load**. Picking alone doesn't load anything.
- **Advanced view:** type a name and hit **Save preset**; **Open presets folder**; and the list of your presets, each with **Load** and **X** (delete). **X** asks first: **Yes, delete** or **Cancel**.

A preset holds your effect settings. Your own setup stays out of it: **Enabled**, the three window options at the top and **Play on the game's intercom** are never saved in a preset, and loading one leaves them as you have them. So does the view. **Reset all to defaults** leaves your saved presets untouched.

### Sharing and installing presets

Each preset is its own `.json` file in the `settings/DeathScreen/Presets` folder of your BeamNG userfolder (`%localappdata%\BeamNG\BeamNG.drive\current\settings\DeathScreen\Presets`). The **Open presets folder** button (Advanced view) opens it for you.

**To share a preset:** save it, open the presets folder and send the file (for example `Cinematic.json`). If it uses your own sound files, send those too: they're in the sounds folder (the **Open sounds folder** button under **Death sound**, in the **Sound** section).

**To install a preset you were sent:**

1. Put the `.json` file in your presets folder. It shows up in the presets dropdown within a second, no restart needed, under the file's name.
2. Pick it and click **Load**. It replaces your settings (all but your own setup, see above), so save yours as a preset first if you want to keep them.
3. If it uses sound files you don't have, the window shows **Not in the sounds folder:** and the file's name under that sound, and that sound stays silent; everything else works. Put the file in your sounds folder and it plays from the next crash, and the note goes within a second. Or pick one of your own sounds instead.

If a preset file is broken (half-copied, or a typo from editing it by hand), it still shows in the list, and **Load** says **Couldn't read this preset** under the dropdown and changes nothing.

A preset made with an older version of the mod only changes the settings that version had; the rest stay as you have them.

### Blackout

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Enable blackout | Simple | on | - | The blackout itself. Off = keep the other effects with no black screen. |
| Blackout length | Simple | 4.0 s | 0.5 - 15 | How long it stays fully black. |
| Fade to black | Advanced | 0.12 s | 0 - 3 | How fast it goes black on impact (0 = instant). |
| Fade back in | Advanced | 0.9 s | 0 - 5 | How gently it fades back afterwards. |
| Smooth lift on reset | Advanced | on | - | When you reset or recover during any blackout (crash, passing out or drowning), the black lifts over the Lift time instead of vanishing at once, and the game sound fades back with it. Your controls work straight away. Off = it clears at once. |
| &nbsp;&nbsp;Lift time | Advanced | 1.0 s | 0.1 - 5 | How long the black takes to lift after a reset or recover. Keep it short if you reset a lot, e.g. in races. |
| Darkness | Advanced | 1.0 | 0.3 - 1.0 | 1.0 = fully black; lower = tinted. |
| Scale blackout with crash force | Advanced | off | - | Bigger crashes get a longer and darker blackout (the values above become the maximums). |
| &nbsp;&nbsp;Min blackout | Advanced | 1.5 s | 0.1 - 15 | Shortest blackout, for a crash that just barely triggers. |
| &nbsp;&nbsp;Min darkness | Advanced | 0.5 | 0.1 - 1.0 | Lightest darkness for a barely-triggering crash. |
| &nbsp;&nbsp;Blackout full-blast force | Advanced | 200000 | 1000 - 500000 | Crash force at/above which you get the full blackout. |
| Tinted edges while black | Simple | off | - | Tints the blackout's edges (default dark red) instead of flat black. Its own layer with independent timing. |
| &nbsp;&nbsp;Edge color | Advanced | dark red | - | The tint's color (with a Reset). |
| &nbsp;&nbsp;Appear after blackout | Advanced | on | - | Wait for full black before it comes in (vs come in with it). |
| &nbsp;&nbsp;Edges fade in / Edges fade-in time | Advanced | on / 0.5 s | 0 - 5 | Fade the tint in (vs snap on). |
| &nbsp;&nbsp;Edges fade out / Edges fade-out time | Advanced | on / 0.5 s | 0 - 5 | Fade the tint out (vs snap off). |
| Block controls while dead | Simple | off | - | While the death screen is up, your steering, throttle, brake, clutch and parking brake do nothing: the car coasts with the pedals released, and the parking brake stays as it was. Everything else still works (reset, recover, camera, menus, gears, lights). You get control back as the screen starts to clear, and anything you're still holding works straight away. |
| Hazard lights after a crash | Simple | off | - | When a crash or passing out upside down sets off the death screen, your car's hazard lights come on (the same switch as the hazard key). Resetting switches them off, like it always does. The Test button leaves them alone. These are your car's real lights, so other players online will likely see them. |

### When it triggers

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Crash sensitivity | Simple | Medium | Low / Medium / High | How big a crash has to be for the death screen. **Low**: only big crashes count (Crash severity 150000, Sudden stop 35 km/h). **Medium**: the defaults (90000, 25 km/h). **High**: smaller crashes count too (50000, 15 km/h). Each level sets **Crash severity** and **Sudden stop** together; **Min speed** and **Needs a sudden stop** stay as they are. If you've set those two numbers yourself, a greyed **Custom** shows instead, and picking a level replaces them. |
| Crash severity | Advanced | 90000 | 500 - 500000 | How hard a crash must be to trigger - the "hardcore" gate. Use the live readout to tune it. |
| Min speed | Advanced | 5 km/h | 0 - 60 | Won't trigger unless you were going at least this fast (blocks fire / slow-crush). |
| Needs a sudden stop | Advanced | on | - | Only counts a crash that really stops you hard. Crash damage depends on the car (a heavy truck racks up big numbers from a slow bump), so this keeps small knocks from killing you and feels the same in every car. Off = crash damage alone decides. |
| &nbsp;&nbsp;Sudden stop | Advanced | 25 km/h | 5 - 150 | How much speed you must lose in a split second (0.15 s). Lower = more crashes count, higher = only brutal ones. |
| Pass out when upside down | Simple | on | - | A second way to trigger: left on your roof long enough and the driver passes out - the screen blacks out, no crash needed. Holds until you flip back over or reset. Independent of "Enable blackout" - you can have pass-out blackouts with no crash blackout at all. Its sound is under **Death sound**, in the **Sound** section. |
| &nbsp;&nbsp;Upside-down time | Simple | 13.5 s | 1 - 30 | How long inverted before you pass out (righting the car resets the timer). |
| &nbsp;&nbsp;Upside-down angle | Advanced | 120° | 90 - 170 | How far the car must tip to count as upside down. 90° = resting on its side, 170° = almost dead inverted. Lower = passes out more easily. |
| &nbsp;&nbsp;Pass-out fade | Advanced | 1.5 s | 0 - 5 | How gradually the screen fades to black as you pass out - a faint, not the crash's instant snap. |
| &nbsp;&nbsp;Pass-out come-to fade | Advanced | 1.2 s | 0 - 5 | How gradually your vision returns when you come to. |
| Drowning blackout | Simple | off | - | If nearly your whole car is under water for long enough, the screen slowly fades to black and stays black until you reset, recover, or the car gets out of the water. Getting out brings your vision back with the recovery blur, like after passing out. If you crash into the water, it's one blackout: if the car is in the water when the crash blackout would lift, the screen stays black, and once the car is under it carries on as the drowning blackout; if the car isn't under within the **Underwater time**, the black lifts as usual. The crash's game sound waits while the car is in the water. No hazard lights. Only your own car: on foot nothing happens. Off = the mod doesn't check for water at all. Its sound settings are in the **Sound** section. |
| &nbsp;&nbsp;Underwater time | Simple | 5.0 s | 1 - 30 | How long nearly the whole car has to be under water before the screen starts fading. Getting out of the water starts the count again. A crash blackout that ends with the car in the water waits this long for the car to go under. |
| &nbsp;&nbsp;Drowning fade | Advanced | 3.0 s | 0 - 10 | How slowly the screen fades to black as you drown. 0 = instant. |
| &nbsp;&nbsp;Drowning come-to fade | Advanced | 1.2 s | 0 - 5 | How slowly your vision comes back when the car gets out of the water. 0 = instant. |
| Respawn protection | Advanced | 3.0 s | 0 - 30 | After you reset, recover, spawn or switch cars, no death screen for this long - e.g. when someone rear-ends you right after you respawn online. Also holds back slow-mo, passing out and drowning; the crash blur and damage flash still show. 0 = off. |

In the Advanced view, the window also shows a **live damage readout**, a **peak**, and your **biggest sudden stop**. To dial it in: do a light tap and note the numbers, then a real crash and note those, and set **Crash severity** (and **Sudden stop**) between the two. Hit **Reset** between tests.

### Message (off by default)

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Show message | Simple | off | - | On-screen text that fades in after the screen goes black. |
| &nbsp;&nbsp;Title | Simple | "WASTED" | - | The message's main line. |
| &nbsp;&nbsp;Subtitle | Advanced | - | - | An optional second, smaller line under it. |
| &nbsp;&nbsp;Font | Advanced | Default | - | Pick from 17 fonts, including a **7-segment display** font, Impact, Squada One and more. |
| &nbsp;&nbsp;Title color / Subtitle color | Advanced | red (#c1121f) / grey | - | Separate color pickers for the title and subtitle (each with a Reset). |
| &nbsp;&nbsp;Title size / Subtitle size | Advanced | 88 px / 36 px | 20-240 / 10-200 | Font size for the title and subtitle. |
| &nbsp;&nbsp;Bold / Italic | Advanced | on / off | - | Weight and slant of the message. |
| &nbsp;&nbsp;Letter spacing | Advanced | 8 px | 0 - 40 | Space between characters. |
| &nbsp;&nbsp;Shadow / glow | Advanced | on | - | A soft glow behind the text (defaults to a subtle red so it reads against the black), with its own color and spread. |
| &nbsp;&nbsp;Position | Advanced | Center | - | Put the message at the top, center, or bottom of the screen. |
| &nbsp;&nbsp;Text delay | Advanced | 0.26 s | 0 - 3 | How long after full-black before the message fades in. |

### Injury report (experimental, off by default)

After a crash, an on-screen report lists the "injuries" you sustained. It reads the car's *actual crash deformation* to tell where you got hit (front / rear / driver- or passenger-side / rollover) and whether the crush reached your seat: crumple-zone hits are survivable, cabin intrusion is not, side impacts are deadlier than head-ons at the same speed, and past ~200 km/h nothing saves you. Pure roleplay flavour - odd multi-hit crashes can misread.

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Show injury report | Simple | off | - | The report itself. Works with or without the blackout. |
| &nbsp;&nbsp;Darkly funny | Simple | off | - | Clinical ("Fractured rib") vs dark humour ("Spleen has left the chat"). |
| &nbsp;&nbsp;Deformation-based detection | Advanced | on | - | Reads the car's actual crush for direction + cabin intrusion (recommended). Off = a lighter impulse-only guess. |
| &nbsp;&nbsp;Show impact direction | Advanced | on | - | Lead the report with the detected impact ("Frontal impact", "Driver's-side impact"...). Off = just the injuries. |
| &nbsp;&nbsp;Injury text size | Advanced | 26 px | 10 - 60 | Font size of the report. |
| &nbsp;&nbsp;Injury text color | Advanced | pale red | - | Full color picker (with a Reset). |
| &nbsp;&nbsp;Position | Advanced | Auto | Auto / Top / Center / Bottom | Where the report sits. **Auto** puts it wherever your message isn't - the opposite end from your message position, or centered when there's no message. If any position would land on the message, the report slides just clear of it rather than overlapping (the message is never moved), so picking your message's own spot is safe - it just won't be exactly on that spot. |
| &nbsp;&nbsp;Show after | Advanced | 0.7 s | 0.3 - 6.0 | How long after the crash the report fades in. Auto-capped so the report always has time to be read before the screen clears - push it past your blackout length and it settles near the end rather than flashing by. For a genuinely longer delay, raise the **Blackout length** (that's what this is capped against). With deformation detection on, it also can't beat the ~0.5 s the game needs to read the crush first. |
| &nbsp;&nbsp;Survivability | Advanced | 1.0x | 0.5 - 2.0 | Higher = survive harder hits (roll-cage builds), lower = fragile. |
| &nbsp;&nbsp;Allow fatal injuries | Advanced | on | - | Off = you always "survive" - injuries still listed, just no death line. |

### Effects

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Slow-motion on crash | Simple | off | - | Bullet-time: slows the game, then eases back. Works even with the blackout off, if you just want the slow-mo. (May be overridden by the server in multiplayer.) |
| &nbsp;&nbsp;Game speed | Simple | 0.3 | 0.05 - 1.0 | Time scale during slow-mo (0.30 = 30% speed). |
| &nbsp;&nbsp;Slow-mo length | Advanced | 2.0 s | 0 - 10 | How long it lasts (real seconds). |
| &nbsp;&nbsp;Scale slow-mo with crash force | Advanced | off | - | Bigger crashes get longer and deeper slow-mo (the two values above become the maximums). |
| &nbsp;&nbsp;&nbsp;&nbsp;Min slow-mo length | Advanced | 0.5 s | 0 - 10 | Shortest slow-mo, for a barely-triggering crash. |
| &nbsp;&nbsp;&nbsp;&nbsp;Mildest game speed | Advanced | 0.6 | 0.05 - 1.0 | Game speed for a barely-triggering crash; deepens toward Game speed as crashes get harder. |
| &nbsp;&nbsp;&nbsp;&nbsp;Slow-mo full-blast force | Advanced | 200000 | 1000 - 500000 | Crash force at/above which slow-mo hits full length and depth. |
| Crash blur | Simple | on | - | Blurs the **whole screen** for a moment on a crash, like being dazed (uses the game's own full-screen blur). Fires on its own damage threshold, so it works even with the blackout off. |
| &nbsp;&nbsp;Blur strength | Advanced | 0.8 | 0.05 - 1.0 | How blurry it gets. |
| &nbsp;&nbsp;Blur length | Advanced | 1.2 s | 0.1 - 8 | How long it holds at full before easing off. |
| &nbsp;&nbsp;Blur fade in / Blur fade-in time | Advanced | on / 0.4 s | 0 - 5 | Ease the blur in (vs snap on). |
| &nbsp;&nbsp;Blur fade out / Blur fade-out time | Advanced | on / 0.6 s | 0 - 5 | Ease the blur out (vs snap off). |
| &nbsp;&nbsp;Trigger at damage | Advanced | 30000 | 1000 - 300000 | Crash force that sets the blur off (its own, lower threshold). |
| Blur on recovery | Simple | on | - | After a blackout, the screen fades back in blurry and then sharpens, like regaining your vision. Fires as the black lifts. |
| &nbsp;&nbsp;Recovery strength | Advanced | 0.8 | 0.05 - 1.0 | How blurry your vision is when it first comes back. |
| &nbsp;&nbsp;Clear time | Advanced | 1.5 s | 0.1 - 8 | How long it takes to sharpen. |

### Sound

Every sound setting, in three groups. Muffled hearing muffles the game sound itself, with the game's own inside-the-car sound filter: no sound files needed.

**Game sound**

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Cut game sound | Simple | on | - | Mutes all game audio (engine, tyres, crash, hazards) while black, then restores it. |
| &nbsp;&nbsp;Hear game before you recover | Advanced | on | - | Brings the world's audio back before the screen clears - hearing returns before sight. |
| &nbsp;&nbsp;&nbsp;&nbsp;Audio returns after | Advanced | 1.5 s | 0.1 - 8 | How long after the crash the audio comes back (while still black). |
| &nbsp;&nbsp;&nbsp;&nbsp;Audio fade-in | Advanced | 0.8 s | 0 - 5 | How long the audio takes to swell back in (0 = snaps on). Greyed out with **Muffled hearing on recovery** on: the sound then comes back over its **Hearing returns over** time. |
| Muffled hearing on recovery | Simple | off | - | After any blackout (a crash, passing out or drowning), your hearing comes back slowly: the game sound comes back quiet and muffled, as if you were inside a closed car, clears once it's back to a fifth of its volume, and keeps rising to full. The game's filter is only on or off, so it switches off while the sound is still quiet, where you don't hear the change. With **Hear game before you recover** on, the sound starts coming back at **Audio returns after**, while the screen is still black; otherwise as you come to. With **Cut game sound** off, the sound goes muffled and drops to a tenth at once as the screen goes black, then comes back the same way as you come to. A reset or recover brings it back over the **Lift time** (at once with **Smooth lift on reset** off). In the driver's view the game already muffles the sound this way, so there you only hear it come back slowly. |
| &nbsp;&nbsp;Hearing returns over | Simple | 4.0 s | 0.5 - 20 | How long the game sound takes to come back after a blackout. It's muffled until it's back to a fifth of its volume. While Muffled hearing is on, it takes the place of **Audio fade-in** and **Drowning audio fade-in**, which are greyed out. |

**Death sounds**

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Death sound | Simple | off | - | Plays a one-shot sting the instant it triggers (see below). Stops if you reset mid-playback. Passing out and drowning play a sound too while this is on: their rows are below. |
| &nbsp;&nbsp;Sound | Simple | (none) | - | Pick your sound file from the list (everything in the sounds folder). **Open sounds folder** next to it opens that folder. **Volume** and the fade rows show once you've picked one. |
| &nbsp;&nbsp;Play on the game's intercom | Advanced | off | - | Off = your sound files play through the game's UI, like the heartbeat, with the volume and fades below, following your Master volume. On = they play on the game's intercom, on the output device picked in the game's audio options, at your Intercom volume; the volume and fades don't apply then. Also for the pass-out and drowning sounds. |
| &nbsp;&nbsp;Volume | Simple | 1.00 | 0 - 3 | How loud the sound plays (1.0 = normal), times your Master volume. |
| &nbsp;&nbsp;Fade in sound / Fade-in length | Advanced | off / 1.0 s | 0.1 - 10 | Start the sound silent and bring it up to full volume over this time. |
| &nbsp;&nbsp;Fade out sound / Fade-out length | Advanced | on / 1.0 s | 0.1 - 10 | Ease the sound out over this time at its end, instead of a hard stop. It never takes more than the sound's last half, so a short sound like a gunshot keeps its punch. |
| &nbsp;&nbsp;Play death sound on pass-out | Advanced | on | - | Shows while **Pass out when upside down** is on. Play a sound when you pass out (crashes still use the main Death sound). Off = silent pass-outs. |
| &nbsp;&nbsp;&nbsp;&nbsp;Pass-out sound | Advanced | (same as Death sound) | - | Optional: pick a *different* sound file just for passing out (e.g. `faint.ogg`, from the same sounds folder as the Death sound). |
| &nbsp;&nbsp;&nbsp;&nbsp;Pass-out volume | Advanced | 1.00 | 0 - 3 | How loud the pass-out sound plays (1.0 = normal), times your Master volume. Separate from the Death sound's volume. |
| &nbsp;&nbsp;&nbsp;&nbsp;Fade in pass-out sound / Pass-out fade-in length | Advanced | off / 1.0 s | 0.1 - 10 | Start the pass-out sound silent and bring it up over this time. |
| &nbsp;&nbsp;&nbsp;&nbsp;Fade out pass-out sound / Pass-out fade-out length | Advanced | on / 1.0 s | 0.1 - 10 | Ease the pass-out sound out over this time at its end (never more than its last half). |
| &nbsp;&nbsp;Play death sound on drowning | Advanced | on | - | Shows while **Drowning blackout** is on. Play a sound when you drown. Off = silent drowning. |
| &nbsp;&nbsp;&nbsp;&nbsp;Drowning sound | Advanced | (same as Death sound) | - | Optional: pick a *different* sound file for drowning (e.g. `gasp.ogg`, from the same sounds folder as the Death sound). It's separate from the pass-out sound, so it works with passing out off. |
| &nbsp;&nbsp;&nbsp;&nbsp;Drowning volume | Advanced | 1.00 | 0 - 3 | How loud the drowning sound plays (1.0 = normal), times your Master volume. Separate from the crash and pass-out volumes. |
| &nbsp;&nbsp;&nbsp;&nbsp;Fade in drowning sound / Drowning fade-in length | Advanced | off / 1.0 s | 0.1 - 10 | Start the drowning sound silent and bring it up over this time. |
| &nbsp;&nbsp;&nbsp;&nbsp;Fade out drowning sound / Drowning fade-out length | Advanced | on / 1.0 s | 0.1 - 10 | Ease the drowning sound out over this time at its end (never more than its last half). |

**While drowning** (Advanced view, while **Drowning blackout** is on)

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Cut game sound while drowning | Advanced | on | - | Mutes the game audio while you're drowning. A death sound still plays over it. Off = you keep hearing the game. |
| &nbsp;&nbsp;Drowning audio fade-out | Advanced | 3.0 s | 0 - 5 | How long the game audio takes to fade away as you drown. The default matches the Drowning fade, so the sound goes with the screen. 0 = cuts at once. |
| &nbsp;&nbsp;Drowning audio fade-in | Advanced | 0.8 s | 0 - 5 | How long the game audio takes to swell back when the car gets out of the water. 0 = snaps back at once. Greyed out with **Muffled hearing on recovery** on: the sound then comes back over its **Hearing returns over** time. |

The **Test sound** button plays the Death sound; in the Advanced view the pass-out and drowning sounds have their own, and **Muffled hearing on recovery** has **Test muffled hearing**.

**Adding your own death sound:** hit the **Open sounds folder** button next to the Death sound - it opens `.../BeamNG.drive/current/settings/DeathScreen/` for you. Drop your file in (`.ogg`, `.wav`, `.mp3` or `.flac`; `.ogg` is the safest), then pick it from the **Sound** list - the list refreshes every time you open it, no restart needed. It plays through the game's UI, like the heartbeat, with its own **Volume** and fades, following your **Master** volume, and "Cut game sound" never silences it - you can cut all game audio and hear only your sting. It plays on Windows' default sound device: to hear it on the device picked in the game's audio options, tick **Play on the game's intercom** (then its loudness is your **Intercom - Pacenotes** volume under **Options > Audio**, and the volume and fades don't apply). If a file can't play through the game's UI, it plays on the intercom by itself, and `beamng.log` says why. The file must live in that folder (arbitrary paths like `C:\Music\...` won't load).

### Heartbeat and tinnitus (off by default)

Two effects for coming to after a blackout, with no sound files to add. The heartbeat and the ringing are made by the game's UI itself: **Cut game sound** never silences them, and they follow your **Master** volume under **Options > Audio** (Master at 0 = silent).

> **Note:** the heartbeat and ringing play on Windows' default sound device, not the one picked in the game's audio options. To hear them on another device (a headset, say), make it Windows' default.

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Heartbeat on recovery | Simple | off | - | As you come to after any blackout (a crash, passing out or drowning), you hear your heart pounding and slowing down. |
| &nbsp;&nbsp;Heartbeat volume | Simple | 0.60 | 0 - 1.0 | How loud it is (times your Master volume). |
| &nbsp;&nbsp;Heartbeat length | Advanced | 6.0 s | 1 - 20 | How long you hear it. It fades out towards the end. |
| &nbsp;&nbsp;Heart rate at first | Advanced | 140 bpm | 40 - 200 | How fast it beats as you come to. |
| &nbsp;&nbsp;Heart rate at the end | Advanced | 70 bpm | 40 - 200 | How fast it beats by the end. The same as at first = a steady beat. |
| &nbsp;&nbsp;Pulse the screen edges | Advanced | on | - | The screen edges pulse with each beat. Off = sound only. |
| &nbsp;&nbsp;&nbsp;&nbsp;Pulse color / Pulse strength | Advanced | dark red / 0.50 | 0.05 - 1.0 | The pulse's color (with a Reset) and how strongly it pulses. |
| Tinnitus after a crash | Simple | off | - | A short, quiet ringing in your ears after a crash (not after passing out or drowning). |
| &nbsp;&nbsp;Tinnitus volume | Simple | 0.40 | 0 - 1.0 | How loud it rings (times your Master volume). Capped so it can't hurt your ears: at 1.00 it's a tenth of full loudness. With **Cut game sound** off it rings 2.5 times louder (up to a quarter), so you hear it over the game sound. |
| &nbsp;&nbsp;Tinnitus length | Advanced | 3.0 s | 0.5 - 15 | How long it rings. It fades out over most of that time. |
| &nbsp;&nbsp;Tinnitus pitch | Advanced | 3500 Hz | 1000 - 8000 | How high it rings. Lower it if it's unpleasant. |
| &nbsp;&nbsp;When it rings | Advanced | At the crash | - | **At the crash**: it starts with the crash and rings while the screen is black. **As you come to**: it starts as the black lifts, so you hear it as the game sound comes back, as loud as with **Cut game sound** off. **Both**: at the crash and again as you come to. **As you come to** and **Both** need **Muffled hearing on recovery** (under **Sound**): without it they're greyed out and it rings at the crash. |

In the Advanced view each has a **Test** button once ticked, and **Test death screen** plays them too.

### Damage flash (any crash)

Separate from the death screen: an FPS-style damage indicator. *Any* crash flashes a colored vignette at the screen edges that fades away on its own - the harder the hit, the stronger it flashes. It works even with the blackout disabled.

| Setting | View | Default | Range | What it does |
| --- | --- | --- | --- | --- |
| Enable damage flash | Simple | on | - | Turns it on. |
| &nbsp;&nbsp;Flash color | Advanced | red | - | Edge color (with a Reset). |
| &nbsp;&nbsp;Max strength | Advanced | 0.70 | 0.1 - 1.0 | How opaque it gets on the hardest hit. |
| &nbsp;&nbsp;Coverage | Advanced | 0.70 | 0 - 1.0 | How far it reaches in from the edges - 0 = a thin rim, 1 = closes in toward the centre. |
| &nbsp;&nbsp;Softness | Advanced | 0.60 | 0 - 1.0 | How gradual the edge fade is. High = no visible line where it starts (smoothstep, edgeless). |
| &nbsp;&nbsp;Full at damage | Advanced | 40000 | 1000 - 300000 | Crash force that flashes it to full strength. |
| &nbsp;&nbsp;Fade time | Advanced | 1.5 s | 0.2 - 5.0 | How long the flash takes to fade away. |

**"Knocked out" look:** set **Coverage** and **Max strength** both to 1.0 with a black **Flash color** - hard crashes then close all the way to solid black, while light ones stay a partial rim.

## How it works

BeamNG reports every vehicle's cumulative crash damage (dissipated energy) to the game engine each frame. The mod watches **your** vehicle and sums the *new* damage it takes inside a short rolling window (~0.8 s). A gentle bump adds almost nothing; a real crash dumps a huge amount of energy in a fraction of a second. When that windowed damage crosses **Crash severity** (and you're above **Min speed**, and - with **Needs a sudden stop** on - the car lost at least **Sudden stop** km/h within 0.15 s around that crash), the blackout fires.

Because it keys off damage and how suddenly you stop rather than plain speed, it triggers on genuine wrecks and ignores brushing a wall at speed. The blackout is a full-screen overlay drawn over the game's UI (so it covers the HUD too), with `pointer-events: none` so the game keeps running underneath - your car keeps tumbling for the replay.

Settings are saved to `settings/DeathScreen/settings.json` in your BeamNG userfolder and persist across restarts.

## Tips

- If it fires too easily, set **Crash sensitivity** to Low; if it never fires on the crashes you care about, set it to High. To fine-tune, use **Crash severity** and **Sudden stop** in the Advanced view, with the live readout to pick values.
- Crashing again while the screen is still black is ignored until the current blackout finishes (plus a short cooldown so a tumbling wreck can't strobe the screen).
- **Resetting or recovering your vehicle** while the death screen is up ends it: the black lifts over a second as the audio fades back (untick **Smooth lift on reset** to clear it at once), slow-mo ends, the sting, heartbeat and ringing stop, muffled hearing ends as the audio comes back, your controls work straight away, and the window reopens if it was hidden.
- Playing online? **Respawn protection** stops a car that rear-ends you right after you reset from killing you again. Raise it if people keep piling in.

## Files

```
lua/ge/extensions/
  DeathScreen.lua                       # detection + blackout + settings UI
  core/input/actions/DeathScreen.json   # keybinds
scripts/DeathScreen/modScript.lua       # bootstrap (loads the extension, registers keybinds)
```

BeamNG loads `lua/` and `scripts/` from the root of the mod zip, so the repo is laid out the same way - just zip those two folders.

## License

- **1.0.6 and later:** the Death Screen license in [LICENSE](LICENSE).
- **1.0.5 and earlier:** the MIT License they were released under.

The only official downloads:

- BeamNG.drive repository: https://www.beamng.com/resources/death-screen.38590/
- GitHub: https://github.com/vladmaksimenko-0/Death-Screen

Reuploading the mod to other sites isn't allowed. If you host a multiplayer server, you can run an unmodified copy of it there, or of a mod based on it that's published on the BeamNG.drive repository. [LICENSE](LICENSE) lists everything that is and isn't allowed.
