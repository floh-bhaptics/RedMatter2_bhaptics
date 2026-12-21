# Copies the mod into the game folder and builds the release zip.
# Called by the "Deploy" build of RedMatter2_bhaptics.vcxproj; can also be run by hand:
#   powershell -ExecutionPolicy Bypass -File build\deploy.ps1 -GameWin64 "<...>\hypnos\Binaries\Win64"

param(
    [string]$GameWin64 = "F:\SteamLibrary\steamapps\common\Red Matter 2\hypnos\Binaries\Win64",
    [string]$ModName   = "RedMatter2_bhaptics",
    [string]$ZipName   = "RedMatter2_bhaptics.zip"
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot

$modFiles = @(
    "$repo\scripts\main.lua",
    "$repo\lib\bhaptics_library.dll",
    "$repo\lib\bhaptics_wrapper.dll",
    "$repo\lib\game_thread.dll",
    "$repo\lib\memory_reader.dll"
)

# -- 1) Deploy into the game --------------------------------------------------

if (Test-Path "$GameWin64\RedMatter2.exe") {
    $modDir = "$GameWin64\Mods\$ModName\Scripts"
    New-Item -ItemType Directory -Force $modDir | Out-Null
    Copy-Item $modFiles $modDir -Force
    Write-Host "Deployed to $modDir"

    & "$repo\ue4ss\configure_ue4ss.ps1" -GameWin64 $GameWin64

    $modsTxt = "$GameWin64\Mods\mods.txt"
    if (Test-Path $modsTxt) {
        $lines = @(Get-Content $modsTxt)   # @() keeps a one-line file as an array
        if (-not ($lines | Where-Object { $_ -match "^\s*$ModName\s*:" })) {
            # Insert before the Keybinds block, which UE4SS wants to stay last
            $idx = [Array]::FindIndex([string[]]$lines, [Predicate[string]]{ param($l) $l -match "Built-in keybinds" })
            if ($idx -lt 0) { $lines += "$ModName : 1" }
            elseif ($idx -eq 0) { $lines = @("$ModName : 1") + $lines }
            else { $lines = $lines[0..($idx - 1)] + "$ModName : 1" + $lines[$idx..($lines.Count - 1)] }
            Set-Content $modsTxt $lines
            Write-Host "Added '$ModName : 1' to mods.txt"
        }
    } else {
        Write-Warning "mods.txt not found - is UE4SS installed in $GameWin64 ?"
    }
} else {
    Write-Warning "Game not found at $GameWin64 - skipping deploy, building zip only."
}

# -- 2) Release zip -----------------------------------------------------------

$releaseDir = "$repo\release"
$stage      = "$releaseDir\stage"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force "$stage\scripts", "$stage\lib", "$stage\ue4ss" | Out-Null

Copy-Item "$repo\scripts\main.lua"         "$stage\scripts\"
Copy-Item "$repo\lib\bhaptics_library.dll" "$stage\lib\"
Copy-Item "$repo\lib\bhaptics_wrapper.dll" "$stage\lib\"
Copy-Item "$repo\lib\game_thread.dll"      "$stage\lib\"
Copy-Item "$repo\lib\memory_reader.dll"    "$stage\lib\"
Copy-Item "$repo\ue4ss\configure_ue4ss.ps1" "$stage\ue4ss\"
Copy-Item "$repo\Install.bat"              "$stage\"
Copy-Item "$repo\README.md"                "$stage\"

$zip = "$releaseDir\$ZipName"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path "$stage\*" -DestinationPath $zip
Remove-Item $stage -Recurse -Force
Write-Host "Release zip: $zip"
