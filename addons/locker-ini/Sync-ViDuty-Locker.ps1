param(
    [Parameter(Mandatory)][ValidateSet('Restore','Export','Watch')][string]$Mode,
    [Parameter(Mandatory)][string]$State,
    [Parameter(Mandatory)][string]$Ini,
    [int]$OwnerPid,
    [string]$StopFile
)

$ErrorActionPreference = 'Stop'
$key = 'duty.agency.locker_stowed'

function Write-Atomic([string]$Path, [string]$Text) {
    $directory = Split-Path -Parent $Path
    [void][IO.Directory]::CreateDirectory($directory)
    $pending = Join-Path $directory ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllText($pending, $Text)
        [IO.File]::Move($pending, $Path, $true)
    } finally { if ([IO.File]::Exists($pending)) { [IO.File]::Delete($pending) } }
}

function Read-State {
    if (!(Test-Path -LiteralPath $State -PathType Leaf)) { return @{} }
    $data = Get-Content -LiteralPath $State -Raw | ConvertFrom-Json -AsHashtable
    if ($data -isnot [System.Collections.IDictionary]) { throw 'Invalid ViDuty storage file' }
    return $data
}

function Write-Ini {
    $data = Read-State
    if (!$data.Contains($key)) { return }
    $entries = $data[$key]
    if ($entries -isnot [System.Collections.IDictionary]) {
        if ($entries -isnot [System.Array] -or $entries.Length -ne 0) { throw 'Invalid stowed weapon records' }
        $entries = @{}
    }
    $rows = foreach ($id in ($entries.Keys | Sort-Object)) {
        $item = $entries[$id]
        if ($id -notmatch '^[a-z0-9_]+$' -or $item.weapon -notmatch '^\d{1,10}$' -or [long]$item.weapon -gt [uint32]::MaxValue) {
            throw 'Invalid locker weapon ID'
        }
        $clip = if ($null -eq $item.clip) { '-' } else { $item.clip }
        $ammo = if ($null -eq $item.ammo) { '-' } else { $item.ammo }
        if ($clip -notmatch '^(?:-|\d{1,6})$' -or $ammo -notmatch '^(?:-|\d{1,6})$') { throw 'Invalid locker ammo count' }
        '{0}=0x{1:X8},{2},{3}' -f $id, [uint32]$item.weapon, $clip, $ammo
    }
    $content = (@('; ID=weapon hash,loaded rounds,game ammo count', '[Locker]') + @($rows) -join "`r`n") + "`r`n"
    if (!(Test-Path -LiteralPath $Ini) -or [IO.File]::ReadAllText($Ini) -ne $content) { Write-Atomic $Ini $content }
}

function Restore-Ini {
    if (!(Test-Path -LiteralPath $Ini -PathType Leaf)) { return }
    $data = Read-State
    if ($data.Contains($key)) {
        $stateTime = (Get-Item -LiteralPath $State).LastWriteTimeUtc
        $iniTime = (Get-Item -LiteralPath $Ini).LastWriteTimeUtc
        if ($stateTime -ge $iniTime) { return }
    }
    $weapons = @{}
    $inLocker = $false
    foreach ($raw in Get-Content -LiteralPath $Ini) {
        $line = $raw.Trim()
        if (!$line -or $line.StartsWith(';') -or $line.StartsWith('#')) { continue }
        if ($line -eq '[Locker]') { $inLocker = $true; continue }
        if (!$inLocker -or $line -notmatch '^([a-z0-9_]+)=0x([a-f0-9]{8}),(-|\d{1,6}),(-|\d{1,6})$' -or $weapons.Contains($Matches[1])) {
            throw 'Invalid locker INI entry'
        }
        $weapon = @{ weapon = [Convert]::ToUInt32($Matches[2],16) }
        if ($Matches[3] -ne '-') { $weapon.clip = [int]$Matches[3] }
        if ($Matches[4] -ne '-') { $weapon.ammo = [int]$Matches[4] }
        $weapons[$Matches[1]] = $weapon
    }
    if (!$inLocker) { throw 'Locker INI is missing its Locker section' }
    $data[$key] = $weapons
    Write-Atomic $State ($data | ConvertTo-Json -Depth 64 -Compress)
}

switch ($Mode) {
    'Restore' { Restore-Ini }
    'Export' { Write-Ini }
    'Watch' {
        $last = $null
        while (Get-Process -Id $OwnerPid -ErrorAction SilentlyContinue) {
            if ($StopFile -and (Test-Path -LiteralPath $StopFile)) {
                Write-Ini
                break
            }
            $stamp = (Get-Item -LiteralPath $State -ErrorAction SilentlyContinue).LastWriteTimeUtc
            if ($stamp -and $stamp -ne $last) {
                try { Write-Ini; $last = $stamp }
                catch { Write-Warning $_.Exception.Message }
            }
            Start-Sleep -Seconds 2
        }
    }
}
