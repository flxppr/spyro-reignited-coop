# Copies the SpyroCoop mod into the game's UE4SS Mods folder and enables it.
# UE4SS itself must already be installed (see README.md).
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -GameDir "E:\Games\Spyro Reignited Trilogy"

param(
    [string]$GameDir = "D:\SteamLibrary\steamapps\common\Spyro Reignited Trilogy"
)

$ErrorActionPreference = "Stop"
$ue4ss = Join-Path $GameDir "Falcon\Binaries\Win64\ue4ss"
$modsDir = Join-Path $ue4ss "Mods"
if (-not (Test-Path (Join-Path $ue4ss "UE4SS.dll"))) {
    throw "UE4SS not found in $ue4ss. Install UE4SS v4.0.0 first (see README.md), or pass -GameDir."
}

# Copy the mod files byte for byte (no re-encoding: a BOM would end up in the Lua file).
$src = Join-Path $PSScriptRoot "mods\SpyroCoop"
$dst = Join-Path $modsDir "SpyroCoop"
New-Item -ItemType Directory -Force (Join-Path $dst "Scripts") | Out-Null
Copy-Item (Join-Path $src "Scripts\main.lua") (Join-Path $dst "Scripts\main.lua") -Force
Copy-Item (Join-Path $src "enabled.txt") (Join-Path $dst "enabled.txt") -Force

$same = (Get-FileHash (Join-Path $src "Scripts\main.lua")).Hash -eq (Get-FileHash (Join-Path $dst "Scripts\main.lua")).Hash
Write-Host "Copied main.lua (identical: $same)"

# Add "SpyroCoop : 1" to mods.txt, above the built-in Keybinds block.
$modsTxt = Join-Path $modsDir "mods.txt"
$lines = [System.Collections.Generic.List[string]]([System.IO.File]::ReadAllLines($modsTxt))
if (-not ($lines | Where-Object { $_ -match '^\s*SpyroCoop\s*:' })) {
    $at = $lines.FindIndex([Predicate[string]] { param($l) $l -match '^\s*;.*[Kk]eybinds' })
    if ($at -lt 0) { $at = $lines.FindIndex([Predicate[string]] { param($l) $l -match '^\s*Keybinds\s*:' }) }
    if ($at -lt 0) { $lines.Add("SpyroCoop : 1") } else { $lines.Insert($at, "SpyroCoop : 1") }
    [System.IO.File]::WriteAllText($modsTxt, ($lines -join "`r`n") + "`r`n")
    Write-Host "Enabled SpyroCoop in mods.txt"
} else {
    Write-Host "mods.txt already lists SpyroCoop"
}
Write-Host "Done. In game, press Ctrl+R to reload mods (or restart the game)."
