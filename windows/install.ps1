$ErrorActionPreference = "Stop"

$WinDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Write-Host "Installing Python dependencies (PySide6)..." -ForegroundColor Cyan
python -m pip install -r (Join-Path $WinDir "requirements.txt")

Write-Host "Registering Antigravity global hooks..." -ForegroundColor Cyan
python (Join-Path $WinDir "install_hooks.py")

$PythonW = (Get-Command pythonw -ErrorAction SilentlyContinue).Source
if (-not $PythonW) {
    $PythonW = (Get-Command python).Source
}

Write-Host "Launching AgyPet..." -ForegroundColor Green
Start-Process -FilePath $PythonW -ArgumentList "`"$(Join-Path $WinDir 'agy_pet.py')`"" -WindowStyle Hidden
Write-Host "AgyPet is now running! Check your system tray (bottom-right)." -ForegroundColor Green
