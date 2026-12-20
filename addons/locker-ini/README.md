# Locker INI backup for VISE

ViDuty stores stowed weapons in the profile's existing script storage. This
PowerShell 7 companion mirrors those records to `viduty-locker.ini` and can
restore them before launch. The INI records the weapon hash, rounds in the
weapon, and the ammo count reported by the game. A dash means the game did not
return that value.

Point the script at `scripts/.data/viduty.json` in your VISE profile and choose
a location for the INI. Run Restore before starting the game and Export after
exiting it. Restore keeps the VISE storage record when it is at least as recent
as the INI. The companion updates only the locker record in script storage.

```powershell
$state = Join-Path $profile 'scripts/.data/viduty.json'
$ini = Join-Path $profile 'viduty-locker.ini'
pwsh -File ./Sync-ViDuty-Locker.ps1 -Mode Restore -State $state -Ini $ini
# Launch and exit the game.
pwsh -File ./Sync-ViDuty-Locker.ps1 -Mode Export -State $state -Ini $ini
```

Launchers can run Watch while the game is open. Pass the launcher's process ID
as OwnerPid and the same State and Ini paths. If you also pass StopFile, create
that file when the game exits to request a final export and stop the watcher.
