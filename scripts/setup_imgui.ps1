$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dest = Join-Path $root 'external\imgui'
if (Test-Path $dest) { Write-Host 'Dear ImGui folder already exists.'; exit 0 }
New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
git clone --depth 1 --branch v1.91.9b https://github.com/ocornut/imgui.git $dest
Write-Host 'Dear ImGui v1.91.9b ready.'
