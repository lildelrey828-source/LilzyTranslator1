$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$deps = @(
  @{ Name='imgui'; Url='https://github.com/ocornut/imgui.git'; Branch='v1.91.9b'; Path='external\imgui' },
  @{ Name='RakHook'; Url='https://github.com/imring/RakHook.git'; Branch=$null; Path='external\RakHook' },
  @{ Name='minhook'; Url='https://github.com/TsudaKageyu/minhook.git'; Branch='v1.3.4'; Path='external\minhook' }
)
foreach ($dep in $deps) {
  $dest = Join-Path $root $dep.Path
  if (Test-Path $dest) { Write-Host "$($dep.Name) already exists"; continue }
  New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
  if ($dep.Branch) { git clone --depth 1 --branch $dep.Branch $dep.Url $dest }
  else { git clone --depth 1 $dep.Url $dest }
}
Write-Host 'Dear ImGui, RakHook, and MinHook are ready.'
