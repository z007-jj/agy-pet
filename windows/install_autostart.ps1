$ErrorActionPreference = "Stop"

$WinDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ScriptPath = Join-Path $WinDir "agy_pet.py"
$StartupDir = [Environment]::GetFolderPath("Startup")
$ShortcutPath = Join-Path $StartupDir "AgyPet.lnk"

$PythonW = (Get-Command pythonw -ErrorAction SilentlyContinue).Source
if (-not $PythonW) {
    $PythonW = (Get-Command python).Source
}

$WshShell = New-Object -ComObject WScript.Shell
$Shortcut = $WshShell.CreateShortcut($ShortcutPath)
$Shortcut.TargetPath = $PythonW
$Shortcut.Arguments = "`"$ScriptPath`""
$Shortcut.WorkingDirectory = $WinDir
$Shortcut.WindowStyle = 7
$Shortcut.Description = "AgyPet — Google Antigravity Desktop Companion"
$Shortcut.Save()

Write-Host "Installed Windows Startup shortcut: $ShortcutPath" -ForegroundColor Green
Write-Host "To uninstall autostart later, simply delete that shortcut." -ForegroundColor Yellow
