# Contributing to viDuty

Thanks for helping. viDuty is a police mod for GTA VI, written as
[VISE](https://github.com/letilav0/VISE) Luau scripts. Bug reports, fixes,
new features, dialogue and ideas are all welcome.

## Report a bug or suggest something

Open an issue and say:

- what you did, what you expected and what happened instead;
- your viDuty version (the build line near the top of `vise.log`) and your
  VISE version;
- the lines around the problem from `vise.log`. Lines starting with
  `police_`, `viduty` or `lightbar` are the useful ones.

For an idea, describe what you'd see and do in the game, not how to build it.

## Send a change

1. Fork the repository and make a branch from `main`:
   `git switch -c short-topic`.
2. Make your change and commit it with a message that says what changed and
   why, in plain words.
3. Push the branch to your fork and open a pull request into `main`.
4. Expect some back-and-forth. `main` only changes through reviewed pull
   requests that the maintainer merges, so please don't push to it or merge
   your own pull request.

Keep a pull request to one topic. Small ones get reviewed faster.

## Test it in the game

The bar is "seen working in the game". In your pull request, say what you
tried and what you saw, and attach the relevant `vise.log` lines or a short
clip. If you could only check it outside the game, say so.

To try your copy, copy `scripts/viduty.luau` and the `scripts/lib` folder
into your game's `scripts` folder. VISE reloads scripts when they change.

## Rules for the code

- One script, `scripts/viduty.luau`, loads the parts in `scripts/lib/viduty`.
  Put new work in the part it belongs to, or in a new part.
- Keep every file under 256 KiB. VISE skips larger files.
- Use `vise.events.on_local` for events sent by viDuty. Other scripts can
  still hear them. Use `on_external` only when another script must be able
  to send the event into viDuty. The existing `on` is an alias for it.
- VISE allows 64 subscriptions per script. Each distinct external name costs
  one slot, even if several parts listen. The UI kit uses two more. The
  event budget check loads the parts with the kit on script PRs, checks the
  map requests and warns when two or fewer slots remain.
- VISE allows 8 tick handlers per script and viDuty uses all 8. A ninth
  stops the whole mod loading, so run new per-frame work from a tick that
  already exists.
- VISE cancels a callback that runs too long, so keep work per tick small.
- Only call natives that official VISE already has. If you need one it
  lacks, get it into VISE first, then use it here.
- A native that faults inside a tick freezes the game. In your pull request,
  list the natives viDuty has never called before, with the signature you
  used, and say whether you ran each one in the game.
- Things the mod makes (people, cars, blips, prompts) must be removed when
  the player goes off duty, dies, is arrested or reloads.
- New systems get an on/off switch and their numbers in
  `scripts/lib/viduty/settings.luau`.
- Anything the player reads, such as notices, dialogue and subtitles, should
  be short and in the same plain style as the existing text.
- Never press the D-pad down or up as a held button; the game uses them for
  its own menu and phone.

## Native code (C++ plugins)

viDuty is its scripts. Everything must work with no extra plugin installed.
A C++ plugin is welcome only as an optional add-on, within these limits:

- It lives in `native/<name>/` and builds on its own against VISE's public
  SDK (`sdk/include`) only. Don't compile in VISE's internal sources or
  another plugin's sources.
- Don't hook or patch the game yourself, and don't call game code at fixed
  addresses. A feature that needs a hook waits until VISE offers a hook
  interface for plugins; propose it there.
- The scripts and the plugin talk through VISE events. The scripts must not
  fail, wait or show an error when the plugin is missing.
- If the same thing can be done from Luau, do it in Luau.
- Models and other assets you made yourself go in `assets/<name>/`, next to
  their editable source. Never add game files, or anything extracted or
  generated from them.
- A tool that changes a game file on the player's machine must be optional.
  Say in the pull request what it changes and how to undo it.
- Say what you saw in the game with the plugin installed and without it.

## What belongs in the repository

The mod: `scripts/`, the README, the changelog and this guide, plus optional
add-ons in `native/` and `assets/` as described above, and script add-ons in
`addons/<name>/`. A script add-on is a separate script that works with or
without viDuty: its own `.luau` file and any pictures it loads, the editable
source those pictures are made from, and a README that says how to install
it. Leave out tools, installers, notes, test files, recordings and downloads.

## Questions

Ask in an issue, or comment on your pull request.
