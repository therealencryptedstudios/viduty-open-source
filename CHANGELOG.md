# Changelog

What changed in each viDuty update, newest first.

Updates go by date, and each one is on the `main` branch. Developer
releases are marked with their version: they are for the viDuty team only
and are **work in progress**. To update, run the newest installer, or close
the game and copy the new `scripts` folder over the old one (see
[Install](README.md#install)).

viDuty needs VISE v0.4.0 or newer, or VISE built from `main`. Older
entries below mention "a VISE newer than v0.3.2": v0.4.0 is that version.

---

## Unreleased

- **Police Profile.** On duty, the game's Criminal Profile becomes your Police
  Profile: nine levels from Exemplary down to Rotten, each with its own face,
  and people treat you differently at each. Good police work raises it:
  bookings, tickets, reading rights, turning a bribe down. Bribes, pocketing
  what you find, letting wanted people go and force that wasn't needed lower
  it. Time on duty alone doesn't raise it. Jason and Lucia each have their
  own. The game's own profile faces, the pause menu's included, show your
  level's face once VISE can swap map pictures, which it can't yet; until
  then they stay the game's.
- **Partner officer.** Request a partner in Dispatch under More. They ride
  with you, assist on stops, follow runners on foot and check in on the radio.
- **New radar and plate reader** (by EncryptedStudios). A new look for the
  dash radar and plate reader, and a radar menu: press **F9**, or **L3 + R3**
  together, in your police car while stopped or slow. Turn it on and off,
  pick the front or rear antenna, lock a speed, hold a camera's plate, look
  back through your reads, keep your own hotlist of plates, and set units,
  brightness, size and sound. The radar shows cars coming the other way;
  switch **Direction** to **Same** for cars going your way. Practice modes
  (Manual and Demo) feed the dash made-up readings.

## 2026-12-12: open source again

- **viDuty is under the GPL-3.0 again.** You can use, change and share it;
  anything you share that's built on it has to be under the GPL too, with its
  source. See [LICENSE](LICENSE).

## Next update (not released yet)

### Added

- **Backup that fights.** Officers with you now react to what happens around
  you, not only to the one person you stopped: anyone who shoots near you, or
  attacks you, is fought by every officer on scene, shared out when there's
  more than one. Guns against a gun, fists against fists. Someone who stops is
  held at gunpoint, not shot. With nobody to deal with, the first unit's
  officers stay by you, and draw when you do.
- **Police weapons for backup.** Officers carry the game's own police
  loadouts: a pistol for patrol, a shotgun for the SUV's passenger, carbines
  for the tactical team.
- **Backup joins a pursuit.** When a car runs, every unit goes for that car
  itself, lights and siren on, and a crew that was out gets back in at once.
  Where the car stops, the units stop and put their guns on the driver; if the
  driver runs, they run them down; if the car moves off, they're back in.
- **Bodycam add-on.** A separate script in `addons/bodycam`: play through a
  body camera on your chest on foot, and through a dash camera when you're in
  a vehicle, each with the look and the on-screen stamp of a real camera,
  made by the game world's Nest Safety Systems.
  Press **F3** to switch it on. It works with or without viDuty; it is not
  viDuty's Bodycam look. See its [README](addons/bodycam/README.md).
- **The body camera on your chest.** The Bodycam add-on's second script,
  `nest_wear.luau`, puts the camera itself on the right of your chest while
  you're on duty, and keeps it on your shirt however you stand, turn or lean.
  **F4** fits it by hand. It is the game's small action camera, or the Nest
  WREN 2 if you build its model (in `addons/bodycam/model`) as the add-on's
  README shows. Needs VISE v0.5.2 or newer.
- **People treat you as an officer.** On duty, ordinary people no longer
  report you for carrying a gun or pick fights with you for no reason. A drawn
  weapon is ignored until you fire it or a fight starts. Turn it off in the
  settings with "People treat you as an officer".
- **NPCs with a personality.** People now talk in one of four styles (steady,
  jumpy, mouthy or easy), so they stop all saying the same thing. A voice uses
  its style's lines as the recordings land; until then the plain line plays.

**Encrypted added**

- **Duty equipment.** Choose a patrol vehicle, police uniform, or gear from Dispatch → More.

- **Fire response.** Request an engine from Specialist units. Its crew checks for fires around the request location and reports the result after suppression.
- **ID verification.** A presented card can carry a false name or date of birth. Verify it through Dispatch before the card is used to look up an officer’s subject record.
- **Dispatch availability and call requests.** Set yourself Busy to pause automatic offers, or choose Request a call to ask for the next eligible assignment.
- **Radio transcript.** Dispatch keeps the latest 24 written transmissions for the shift. Select a message in Dispatch → More → Radio transcript to read it in full.

- **Scenario picker.** Open **Dispatch → More → Request a scenario** to choose any enabled callout and its variant. Bank robbery BOLO sightings become available after a witness reports a fugitive.
- **Control profiles.** Switch between Auto, Xbox, PlayStation, and Keyboard / Mouse from the duty menu or **Dispatch → More → Controls**. The choice is saved.
- **Fleeca heists.** The Downtown and Ocean Beach South calls use mapped bank layouts with marked hostages and suspects. The robbers can break a loaded safe and open a loaded vault door. A rooftop sniper can appear when roof collision and the sniper loadout are available.
- **Marked cash and fugitives.** A dye pack can burst after the runner gets 35 m from the pickup point. A jammer prevents the burst. The stock clothing stain carries over to follow-up sightings and expires seven in-game days after the burst.

- **Major incidents.** Bank heists, hostage calls and an armed standoff add negotiations, staged releases, individual evacuation and a hostage tally in the Code 4 report.

- **Large raids.** Five drug, illegal firearms and stolen cargo scenarios include sites with up to 50 people, several suspect reactions and two linked evidence objectives. Dispatch can send a staggered eight-vehicle response with patrol cars, SUVs, sedans and armoured tactical teams.

- **Investigation callouts.** Burglary, bank alarms and missing-person reports each have two variants. Witness interviews and evidence prompts build the case in the police computer. Each call type can be switched on or off.

- **Call leads and outcomes.** Interviews can reveal mapped evidence leads. Missed required evidence affects the Code 4 grade, and finding the duress note can cause the bank suspect to run. The suspicious-vehicle and robbery scenes also have evidence that follows an interview or a check on the victim.

- **Pursuit intercept and backup.** Dispatch can send a nearby unit ahead of a fleeing car. Traffic and unmarked units are available in the More menu.


### Changed

**Encrypted changed**

- **Classic Dispatch.** Keep the displayed highlight and the selected row in sync when moving past disabled entries.

- **Scorpion Luau memory limit.** The bundled profile sets a **64 MiB per-script VM heap** through `[luau] max_vm_bytes = 67108864`. VISE's separate source size, script count, event subscription, and execution-time limits still apply.
- **Script count and file size.** The Scorpion profile defaults to **8 enabled scripts** and **256 KiB (262,144 bytes) per Luau script or module**. VISE supports **1–64 scripts** and **4 KiB–1 MiB (4,096–1,048,576 bytes)** per file through `max_scripts` and `max_source_bytes`. Use VISE's `scripts limits --raise` option to set both to their supported maximums.
- **Dispatch menus.** Specialist units, the police computer, and duty controls are available under **More**. Scenario lists are paged so they fit the game's Classic menu.

- **Traffic stops start when you say so.** Lights on no longer pulls over
  the car ahead by itself: the car ahead gets a yellow marker on the map,
  and a tap of **D-pad down** (**T** on a keyboard) pulls it over. Drive
  Code 3 without stopping traffic.
- **New buttons with fewer clashes.** On duty, a tap of D-pad down does
  what fits the moment (pull over, stop the car now, have it follow you,
  the next loudspeaker command, take an offered call), and a double-tap
  opens the Dispatch panel. Off duty, a double-tap opens the duty list.
  Holding D-pad down is left to the game's own menu, and D-pad up stays the
  phone. On duty the game's D-pad down taps (the minimap zoom) are off.
- **Keyboard:** **T** replaces **F9** and **F10** (the game's runner uses
  those for its own panels). Turning your lights off lets a car go, so
  there's no let-go key any more. **Enter** closes a hint box instead of
  **Backspace** (Backspace is also reload).
- While the talk list is open, its buttons only work the list: no phone,
  sprint, reload or punch by accident.
- The settings file has one **traffic_key** (default `T`) in place of the
  four traffic keys that did nothing.
- **Patrol radar.** The pull-over prompt shows the target's speed. The plate
  check and the vehicle's history show the speed recorded when the stop began.
  Settings control the readout and switch between mph and km/h.

### Fixed

**letilav0 fixed**

- **Men sound like men again.** Most male voices had been sorted as female,
  so most men you stopped spoke with a woman's voice, and some calls had no
  male voices at all. The voices are sorted again (283 male, 421 female),
  every call has voices of both sexes, and people use the voices with full
  conversations where they can. The game's own lines for a person now come
  in the same voice as viDuty's.

**MrTroxyOfficial fixed**

- **Tickets, arrests and bookings are saved straight away.** Closing the game
  on duty could lose a ticket from the person's record and the court docket,
  or bring back a warrant that was already served. Other changes to the
  records still save once a minute.
- **A record book that can't be read is no longer written over.** If the
  saved records can't be read, the computer still works from what it could
  read, but nothing is saved over them that session, and a line at the bottom
  of the screen tells you. A single damaged entry is just left out, and
  everything else saves as usual.
- **Other scripts can use viDuty's map again.** viDuty had used up all of
  the event listeners VISE allows a script, so another script's requests to
  route to or clear a map marker went unheard.

---

## 0.1.0-dev.1: first developer release (work in progress), 2026-12-11

> [!WARNING]
> **Work in progress, for the viDuty team only.** Nothing in this release is
> finished. Expect bugs, missing parts and changes that break your settings.
> Report what you find in the team chat.

Everything below this line is in it, up to and including this entry.

### Added

- **viDuty Installer** (`viDuty-Installer-0.1.0-dev.1-WIP.exe`, on the
  Releases page). It finds the game folder, puts in official VISE v0.4.0
  when the game has none (with its tick rate set to 240), asks the setup
  questions, installs viDuty, and later updates, repairs or removes it.
  Lightbar can come along as an add-on. It is a developer build too: the
  window says so on every page.
- **A Bodycam look.** `ui_style = "bodycam"` in `lib/viduty/settings.luau`,
  or pick it in the installer: the screen as your body camera shows it,
  with a REC stamp and your call sign, viewfinder ticks in the corners (red
  in a pursuit), focus brackets around what's picked, a waveform while the
  radio talks, signal bars for how close a chase is to being lost, and
  captions with the shift clock.

### Not played through in the game yet

- The Bodycam look.
- The police computer (F7 at your patrol car).

### With VISE v0.4.0 (the installer's VISE)

- The backup menu's vehicle pictures may not show. VISE built from `main`
  has the fix.
- In long sessions the screens can flicker when viDuty nears VISE's memory
  limit. A fix is waiting in VISE's pull requests.

## 2026-12-11: viDuty's own screens

### Added

- **viDuty draws its own screens, in the look you pick.** `ui_style` in
  `lib/viduty/settings.luau`: `"lightbar"` (the default: a thin light bar
  at the top, words on the world, gold for what matters), `"panels"` (dark
  panels with coloured chips and the game's pink) or `"classic"` (the
  game's own cards, tip box and lists, as before).
- **A duty HUD**: your call sign (2-Lincoln-14, as Dispatch calls you),
  what you're doing, your agency, time on duty, your lights and siren, and
  your rank. What Dispatch and the other units say on the radio is written
  on screen as they say it.
- **Calls** show as a card with the code, what happened, how far away it is
  and the time left to answer it. Holding D-pad down while a call waits
  answers it.
- **Traffic stops** show their steps and, after a plate check, a card with
  the plate, the car, its owner, the driver's licence and what you notice.
- **Talking to someone** shows the list over them: each row tagged ASK,
  CHECK, DECIDE, FINE or ORDER, checks you've done ticked, and their answer
  under it. D-pad up and down pick, A chooses, B steps back.
- **Backup is a strip of units with pictures**: patrol, tactical, prisoner
  transport, ambulance and Code 4, each saying how many are free or why
  not. D-pad left and right choose, up sends, down closes. The response
  code, the units on call, the police computer and going off duty are under
  More.
- **Pursuits** show the chase time, the car and its plate, how far ahead it
  is and where it gets away (170 m), with a marker over the car.
- **End of shift**: rank points for the shift (good calls, arrests,
  bookings, tickets and stops earn them; missed calls cost some), your rank
  and how far to the next. It waits for A, unless you're driving.

## 2026-12-11: the Dispatch panel

### Changed

- **The radio menu is now a Dispatch panel you can use on the move.** F5,
  or holding D-pad down, opens it on the left of the screen in the game's
  own look. You keep driving, running and aiming while it's up. D-pad up
  and down move, right chooses, and left goes back or closes it; the arrow
  keys do the same. Its rows keep up while it's open: a prisoner near you,
  a unit arriving or a call offer shows without opening it again. While
  it's up, the D-pad's own jobs (phone, map, headlights, radio) are
  switched off. It closes by itself after 20 seconds untouched. Holding
  D-pad down a second longer still asks for the unit that fits straight
  away.

## 2026-12-11: afternoon fixes

### Changed

- **A searched driver waits at the back of their car.** When you search a
  car, the driver gets out and walks to the back of it on the pavement
  side, turns to face it and stands there until you're done. Before, they
  walked off to your patrol car.
- **Radio chatter is Dispatch only for now.** Other units no longer answer
  in their own voices, which sounded too synthetic. The *Other units'
  replies* setting turns them back on.

### Fixed

- Call timings are right. The first call comes 2 to 3 minutes after you go
  on duty, an offer stays up for the 30 seconds it says, and holding F11
  for about half a second declines it. Before, all of these took 2 to 3
  times longer.
- A driver you order out no longer turns back to try their locked door.

## 2026-12-11: a whole shift

### Added

- **Your agency.** Go on duty and you join the police of the place you're
  in: the Vice City, Vice Beach, Hamlet or Key Lento police, a county
  sheriff and so on, 13 in all. You get its uniform, a real police car of
  its own with its lights and livery, and Dispatch greets you by its name.
  The mod checks the uniform really went on, puts it back if your clothes
  change, and gives your own clothes back off duty.
- **Calls with real scenes.** Dispatch offers a call every 5 to 8 minutes:
  accept or decline it on the radio menu or with F11 (tap to accept, hold
  to decline), or leave it and another unit takes it. The scene is already
  happening when you get there, with people to talk to and clues to find.
  New calls: robbery, domestic, shoplifter, street fight, hit and run, DUI
  crash, car break-in, stolen car and more, each with variations. Every
  call ends with Code 4 and a short summary of how it went.
- **Police computer.** Press F7 by or in your patrol car: the call you're
  on, the people you checked, your records and plate checks, in the game's
  own menu look. It works on a controller and locks the game's controls
  while it's open. A lookout's last-seen spot can go on your map.
- **The living world.** On duty, crimes happen where you can see them with
  no prompt: muggings, fights, purse snatches, car thefts, reckless
  drivers. Drive past and they play out; step in and they're yours. Other
  units pass on their own calls with lights and siren, and the radio has
  their chatter. All of it can be tuned or turned off in the settings.
- **The map.** A call gets a marker, a search circle and a GPS route; your
  patrol car, a suspect, your units, the ambulance, the people at a scene
  and the police stations get blips. They go when the call ends or you go
  off duty.
- **Pursuits that feel real.** Runners drive like a getaway: fast, round
  traffic, through red lights. The dispatcher calls out where they're
  heading and a patrol unit joins. Lose them and a search area goes on the
  map; find the car or they get away.
- **Police stations.** Go on or off duty at a station's door.

### Changed

- **Backup comes from your area's agency**, in its own cars. Officers cover
  the person you stopped, chase and take down runners and fight back. A
  patrol unit on scene can take your prisoner in its own car.
- **High-risk stops** use D-pad right (F9) for every loudspeaker command,
  one press each; the line at the bottom right names the next one.
- **Off duty on a controller**, hold D-pad down for the duty list.

### Fixed

- Messages stay up long enough to read, and key names match your
  controller or keyboard.
- A driver you order out stays out, and waits by your patrol car while you
  search their car.
- Going off duty takes the whole uniform off, so nothing from an earlier
  uniform stays on when you go back on duty.

## 2026-12-11: the radio menu

### Changed

- **The radio opens a menu.** Press F5, or hold D-pad down, on duty. It
  uses the game's own list: D-pad to move, A to choose, B to close.
  - *Patrol unit*: a patrol car with two officers. Up to three at once.
  - *Tactical team*: the armoured van with four tactical officers.
  - *Prisoner transport* and *Ambulance*, as before. The ambulance now
    also comes for you when you're hurt.
  - *Response*: Code 3 (lights and siren) or Code 2 (quiet).
  - *Units on call*: every unit with its status. Choose one to send it
    back. *Cancel all units* sends them all back.
  - A row you can't use is greyed. Choose it to see why.
  - Keep D-pad down held a second longer and the unit that fits is
    asked for straight away, with no menu.
- **Every unit has a call sign**, such as 2-Adam-12. A card shows it when
  you ask. A line counts its distance and time down. The dispatcher says
  when it's on its way, on scene and clear.
- **Units stay with you.** When you walk or drive on, they get back in
  and come after you. In a car chase they follow your car. They leave
  when you send them, when their job is done, or two minutes after the
  scene is over.
- **Units park behind your car**, a little out to the traffic side, one
  behind the other.
- **Officers do more on scene.** One covers the person or car you
  stopped while one stays with you. They draw on someone armed, and say
  so. On a high-risk stop they hold the car at gunpoint from beside you.
  The tactical team covers everyone at gunpoint.

### Fixed

- Units took up to 45 seconds and crawled the last stretch. They drive
  faster now, and a unit still far off after 20 seconds is moved up to a
  road behind you, out of your sight.
- Units came without lights. Lights and siren are switched on the way the
  Lightbar mod does it.
- Officers could be invisible.
- Pressing the radio a second time cancelled the unit. It never cancels
  now: it opens the menu.
- Walking away from the scene sent backup home.

## 2026-12-11: traffic stops in depth

### Changed

- **You search the car yourself.** Once the driver is out, stand at the
  driver's door: it opens and you go through the front seats. Then the
  glovebox from the passenger door, the back seats, and the boot. Each
  part takes a few seconds, and what's in it shows as you find it. (A
  *Search* prompt shows at each door too, and does the same.)
  - The driver walks to your patrol car and waits there, their engine
    off. If they get back in their car, they're told out again.
  - The driver reacts to a find. Most make an excuse. Some run.
  - Walk away mid-search and it's broken off. *Search the car* again
    carries on where you stopped. The doors shut when you're done.
- **The breath test takes its time.** You hold the breathalyser out, they
  blow, it beeps, and the reading comes up as a card against the 0.08
  limit. How they blow tells you something. Some drunk drivers say no the
  first time: choose *Breath test* again to insist.
- **Drivers have a mood.** They speak when you walk up to the window:
  calm, annoyed, nervous, hostile, or slurring. A drunk driver's car
  drifts before it stops, and you see it.
- **High-risk stops hold together.**
  - Each command is heard in your police voice, and the driver really
    does it: the engine goes off and stays off, the window comes down and
    their hands go up, their door stays open behind them, and they turn
    away from you before they kneel.
  - While the commands run, the driver's talk list holds only the next
    command and *Deal with them as a normal stop*.
  - Walking up early is a risk. They may drive off, come at you, or only
    watch you.
  - The start of a high-risk stop shows as a card.

### Fixed

- A driver you let go could stay where they were. A car that hasn't moved
  after two seconds is sent off again, steering round people and cars,
  and backs out a little if that doesn't help.
- A chase wrote three log lines every half second. It now writes one line
  every two seconds, with the car's name and its top speed.
- On a high-risk stop the ordinary talk list still worked, and *Search the
  car* ended the stop. See above.

## 2026-12-11: backup and emergencies

### Added

- **The radio.** Press F5, or hold D-pad down, on duty. What it asks for
  depends on the scene:
  - **Backup.** A second patrol car comes with its lights on, and two
    officers get out to help. They stand by you, run down someone who
    fled, fight someone fighting you, or aim at someone with a gun.
    Press again before they're done to send them back.
  - **A transport unit** for someone cuffed. An officer takes your
    prisoner to their car and drives them off. It counts as a booking,
    and the booking sheet shows their charges.
  - **An ambulance** for someone hurt in a fight or shooting. The medics
    treat them; someone not under arrest goes with them to hospital.
- **Two new Dispatch calls.** *Shots fired*: the shooter is still there,
  and fights you when you arrive, with their own gun if they carry one.
  *Officer needs help*: two officers are already fighting a suspect, and
  they back you up once you get there.
- **New dispatcher lines** for all of these, in all four voices.
- The radio key is set in `settings.luau` (`radio_key`).

## 2026-12-11: car searches, drink-driving and high-risk stops

### Added

- **Search the car.** A driver you've pulled over has *Search the car* at
  the end of their list, in their seat or after they get out. You ask
  first, and they can say no. To search anyway you need cause: something
  already found on them, a car reported stolen, or alcohol you noticed. In
  their seat, they step out first.
  - What you find (a weapon, drugs, an open bottle, stolen goods) becomes a
    charge on the booking sheet, like a frisk find.
- **Drink-driving.** Some drivers have been drinking, and you may notice
  it when you check their licence. *Breath test* gives a reading. Over
  0.08 is a charge (driving under the influence): order them out and
  arrest them. Someone over the limit stumbles getting out of the car.
- **Back to their car.** A driver you let go on foot walks back to their
  car and drives off, instead of leaving it at the roadside.
- **High-risk stops.** A car reported stolen, or a driver who gave up
  after a chase, is stopped from a distance. Stay back by your car and
  give loudspeaker commands one at a time: engine off, keys out, step
  out, hands up, walk back to you, kneel. Then walk up and cuff them.
  - Each command is a *Loudspeaker* prompt at your car, so it works
    on any controller. F9 or D-pad right gives it too.
  - Not everyone does as they're told. Some don't move at first (give
    the command again), some floor it, and some run or fight once out.

## 2026-12-10: settings in one file

### Added

- **Settings.** `scripts\lib\viduty\settings.luau` holds what you can
  change: when Dispatch calls come, and how long notices stay on screen.
  The defaults play exactly as before.
  - A few more are listed there already (keys, search radius, how often
    people run). They're marked as placeholders: nothing reads them yet.

## 2026-12-10: the game's own notices

viDuty's messages now look and behave like the game's own. They also stay
out of your way while you drive. *Needs a VISE newer than v0.3.2. On older
versions everything shows in the hint box as before.*

### Changed

- **Notices instead of the hint box.** Going on and off duty, Dispatch
  calls, booking sheets and the answers you ask for (ID, frisk, licence,
  plate check) now show as the game's notices: a headline, a card or a tip.
  You don't have to close them, and the controls stay in your hands.
  - A Dispatch call no longer waits for your car to stop.
  - The talk list opens again by itself after an answer.
  - Going off duty still shows the shift report in the hint box.
- **What to press goes in the game's tip box** at the left of the screen.
  This covers a car pulling over, a chase, where a suspect is, a ticket and
  a booking. These lines were status text at the bottom right, one line
  next to a loading spinner, cut off when long. The tip box wraps long
  lines.
  - A new line replaces the old one at once.
  - An answer such as an ID or a licence stays up for four seconds first.
  - Lines with a number that keeps changing, such as the distance in a
    chase, update at most every four seconds.
  - Where a suspect is counts in 5 m steps from 20 m.
- **Dispatch calls fit their card.** The game's card holds two short lines,
  so a call used to end in "…" after about 45 characters. The card now shows
  the call's name (*Disturbance*, *Shoplifter*), and the whole call is in the
  tip box beside it.
- **Key names match what you play with:** *D-pad right* on a controller,
  *F9* on a keyboard. Both show until viDuty sees which you use. VISE can't
  read some controllers, such as a DualSense. After 20 seconds with no key
  pressed, viDuty names the controller buttons. Pressing a key switches back
  to the keyboard names. F8 doesn't count as keyboard use, since controller
  players press it to go on duty.

### Fixed

- **Plates read out cleanly on the radio.** Two of the dispatchers stretched
  some letters and digits out for seconds ("Yankee" took 3.6 s), so a plate
  read-out fell apart. Every letter, digit and plate word has been remade.

## 2026-12-09 (evening): radio, and cars that pull over by themselves

### Added

- **Radio.** Your character and a dispatcher talk over the radio as you
  work. *The dispatcher needs a VISE newer than v0.3.2. Your character's
  lines play on any version.*
  - Your character speaks in the game's own police voice: telling a driver
    to pull over, calling in a pursuit or a foot chase, reporting a suspect
    in custody.
  - Four dispatchers, two men and two women, one for each shift. Each has
    two to five wordings for every line.
  - At a traffic stop the dispatcher reads back the car's make and model and
    the plate, letter by letter. Run the plate and it comes back clean or
    stolen.
  - Going on and off duty, licence checks, pursuits, foot chases, arrests,
    bookings, tickets and new calls all have their own lines.
  - The clips are in `lib\viduty\radio`.

### Changed

- **Cars pull over by themselves.** Turn on the siren behind a car and it
  slows down, moves off the road to the right, straightens up and stops.
  - It drives fully off the road where the ground past the edge is flat and
    clear.
  - It stops short of a kerb, a wall or a parked car.
  - On a bend, or with no road edge found, it stops in its lane.
  - A car that's already at rest is held where it is.
- **Controls during a pull-over:** **D-pad right** (**F9**) stops the car at
  once. **D-pad left** (**F10**) or the siren off lets it go. Once it has
  stopped, **D-pad right** while you're in your car has it follow your lead
  to a better spot.
- **The right car gets pulled over.** The car in your lane comes before a
  nearer one to the side. A car far to the side, or parked beside your lane
  as you pass, is left alone.
- **Leading a car:** when you and the car are both at rest, the stop ends
  there. You don't need D-pad right or to get out.
- **The driver's talk list opens only on Interact.** It used to open by
  itself at the window, and the presses you made walking up landed in it.

### Fixed

- **The traffic part failed to load from a git clone on Windows.** Git can
  check the files out with Windows line endings, which pushed
  `traffic.luau` over the 64 KiB VISE allows. Without that part there were
  no traffic stops, no uniform and no patrol car. If you got viDuty with
  `git clone` before this fix, pull again.

## 2026-12-09 (afternoon): pursuits

### Added

- **More drivers run.** Stolen cars ran before. Now drivers with a warrant
  or a suspended licence run too.
  - About half of them never stop for your siren.
  - The rest pull over, then drive off when you walk up to the car.
- **Getaway driving.** A runner flees with the game's own getaway driving,
  away from you, in a car that's a little quicker than it was.
- **Ending a chase.** Bumps and crashes don't end a chase. A runner that
  sits still for 3 seconds backs out, turning one way and then the other,
  and flees again.
  - **Caught:** block the car in by keeping yours within about 8 m for 5
    seconds while it can't get moving. A car that gets nowhere in four tries
    in a row is also caught.
  - **Got away:** the runner gets 250 m from you.
  - **After the chase:** a caught driver gives up and is charged with
    evading police. If they end up out of the car, it's a foot chase: press
    Order when you're close.

## 2026-12-09 (afternoon): traffic stops

### Changed

- **Cars follow your lead to the spot you choose.** Move over and they move
  over, slow down and they slow down. They follow your turns and keep to your
  line. **D-pad right** (**F9**) stops the car, and **D-pad left** (**F10**)
  or the siren off lets it go. *Since the evening update, cars pull over by
  themselves first, and leading is for moving a car that has already
  stopped.*
- **A stopped car stays put** until you let it go, order the driver out or
  end the stop. A car you let go drives off at once.

### Fixed

- Cars no longer get stuck nose first in the verge when they pull over.
- Getting back into your car with the lights on no longer pulls over the car
  you just let go. A car you let go isn't picked again for 60 seconds.
- A car you're leading no longer brakes for your own car close behind it.

## 2026-12-09 (midday): one script, official VISE

### Changed

- **viDuty is now one script.** VISE loads `viduty.luau`, and it loads six
  parts from `lib\viduty`: duty, interact, talk, arrest, dispatch and
  traffic. If one part fails to load, the rest still work and the error is
  in the log.
  - **Upgrading from the six `police_*.luau` scripts:** delete those and
    `lib\viduty_*.luau` first, or the mod runs twice.
  - Saved duty status and career totals from that version don't carry over.
- **Runs on official [VISE](https://github.com/letilav0/VISE).** Building it
  from `main` gets you the latest fixes.
- **Licensed under the GPL-3.0.**

## 2026-12-09: first version on GitHub

### Added

- **Going on duty:** press **F8** and the police treat you as one of their
  own. You can't get a wanted level, and officers near you stay calm.
  - You're dressed in the uniform of the nearest officer of your sex, and you
    keep your own face.
  - A patrol car with its engine running is parked on the nearest road.
  - Going off duty gives your own clothes back and shows a shift report:
    stops, tickets, arrests, bookings and calls. Your career totals are kept
    between sessions.
- **Stopping people:** lock on to someone and press **Order**. They stop and
  put their hands up. **Interact** opens the talk list:
  - **Ask for ID:** their name, date of birth and a warrant check. About 1 in
    6 people are wanted.
  - **Frisk:** what they're carrying. Anything illegal becomes a charge.
  - **Ask where they're going.**
  - **Let them go.**
  - **Arrest.**
  - **Give a ticket:** jaywalking $50, littering $75, disorderly conduct $150
    or trespassing $250.
- **Arrests and booking:**
  - A cuffing animation plays when you arrest someone.
  - You can escort them by the arm and seat them in the back of a car.
  - Your GPS then routes to the nearest of three police stations. Stop within
    40 m and they're booked and sent to the state prison.
  - **Uncuff** takes the cuffs off and keeps them stopped.
- **Dispatch calls** every few minutes on duty: a wanted person, a
  shoplifter, a disturbance or someone drunk in public.
  - The suspect is a real person nearby who matches the description, marked
    by a GPS waypoint that follows them.
  - Their ID and pockets match the call.
  - A ticket, an arrest or letting them go closes the call.
- **Suspects who resist:**
  - Runners: chase them down and press Order within 8 m to put them on the
    ground.
  - Fighters: subdue them, then order them down.
  - Some carry a weapon and draw it.
- **Traffic stops:** turn on the siren behind a car and it pulls over. At the
  driver's window you can:
  - check their licence;
  - run the plate;
  - order them out;
  - give a ticket: speeding $150, a red light $200, phone at the wheel $100
    or careless driving $250;
  - let them drive off.

  Some stolen cars won't stop at all.
