# Bodycam

Play the game through a police body camera on foot, and through a dash camera
when you're in a vehicle. Press **F3** to switch it on and off. It is off
when the game starts.

The cameras are made by **Nest Safety Systems** (Neighbourhood Electronic
Snitching Technology), the game world's own surveillance company: a WREN 2
on your chest and a KESTREL on the dashboard.

Bodycam is an add-on: a separate script that works with or without viDuty.
viDuty doesn't need it, and it doesn't need viDuty. (It is not the same as
viDuty's own *Bodycam look*, which only restyles viDuty's menus.)

## What you get

**On foot: the body camera.**

- A wide camera worn on your chest, tilted a little, that moves with your
  steps and breath.
- It turns with your body. With no gun out your body turns quickly to where
  you look and the camera turns with it. With a gun out it follows your aim,
  rises a little so your arms sit low in the picture, and lines up with your
  sights.
- It keeps clear of your own body: it steps out of a shoulder or your head
  behind it, and nothing nearer than `near` is drawn.
- The look of a small camera sensor: a fisheye bend, colour fringes at the
  edges, washed-out colour, hard contrast, glare, grain and a thin haze.
- A stamp: black lens corners with a pale blue edge, the date and time, the
  camera's name and the yellow Nest logo, top right.

**In a vehicle: the dash camera.**

- Once you're seated, the picture cuts to a camera fixed in the middle of the
  vehicle, just above eye level behind the windscreen. It faces where the
  vehicle faces and tilts with it, with a small shake that grows with speed.
- It has its own stamp: a blinking red REC light, your speed (mph or km/h)
  and the way you're heading (N, NE, …) top left, the time, the camera's
  name and the Nest logo top right, and dark edges instead of the round lens corners.
- While you get in or out you see the game's own view.

The weapon wheel needs the game's own view: the camera rests while you hold
its button.

**On duty: the camera itself on your chest.** A second script,
`nest_wear.luau`, puts a WREN 2 on the right of your chest while viDuty has
you on duty, so you can see it in third person and in mirrors. It stays on
your shirt however you stand, turn, lean or crouch. See
[The camera on your chest](#the-camera-on-your-chest).

## Install

1. Install VISE **v0.4.0** or newer, or VISE built from `main` (see viDuty's
   [README](../../README.md#install)). Bodycam needs its timecycle overrides
   and its pictures.
2. Copy `bodycam.luau` and the `bodycam` folder (with `atlas.png`,
   `dash.png` and `nest.png` in it) into the `scripts` folder VISE loads Luau scripts from:

   ```
   scripts\
   ├── bodycam.luau
   └── bodycam\
       ├── atlas.png
       ├── dash.png
       └── nest.png
   ```

3. Start the game, load your save and press **F3**.

To update, copy the new files over the old ones. VISE reloads the script
when `bodycam.luau` changes, and it comes back switched off.

For the camera on your chest, also copy `nest_wear.luau` into the same
`scripts` folder. It needs VISE **v0.5.2** or newer.

## Settings

Every setting is in the `SETTINGS` table at the top of `bodycam.luau`, each
with a note. Change a value and save the file. The main ones:

| Setting | What it does |
|---|---|
| `key` | The key that switches it on and off (`F3`) |
| `view` | `"chest"` for the cameras, `"game"` for the game's own view with only the look and stamp on top |
| `fov`, `height`, `forward`, `side` | How wide the body camera sees and where it sits on your chest |
| `fisheye`, `fisheye_edge`, `fringe`, `colour`, `contrast`, `glare`, `grain`, `haze` | The look of the lens and sensor |
| `dash` | `false` shows the game's own view in vehicles |
| `dash_forward`, `dash_up`, `dash_side` | Where the dash camera sits, measured from your seat. Lower `dash_forward` if it cuts into the windscreen; raise `dash_up` if you see the dashboard |
| `speed` | `"mph"`, `"kmh"` or `"none"` on the dash camera's stamp |
| `label`, `dash_label` | The names on the two stamps. The words NEST, WREN and KESTREL cost one sprite each, other words one a letter |

## The camera on your chest

`nest_wear.luau` spawns a camera and pins it to your chest bone (the top of
your spine) while you wear it. Its settings are at the top of the file:

| Setting | What it does |
|---|---|
| `wear` | `"duty"` (while viDuty has you on duty), `"always"` or `"never"` |
| `side`, `out`, `up` | Where it sits, in metres from your chest bone: to your right, out through your chest, up toward your neck. If it sinks into your shirt, raise `out` |
| `pitch`, `roll` | How far it leans, in degrees. The chest slopes back toward the collar, so its top leans in |
| `fit_key` | `F4` starts a fit by hand while you wear it: **Page Up / Page Down** move it out or in, **Home / End** lean it, **Insert / Delete** move it up or down, **Backspace** undoes the fit, and **F4** again keeps it |

The first time you wear it, it measures your chest while you stand still
for a moment, and keeps what it measured for later games. Standing still is
not still: the game's idle animation sways your chest, so the place is given
from the bone itself and not from your body.

**The WREN 2 model.** Without a model file you wear the game's own small
action camera. The WREN 2 is in `model` (`nest_wren2.obj`, plus two lighter
far models), drawn for this add-on, with no game files in it. To wear it,
build it into a stand-in for that action camera with VISE's `stream-prop`
tool (see `docs/custom-props.md` in VISE; it is not in an official VISE
release yet). The tool builds on the game's own action camera, which you
extract from your own copy of the game with OpenRAGE, as that guide shows.
From this folder:

```
py -I <VISE>\scripts\stream-prop\stream_prop.py --replace ^
    --obj model\nest_wren2.obj --lod-obj model\nest_wren2_lod1.obj model\nest_wren2_lod2.obj ^
    --donor-dr <donor>\Prop_Am_Camera_Action_01a.#dr --out <game>\mods\stream ^
    --palette black=4,1 slate=0,2 yellow=1,4 red=4,3 matte=0,3 satin=4,1 gloss=4,1 metal=0,1 ^
    --textured glass@1
```

That writes `mods\stream\prop_am_camera_action_01a.zdr`, which `vise-vfs.asi`
streams in place of the game's model. Every action camera in the game then
looks like a WREN 2. Restart the game after adding it.

## How it works

- The view is one of the game's script cameras. On foot it is fixed to a
  chest bone of your character; in a vehicle it is fixed to the vehicle. The
  game is put in its first-person view underneath, so your body faces where
  you look, and put back when the camera goes off.
- The look is timecycle values held with `VISE::_SET_TIMECYCLE_VAR_OVERRIDE`,
  the values the game's own CCTV and spy-camera lenses use. They are given
  back when you switch off.
- The stamp is drawn with the game's script sprites from the three pictures,
  at most 40 sprites a frame. The game's list is shared by every script, and
  viDuty uses most of it.

## Known limits

- Cutscenes and scoped weapons still show the camera (press **F3**).
- The dash camera looks straight ahead: when you reverse or aim from a
  vehicle, press **F3** for the game's view.
- The dash camera's place is set per seat and was set by eye in one police
  car. Another vehicle may need a different `dash_up` or `dash_forward`.
  Bikes, boats and aircraft are untested.
- While you walk the game turns your body, so strafing puts the camera on the
  side of your body.
- The camera on your chest was fitted on the player's police uniform. Other
  clothes may need a different `out` (or a fit with **F4**).

## The pictures

`bodycam/atlas.png`, `bodycam/dash.png` and `bodycam/nest.png` are drawn from
numbers by the scripts in `art`, using only Python's standard library. No game files and no
artwork from anywhere else are in them. From this folder:

```
py -I art/make_atlas.py
py -I art/make_dash.py
py -I art/make_nest.py
```

VISE keeps a loaded picture until the game restarts, so restart the game
after changing one.
