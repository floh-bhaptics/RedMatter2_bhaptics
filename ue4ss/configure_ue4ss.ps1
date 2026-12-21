# Settings that UE4SS 3.0.1 needs for this game. Called by Install.bat and build\deploy.ps1.
# Can be run more than once. The original files are kept as *.bak.
param([Parameter(Mandatory = $true)][string]$GameWin64)

$ErrorActionPreference = "Stop"

# -- UE4SS-settings.ini --------------------------------------------------------

$ini = Join-Path $GameWin64 "UE4SS-settings.ini"
if (-not (Test-Path -LiteralPath $ini)) {
    Write-Warning "UE4SS-settings.ini not found - is UE4SS installed in $GameWin64 ?"
    exit 1
}
if (-not (Test-Path -LiteralPath "$ini.bak")) { Copy-Item -LiteralPath $ini "$ini.bak" }

$settings = [ordered]@{
    # The game uses a modified Unreal 4.27, so better don't leave this to detection.
    "MajorVersion"                        = "4"
    "MinorVersion"                        = "27"
    # The mod checks with this if objects still exist.
    "bUseUObjectArrayCache"               = "true"
    # These cost time on every blueprint call, and the mod needs none of them.
    "GuiConsoleEnabled"                   = "0"
    "HookProcessInternal"                 = "0"
    "HookProcessLocalScriptFunction"      = "0"
    "HookInitGameState"                   = "0"
    "HookLoadMap"                         = "0"
    "HookCallFunctionByNameWithArguments" = "0"
    "HookBeginPlay"                       = "0"
    "HookLocalPlayerExec"                 = "0"
}
$lines = @(Get-Content -LiteralPath $ini -Encoding UTF8)
foreach ($name in $settings.Keys) {
    $value = $settings[$name]
    if ($lines -match "^$name\s*=") {
        $lines = @($lines -replace "^$name\s*=.*", "$name = $value")
    } else {
        # HookLoadMap is on by default, but missing in the file that comes with UE4SS
        $lines = @($lines -replace "^\[Hooks\]\s*$", "[Hooks]`r`n$name = $value")
    }
}
Set-Content -LiteralPath $ini -Value $lines -Encoding UTF8

# -- Sample mods that come with UE4SS ------------------------------------------

$modsTxt = Join-Path (Join-Path $GameWin64 "Mods") "mods.txt"
if (Test-Path -LiteralPath $modsTxt) {
    if (-not (Test-Path -LiteralPath "$modsTxt.bak")) { Copy-Item -LiteralPath $modsTxt "$modsTxt.bak" }
    $samples = "CheatManagerEnablerMod|ConsoleCommandsMod|ConsoleEnablerMod|BPModLoaderMod|BPML_GenericFunctions"
    $lines = @(Get-Content -LiteralPath $modsTxt -Encoding UTF8) -replace "^($samples)\s*:\s*1", '$1 : 0'
    Set-Content -LiteralPath $modsTxt -Value $lines -Encoding ASCII
}

Write-Host "UE4SS configured for this game."
