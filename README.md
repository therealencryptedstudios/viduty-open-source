<p align="center">
  <img src=".github/viduty-header.svg" alt="viDuty" width="100%">
</p>

<p align="center">
  <b>Play GTA VI as a police officer.</b><br>
  Go on duty, stop and question people, write tickets, pull cars over and book suspects at the station.<br>
  Everything happens through the game's own prompts, menus and notices.
</p>

<p align="center">
  <img alt="GTA VI 1.0.2.1" src="https://img.shields.io/badge/GTA%20VI-1.0.2.1-EC3A9F?style=flat-square">
  <img alt="Built for VISE" src="https://img.shields.io/badge/built%20for-VISE-2b3240?style=flat-square">
  <img alt="Luau" src="https://img.shields.io/badge/Luau-scripts-2b3240?style=flat-square">
  <img alt="Status: work in progress" src="https://img.shields.io/badge/status-work%20in%20progress-2b3240?style=flat-square">
  <img alt="Developer release 0.1.0-dev.1 (WIP)" src="https://img.shields.io/badge/developer%20release-0.1.0--dev.1%20%28WIP%29-EC3A9F?style=flat-square">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-2b3240?style=flat-square">
</p>

---

viDuty is a police mod for GTA VI, written as Luau scripts for
[VISE](https://github.com/letilav0/VISE). It doesn't draw anything over
the game. The Order and Interact prompts, the talk list, the notices and
the lines that tell you what to press are all the game's own interface.

> [!NOTE]
> **Work in progress.** viDuty's first developer release, **0.1.0-dev.1**,
> is for the viDuty team only. Nothing in it is finished, it has bugs, and a
> lot will change. What each update changed is in the
> [changelog](CHANGELOG.md).

> [!WARNING]
> Not played through in the game yet: the **Bodycam** look and the
> **police computer** (F7). Expect bugs there, and anywhere else.

## Install

You need GTA VI **1.0.2.1** on PC and **[VISE](https://github.com/letilav0/VISE)**.

### With the installer (developer release, work in progress)

1. Download `viDuty-Installer-0.1.0-dev.1-WIP.exe` from this repository's
   **Releases** page (the newest pre-release).
2. Close the game and run it. Windows may warn that the app isn't signed:
   choose **More info**, then **Run anyway**.
3. Pick your game folder, answer the setup questions (how busy shifts are,
   how viDuty looks on screen, and so on) and press **Install**.
4. Start the game, load your save and press **F8**.

If the game has no VISE yet, the installer puts in official VISE's latest
release (**v0.4.0**) and sets its tick rate to 240, the most VISE takes, so
viDuty's screens don't flicker. A game that already has VISE keeps its own.
VISE v0.4.0 lacks two VISE fixes viDuty uses: the backup menu's vehicle
pictures may not show (fixed in VISE's `main`), and in long sessions the
screens can flicker when viDuty nears VISE's memory limit (a fix is waiting
in VISE's pull requests). Building VISE from `main` gets you the first.
Backup officers only carry guns with a VISE that has `VISE::_GIVE_ITEM_TO_PED`
(also waiting in VISE's pull requests); without it they fight with their fists.

The installer can also update, repair and remove viDuty: run it again.

### By hand

1. Build VISE from source from its `main` branch and install it into your
   game folder by following its README. A release build works too, but
   building from source gets you VISE's latest fixes.
2. Copy everything in this repo's `scripts` folder into the `scripts` folder
   VISE loads Luau scripts from, keeping `lib\viduty` as it is:

   ```
   scripts\
   ├── viduty.luau          the one script VISE loads
   └── lib\
       └── viduty\          the parts and modules it loads
           ├── duty.luau
           ├── talk.luau
           ├── …
           └── util.luau
   ```

3. Start the game, load your save and press **F8**.

> [!IMPORTANT]
> viDuty needs VISE **v0.4.0** or newer, or VISE built from `main`. Two of
> its parts are bigger than older versions load, so on v0.3.2 there are no
> traffic stops and no going on duty.

To update, close the game and copy the new files over the old ones. VISE
reloads a script only when its own file changes, and most updates only change
files in `lib\viduty`.

Coming from the version with six `police_*.luau` scripts? Delete those and
`lib\viduty_*.luau` first, or the mod runs twice. Its saved values (duty,
career totals) don't carry over.

## Features

### Going on duty

Press **F8** and the police treat you as one of their own. You can't get a
wanted level, and officers near you stay calm.

- **Your agency:** the police force of the place where you go on duty: the
  Vice City, Vice Beach, Hamlet or Key Lento police, a county sheriff and so
  on, 13 in all. Dispatch greets you by its name.
- **Uniform:** you're dressed in that agency's uniform and keep your own face.
  The mod checks the uniform really went on, puts it back if your clothes
  change (a restart, a wardrobe), and gives your own clothes back off duty.
- **Patrol car:** a real police car of that agency, with its lights and
  livery, is parked on the nearest road with its engine running. It's yours,
  so there's no hotwiring.
- **At a police station:** go on or off duty at the door with the game's
  Interact button.
- **Shift report:** going off duty gives your own clothes back and shows what
  you did that shift. Your career totals are kept between sessions.

  | In the report | What it counts |
  |---|---|
  | Stops | People you ordered to stop |
  | Tickets | Tickets you gave out |
  | Arrests | People you cuffed |
  | Bookings | Suspects you handed over at a station |
  | Calls | Dispatch calls you answered |

### Stopping and questioning people

Lock on to someone and press **Order**. They stop and put their hands up, and
an **Interact** prompt appears above them that opens the talk list.

| Option | What happens |
|---|---|
| Ask for ID | Their name and date of birth, and a warrant check. About 1 in 6 people are wanted |
| Frisk | What they're carrying. Anything illegal becomes a charge |
| Ask where they're going | Their answer |
| Let them go | They walk off |
| Arrest | They're handcuffed |
| Give a ticket | Jaywalking $50, Littering $75, Disorderly conduct $150 or Trespassing $250 |

### Arrests and booking

- **Arrest:** a cuffing animation plays, and the suspect stands still until you move them.
- **Escort:** you hold them by the arm and they walk at your side. **Let go** releases them.
- **Into the car:** get into a car while holding them and they sit in the back.
  A car with no back seat is refused.
- **Booking:** with a suspect in the back, your GPS routes to the nearest of
  three police stations. Stop within 40 m and they're booked: taken out of the
  car and sent to the state prison.
- **Uncuff** takes the cuffs off but keeps them stopped. **Let them go** frees them.

### Dispatch

Every 5 to 8 minutes on duty, Dispatch offers you a call. None come while
you're busy with a stop, a prisoner or a chase.

- **Take it or leave it:** accept or decline it on the radio menu, or with
  **F11** (tap to accept, hold to decline). Leave it 30 seconds and another
  unit takes it, with no penalty.
- **On the map:** an accepted call gets a marker, a search circle and a GPS
  route.
- **A scene, already happening:** the people are there and acting when you
  arrive: a robbery, a domestic, a shoplifter, a street fight, a hit and run,
  a DUI crash, a car break-in, a stolen car, a wanted person and more, each
  with its own variations. Talk to everyone on the talk list, find the clues,
  then warn, ticket, arrest or let them go.
- **Code 4:** close the call on the radio and get a short summary of how it
  went. A suspect who got away goes out as a lookout to all units.
- **Store robberies:** at the 24/7 in Key Lento and other stores across the
  map where the call has been tested in the game. The setting
  `robbery_more_stores = false` keeps them to Key Lento.

### Police scenarios

Go on duty and choose **Dispatch → More → Request a scenario**. The picker
lists every enabled callout and its variants, including Fleeca heists,
narcotics raids, firearms raids, stolen cargo, hostage incidents, and armed
standoffs. It also lists burglary, bank alarm, and missing-person cases.
Dispatch can offer these during a regular shift.

Set **Status: Busy** to pause automatic offers, or choose **Request a call**
to ask Dispatch for an assignment. Find **Duty equipment**, **Controls**,
**Radio transcript**, and **Verify last ID** under **More**. **Specialist
units** includes the fire engine and the major response to an active raid.

Fleeca incidents include hostage negotiation, marked cash, and follow-up
lookouts for escaped suspects. Dye evidence expires after seven in-game
days. The breakable Downtown pane needs the separate Scorpion map assets.
The standard viDuty install does not include those assets.

Set `police_scenarios = false` in `scripts/lib/viduty/settings.luau` to turn
these assignments off.

### Suspects who resist

Not everyone stops when ordered.

- **Runners:** chase them down and press Order within 8 m to put them on the
  ground. Then you can arrest them there.
- **Fighters:** subdue them, then order them down. They give up once they're hurt.
- Some suspects carry a weapon and will draw it.

### Traffic stops

In a police car with your lights on, the car ahead of you gets a yellow
marker on the map. Tap **D-pad down** (**T** on a keyboard) and it pulls
over: it slows down, moves off the road to the right and stops. Lights alone
don't stop anyone, so you can drive Code 3 past traffic. Tap again and it
stops at once where it is. Turning your lights off while it's still moving
lets it go. Not happy with the spot? Once it has stopped, tap **D-pad down**
while you're still in your car and it follows your lead: move over and it
moves over, slow down and it slows down. Stop, tap again or get out, and it
stops there. Once it has stopped, walk up to the driver's window and press
**Interact**.

| Option | What happens |
|---|---|
| Check licence | Valid, expired or suspended. A suspended licence adds a charge |
| Run the plate | Who the car is registered to, and whether it's reported stolen |
| Order out of the car | They get out and put their hands up |
| Give a ticket | Speeding $150, Running a red light $200, Phone at the wheel $100 or Careless driving $250 |
| Let them drive off | The stop ends and they drive away |
| Breath test | You hold out the breathalyser, they blow, and the reading comes up against the 0.08 limit. Over it is a DUI charge |
| Search the car | You ask first, and they can say no. With cause (something found on them, a stolen car, a failed breath test) you search anyway |

A ticket doesn't end the stop. The driver stays in the car until you let them
drive off.

Drivers have a mood, and some have been drinking. To search a car, the
driver gets out and waits by your patrol car; you go round the car door by
door (front seats, glovebox, back seats, boot), and what you find becomes a
charge.

**High-risk stops:** a car reported stolen, or a driver who gave up after a
chase, is stopped from a distance. Stay back by your car and give loudspeaker
commands one at a time with a tap of **D-pad down** (**T**): engine off, keys out,
step out, hands up, walk back, kneel. The line at the bottom right names the
next one. Then walk up and cuff them. Walking up early is a risk.

### Pursuits

About 1 stop in 10 runs: a stolen car, a wanted driver or a suspended licence.
Some never stop for your lights; others drive off when you walk up.

- **Getaway driving:** runners drive fast, weave round traffic and run red
  lights. The line at the bottom right reads *Chase: 120 m, heading north*,
  and the dispatcher calls out where they're heading. A patrol unit is sent
  to join.
- **How it ends:** box them in and they're caught. Wreck the car and they
  stay in or get out and run, which makes it a foot chase (press Order when
  you're close). Some give up and pull over. A caught driver is charged with
  evading police.
- **Losing them:** fall far enough behind and a search area goes on your
  map. Find the car in it and the chase is back on; otherwise they get away
  and every unit gets the description.

### Radio

Your character and a dispatcher talk over the radio as you work. Your
character speaks in the game's own police voice: telling a driver to pull
over, calling in a pursuit or a foot chase, a suspect in custody. The
dispatcher answers:

- **Four dispatchers**, two men and two women, one for each shift. Each has
  two to five wordings for every line, so you don't hear the same sentence
  every time.
- **Traffic stops:** the dispatcher reads back the car's make and model and
  the plate, letter by letter. Run the plate and it comes back clean or
  stolen.
- **Everything else** gets a line that fits what happened: going on and off
  duty, a licence check, a pursuit and how it's going, a foot chase, an
  arrest, a booking, a ticket, a new call.

The dispatcher's clips are in `lib\viduty\radio`.

### Partner officer

On duty, open **F5 → More → Partner → Request partner** while stopped
outside near a road. One officer joins you on foot. Leave the front
passenger seat free and wait for them to get in before driving away.
The officer walks around the car to the front passenger door. If the seat
is taken or the door is blocked, they wait and try again automatically.
The rear seats stay free for prisoners.

Your partner follows you, watches the person you're dealing with and goes
after runners on foot. You still handle the conversation, cuffs and booking.
The partner can report traffic stops and arrivals when the radio is quiet.
Dispatch takes priority. If the channel stays busy or the stop ends, the
partner drops the update.

- **Wait here** keeps the officer in place until you call them back.
- **Follow me** resumes normal patrol.
- **Return to vehicle** sends them to your nearby car to wait for you.
- **Dismiss partner** ends the assignment. Recalling backup doesn't.

You start solo each shift. Set `partner_radio` to `false` to silence the
partner's radio updates or `partner_enabled` to `false` to hide the menu.

### Backup

On duty, press **F5** or double-tap **D-pad down** to open the Dispatch panel
on the left of the screen. (A single tap of D-pad down does what fits the
moment instead: pull over the car ahead, control the stop, or take an offered
call. Holding D-pad down is left to the game's own menu. On duty, the game's
D-pad down taps, like the minimap zoom, are switched off; off duty the button
is the game's again.) It doesn't stop you: drive, run or aim while it's
up. **D-pad up** and **down** move, **right** chooses, and **left** goes
back or closes it (the arrow keys do the same). It closes by itself after
20 seconds untouched. On it:

- **Patrol unit**: a patrol car with two officers, up to three at once.
- **Tactical team**: the armoured SWAT truck with four tactical officers.
- **Prisoner transport**: an officer takes someone you cuffed and drives
  them off. It counts as a booking. A patrol unit already on scene can take
  your prisoner in its own car.
- **Ambulance**: medics for someone hurt near you, or for you.
- **Response**: Code 3 (lights and siren) or Code 2 (quiet).
- **Units on call**: each unit with its status; choose one to send it back.
- **Accept call** and **Decline call** when Dispatch is offering one, and
  **Police computer** and **Go off duty**.

Units come from the agency of the area you're in, in its own cars. They
arrive within seconds with lights and siren, and their officers cover the
person you stopped, chase and take down runners, fight back and stay with
you when you move on. Every unit has a call sign, and the dispatcher calls
it out on its way, on scene and clear.

### Police computer

Press **F7** by or in your patrol car (or choose it on the radio menu). It's
drawn in the game's own menu look and works with a controller: **LB**/**RB**
change tabs, the **D-pad** moves, **A** chooses and **B** goes back.

- **Call:** the call you're on and its details.
- **People:** everyone whose ID you checked, with warrants and charges.
- **Records:** your stops, tickets, arrests and bookings.
- **Vehicles:** run the plate of the car ahead of you and Dispatch reads it
  back. Choose a lookout (BOLO) to put where it was last seen on your map,
  with a route.

While it's open, the game's controls are locked, so you can't shoot or drive
off. It won't open above walking pace.

### The living world

On duty the city goes on around you. With no prompt or notice, crimes happen
where you can see them: a mugging, a street fight, a purse snatch, a car
theft, a reckless driver who hits something and keeps going. Drive past and
they play out. Step in and they're yours: the suspect runs, gives up or
fights, and the victim waits to tell you what happened.

Other police cars pass on their own calls with lights and siren, and units
and Dispatch talk on the radio, never over a line meant for you. A crime you
ignored can come back as a call to all units. Every part of it can be turned
off or tuned in the settings.

### The map

An accepted call shows on the map with a marker, a search circle and a GPS
route. Your patrol car has its own blip that follows it, and so do a
suspect, your backup units, the ambulance, the people at a scene and the
police stations. Everything viDuty puts on the map is named *viDuty: ...*
and goes when the call ends or you go off duty.

## Add-ons

Add-ons are separate scripts in the `addons` folder. viDuty works without
them, and they work without viDuty.

- **[Bodycam](addons/bodycam/README.md)** puts the game's picture through a
  body camera on foot and a dash camera in a vehicle. Press **F3** to switch
  it on. It is not viDuty's *Bodycam look*, which only restyles viDuty's
  menus.

## Controls

The prompts show the buttons for whichever you're using, controller or
keyboard and mouse.

| To | Do this |
|---|---|
| Go on or off duty | Press **F8**. On a controller, double-tap **D-pad down** for the duty list (off duty), or choose **Go off duty** in the Dispatch panel. Or use a police station's door |
| Stop someone | Lock on to them and press the button the prompt labels **Order** |
| Talk to someone you stopped | Press **Interact** (Y / Triangle) |
| Move in the talk list | Up and down, accept to choose, back to close it. While it's open, those buttons do nothing else in the game |
| Close a hint box | Accept (A / Cross), or **Enter** |
| Let go of someone you're escorting | Press **Let go** (A / Cross) |
| Pull a car over | Lights on behind it, then tap **D-pad down** (**T**) |
| Stop it at once | Tap **D-pad down** (**T**) while it's pulling over |
| Move a stopped car | Tap **D-pad down** (**T**) in your car, then lead it; stop or tap again to stop it |
| Let it go before it stops | Turn your lights off |
| Give the next loudspeaker command on a high-risk stop | Tap **D-pad down** (**T**) |
| Open the Dispatch panel (the radio) | Double-tap **D-pad down**, or press **F5**. Then **D-pad up / down** to move, **right** to choose, **left** to go back |
| Accept or decline a call Dispatch offers | Tap **D-pad down** to accept, or double-tap it and choose **Decline call**. On a keyboard, tap **F11** to accept, hold it to decline |
| Open the police computer | **F7** by or in your patrol car |

## How it's built

VISE loads one script, `viduty.luau`. It loads ten parts from
`lib\viduty`, one for each part of the job, and gives each its own view of
VISE. Events go over the mod's own bus (`bus.luau`), so the parts hear each
other directly and other scripts can still listen in. Each part's saved
values sit under its name (`duty.on_duty`) in the one save file. If a part
fails to load, the error is logged and the rest still load.

| Part | What it does |
|---|---|
| `duty` | Duty on and off, Order, notices and the hint box, IDs and frisks |
| `interact` | The Interact and Let go prompts above people |
| `talk` | The talk list, the driver's options and tickets |
| `arrest` | Cuffs, escorting, seating suspects in the car and booking |
| `dispatch` | Dispatch calls and their scenes, the radio menu and backup, the shift report |
| `traffic` | Traffic stops, high-risk stops and pursuits |
| `records` | The record book of everything you do on duty |
| `computer` | The police computer |
| `map` | Blips, search areas and routes on the map |
| `world` | The living world: crimes you see, other units, radio chatter |

| Module | What it does |
|---|---|
| `bus` | Events between the parts, passed on to other scripts |
| `booking` | Police stations and booking |
| `clips` | Arrest animations |
| `hud` | Notices, the lines on what to press, and the hint box |
| `agencies` | The police agencies and the areas they cover |
| `agency` | Your agency's uniform, patrol car and greeting |
| `kit` | Dressing you in a uniform |
| `patrol` | The patrol car |
| `backup` | The radio menu |
| `units` | Backup units: their cars, crews and what they do |
| `calls` | The kinds of Dispatch call and their variations |
| `scene` | Setting up a call's scene and its people |
| `highrisk` | High-risk stops |
| `pursuit` | How a runner drives and how a chase ends |
| `people` | Who a person is: name, age, warrants, what they carry |
| `radio` | Your character's lines and the dispatcher |
| `radio_lines` | The dispatcher's clips and how long each plays |
| `radio_cars` | The car names the dispatcher reads out |
| `resist` | Suspects who run or fight |
| `util` | Small shared helpers |

## Known issues

- If you reload the scripts or restart the game while in uniform, going off
  duty can leave the duty belt and radio on. Change at a wardrobe to fix it.
- Key Lento and Ambrosia have no patrol officer in the game, only station and
  boat officers. Your uniform there is built from two officers' clothes and
  comes with a cap, and their police cars are black, not white like the
  game's own.
- Backup officers may arrive without guns. The game gives the mod no safe way
  to arm them yet, so unarmed officers stay close to the person instead.
- The pause map's list has no viDuty category; viDuty's blips are named
  *viDuty: ...* instead.

## Credits

- [VISE](https://github.com/letilav0/VISE) by letilav0, the script extender
  viDuty runs on
- [Piper](https://github.com/OHF-Voice/piper1-gpl), which made the
  dispatcher's clips from its `joe`, `norman`, `kristin` and `ljspeech`
  voices (CC0 and public-domain recordings)

## License

Copyright (C) 2026 keiranross. viDuty is free software under the
[GNU General Public License v3.0](LICENSE): you can use, change and share it,
and anything you share that's built on it has to be under the GPL too, with
its source.
