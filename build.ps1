# Packs the mod into dist\EvenMoreHustlers.zip. With -Deploy it also copies
# the zip into the game's mods folder.
#   powershell -ExecutionPolicy Bypass -File build.ps1 -Deploy
param(
    [switch]$Deploy,
    [string]$ModsFolder = "M:\SteamLibrary\steamapps\common\YourOnlyMoveIsHUSTLE\mods"
)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
New-Item -ItemType Directory -Force dist | Out-Null
Remove-Item dist\EvenMoreHustlers.zip -ErrorAction SilentlyContinue
# Windows' built-in tar writes proper zip paths (forward slashes), which
# Godot's resource pack loader needs. Compress-Archive on PowerShell 5 can
# write backslashes, so don't use it here.
tar -a -c -f dist\EvenMoreHustlers.zip EvenMoreHustlers
Write-Host "Built dist\EvenMoreHustlers.zip"
if ($Deploy) {
    Copy-Item dist\EvenMoreHustlers.zip $ModsFolder -Force
    Write-Host "Copied to $ModsFolder"
}
