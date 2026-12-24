# New Windows PC: install the apps in winget-packages.json, then link the shims.
#   powershell -ExecutionPolicy Bypass -File C:\dev\git\dotfiles\windows\setup.ps1
# Refresh the list from this PC with: winget export -o windows\winget-packages.json
# (then drop runtimes/frameworks - they come in as dependencies).
winget import -i (Join-Path $PSScriptRoot 'winget-packages.json') --accept-package-agreements --accept-source-agreements --ignore-unavailable
# install.ps1 needs a Python from uv for the Claude guard; this session's PATH predates the uv just installed.
$env:PATH = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
if (Get-Command uv -ErrorAction SilentlyContinue) { uv python install }
& (Join-Path $PSScriptRoot 'install.ps1')
