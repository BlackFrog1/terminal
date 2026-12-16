# How to Run the Forked Windows Terminal

## Package Info
- **Package Name**: `WindowsTerminalDev_0.0.1.0_x64__8wekyb3d8bbwe`
- **App ID**: `WindowsTerminalDev_8wekyb3d8bbwe!App`
- **Layout**: `C:\TFS\TerminalDashboard\external\terminal\src\cascadia\CascadiaPackage\bin\x64\Debug\AppX`

## 3 Ways to Launch

### Option 1: From Start Menu (Easiest)
1. Press Windows key
2. Type "Windows Terminal Dev"
3. Click the app (has DEV icon)

### Option 2: From PowerShell Command
```powershell
start shell:AppsFolder\WindowsTerminalDev_8wekyb3d8bbwe!App
```

### Option 3: Via Launcher in Layout Folder
```powershell
& "C:\TFS\TerminalDashboard\external\terminal\src\cascadia\CascadiaPackage\bin\x64\Debug\AppX\WindowsTerminal.exe"
```

## Testing the Phase 1 Hook

### Terminal 1: Start Listener
```powershell
cd C:\TFS\TerminalDashboard\external\terminal
.\TestListener.ps1
```

Wait for: `Waiting for Windows Terminal to connect...`

### Terminal 2: Launch Forked WT
```powershell
# Launch via any method above, or:
start shell:AppsFolder\WindowsTerminalDev_8wekyb3d8bbwe!App
```

### Expected Result
Terminal 1 should display:
```
Connection received! Reading notification...

  Protocol Version: 1
  Process ID:       <PID>
  Session ID:       <GUID>
  Commandline Len:  X chars
  Commandline:      pwsh.exe -NoLogo

✓ Notification received successfully!

Process verification:
  Name:             pwsh
  Path:             C:\Program Files\PowerShell\7\pwsh.exe
  Start Time:       <timestamp>

Test completed successfully! 🎉
```

## Distinguishing from Stock Terminal

The DEV version:
- Shows "DEV" in the icon
- Package name: `WindowsTerminalDev`
- Runs side-by-side with regular Windows Terminal
- Has the Phase 1 notification hook

## Uninstall (if needed)
```powershell
Remove-AppxPackage WindowsTerminalDev_0.0.1.0_x64__8wekyb3d8bbwe
```

## Rebuild and Redeploy

After code changes:
```powershell
Import-Module .\tools\OpenConsole.psm1 -Force
Set-MsBuildDevEnvironment
Invoke-OpenConsoleBuild /p:Platform=x64 /p:Configuration=Debug
Push-Location .\src\cascadia\CascadiaPackage
& "C:\Program Files\Microsoft Visual Studio\18\Professional\Common7\IDE\DeployAppRecipe.exe" bin\x64\Debug\CascadiaPackage.build.appxrecipe
Pop-Location
```

Or use the shortcut:
```powershell
# From repo root
.\build-and-deploy.ps1  # (create this script if needed)
```

## Checking if it's Running
```powershell
Get-AppxPackage -Name "WindowsTerminalDev*"
Get-Process -Name WindowsTerminal -ErrorAction SilentlyContinue
```

## Viewing Logs
Windows Terminal doesn't output to console. Check:
- Windows Event Viewer: Application logs
- Debug output in Visual Studio when attached
- OutputDebugString messages (use DebugView from Sysinternals)
