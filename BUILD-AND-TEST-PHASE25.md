# Build and Test Phase 2.5

## What Was Implemented

Phase 2.5 adds **service recovery** to Windows Terminal. When Terminal Dashboard Service crashes or restarts, it can query Windows Terminal to re-send notifications for all active sessions, recovering the pipe handles.

### Files Changed/Added

**New Files:**
- `src/cascadia/TerminalConnection/SessionManager.h`
- `src/cascadia/TerminalConnection/SessionManager.cpp`
- `TestServiceRecovery.ps1`
- `docs/Phase2.5-Service-Recovery.md`
- `docs/Phase2-Logging-Fix.md`
- `BUILD-AND-TEST-PHASE25.md` (this file)

**Modified Files:**
- `src/cascadia/TerminalConnection/ConptyConnection.h` - Added `ResendNotification()`
- `src/cascadia/TerminalConnection/ConptyConnection.cpp` - Register/unregister, ResendNotification(), logging fixes
- `src/cascadia/TerminalApp/App.cpp` - Start query listener
- `src/cascadia/TerminalConnection/TerminalConnection.vcxproj` - Added SessionManager files

## Build Instructions

### Step 1: Build Windows Terminal

```powershell
cd C:\TFS\TerminalDashboard\external\terminal

# Load build environment
Import-Module .\tools\OpenConsole.psm1 -Force
Set-MsBuildDevEnvironment

# Build (Debug x64)
Invoke-OpenConsoleBuild /p:Platform=x64 /p:Configuration=Debug
```

**Expected output:**
```
Build succeeded.
    0 Warning(s)
    0 Error(s)
```

### Step 2: Deploy MSIX Package

```powershell
Push-Location .\src\cascadia\CascadiaPackage

& "C:\Program Files\Microsoft Visual Studio\18\Professional\Common7\IDE\DeployAppRecipe.exe" `
    bin\x64\Debug\CascadiaPackage.build.appxrecipe

Pop-Location
```

**Expected output:**
```
Deployment complete (0.3s)
```

### Step 3: Verify Deployment

```powershell
# Check package installed
Get-AppxPackage -Name "WindowsTerminalDev*"

# Should show:
# Name              : WindowsTerminalDev
# Publisher         : CN=Microsoft Corporation...
# Version           : 0.0.1.0
# InstallLocation   : C:\TFS\...\AppX
```

## Test Phase 2.5

### Quick Test: Query Pipe

**Terminal 1:**
```powershell
# Launch Windows Terminal Dev
start shell:AppsFolder\WindowsTerminalDev_8wekyb3d8bbwe!App
```

**Terminal 2:**
```powershell
cd C:\TFS\TerminalDashboard\external\terminal

# Test query pipe
$pipe = New-Object System.IO.Pipes.NamedPipeClientStream(".", "WindowsTerminal-Query", "InOut")
$pipe.Connect(5000)

Write-Host "✓ Connected to query pipe!" -ForegroundColor Green

$cmd = [System.Text.Encoding]::UTF8.GetBytes("GET_COUNT")
$pipe.Write($cmd, 0, $cmd.Length)
$pipe.Flush()

$response = New-Object byte[] 128
$read = $pipe.Read($response, 0, $response.Length)
$count = [System.Text.Encoding]::UTF8.GetString($response, 0, $read)

Write-Host "Active sessions: $count" -ForegroundColor Cyan

$pipe.Close()
```

**Expected output:**
```
✓ Connected to query pipe!
Active sessions: 1
```

### Full Test: Service Recovery

```powershell
cd C:\TFS\TerminalDashboard\external\terminal

# Run automated test
.\TestServiceRecovery.ps1
```

**The test will:**
1. Start notification listener
2. Prompt you to open 3 Windows Terminal tabs
3. Simulate service restart (stop listener)
4. Send RESEND_ALL query
5. Verify all sessions recovered

**Expected output:**
```
Step 1: Starting notification listener...
✓ Listener started

Step 2: Please open 3 Windows Terminal tabs
  Press ENTER when ready...
<you open 3 tabs>

✓ Received session ... (PID: 12345, Handle: 0x844)
✓ Received session ... (PID: 12346, Handle: 0x900)
✓ Received session ... (PID: 12347, Handle: 0xA00)

Step 3: Simulating service restart...
  Received 3 sessions before restart
✓ Service stopped (handles lost!)

Step 4: Restarting service (new listener)...
✓ New listener started

Step 5: Sending RESEND_ALL query to Windows Terminal...
  ✓ Connected to query pipe
  ✓ Sent RESEND_ALL command
  ✓ Response: OK

Step 6: Waiting for re-notifications...

Step 7: Checking recovered sessions...

Results:
========
  Sessions before restart:  3
  Sessions after restart:   3

✓ SUCCESS! All sessions recovered!

Phase 2.5 RESEND_ALL is working correctly! 🎉
```

## Troubleshooting

### Build Fails

**Error: "SessionManager.h not found"**

**Fix:** Make sure files were added to vcxproj:
```powershell
# Check vcxproj contains:
Select-String -Path src\cascadia\TerminalConnection\TerminalConnection.vcxproj -Pattern "SessionManager"

# Should show:
#   <ClCompile Include="SessionManager.cpp" />
#   <ClInclude Include="SessionManager.h" />
```

### Query Pipe Not Available

**Symptom:**
```
Exception calling 'Connect' with '1' argument(s): 'The system cannot find the file specified.'
```

**Causes:**
1. Windows Terminal not running
2. Query listener not started (App.cpp change missing)
3. Phase 2.5 not deployed

**Fix:**
```powershell
# 1. Verify Windows Terminal is running
Get-Process WindowsTerminal

# 2. Check deployment
Get-AppxPackage WindowsTerminalDev | Select-Object Name, Version, InstallLocation

# 3. Rebuild and redeploy
Invoke-OpenConsoleBuild /p:Platform=x64 /p:Configuration=Debug
Push-Location .\src\cascadia\CascadiaPackage
& "C:\Program Files\Microsoft Visual Studio\18\Professional\Common7\IDE\DeployAppRecipe.exe" bin\x64\Debug\CascadiaPackage.build.appxrecipe
Pop-Location

# 4. Close all Windows Terminal instances and restart
Get-Process WindowsTerminal | Stop-Process
start shell:AppsFolder\WindowsTerminalDev_8wekyb3d8bbwe!App
```

### RESEND_ALL Returns But No Notifications

**Symptom:**
```
Sessions before restart:  3
Sessions after restart:   0
```

**Causes:**
1. SessionManager not registering connections
2. Weak references expired
3. Timing issue

**Debug:**
```powershell
# Check if connections are registered
$pipe = New-Object System.IO.Pipes.NamedPipeClientStream(".", "WindowsTerminal-Query", "InOut")
$pipe.Connect(5000)
$cmd = [System.Text.Encoding]::UTF8.GetBytes("GET_COUNT")
$pipe.Write($cmd, 0, $cmd.Length)
$pipe.Flush()
$response = New-Object byte[] 128
$read = $pipe.Read($response, 0, $response.Length)
[System.Text.Encoding]::UTF8.GetString($response, 0, $read)
# Should match number of open tabs
$pipe.Close()
```

If count is 0, registration is failing. Check:
```cpp
// In ConptyConnection::Start() line ~478
SessionManager::RegisterConnection(winrt::make_self<ConptyConnection>(*this));
```

### Handles Still 0 After Recovery

**Symptom:**
```
✗ Received INVALID ConPTY pipe handle for PID 12345
```

**This is expected!** ConPTY handle duplication fails (HPCON limitation), but **pipe handle should be non-zero**:

```
Pipe Handle: 0x0000000000000844  ← Should be non-zero!
```

If pipe handle is also 0, check Phase 2 logging fix was applied (removed `LOG_IF_WIN32_BOOL_FALSE`).

## What's Next

### Phase 3: Terminal Dashboard Service Integration

Update Terminal Dashboard Service to use recovery on startup:

```csharp
// src/TerminalDashboard.Service/Services/WTNotificationListener.cs

protected override async Task ExecuteAsync(CancellationToken stoppingToken)
{
    // Phase 2.5: Recover existing sessions
    await RecoverExistingSessionsAsync(stoppingToken);

    // Listen for new notifications
    await ListenForNotificationsAsync(stoppingToken);
}
```

See `docs/Phase2.5-Service-Recovery.md` for full integration example.

### Phase 4: MX Creative Console Integration

Test that MX Creative Console can recover sessions after driver restart.

## Summary

**Phase 2.5 Complete! ✓**

Windows Terminal now supports:
- ✅ Session tracking (SessionManager)
- ✅ Query API (`\\.\pipe\WindowsTerminal-Query`)
- ✅ RESEND_ALL command
- ✅ Automatic handle re-duplication
- ✅ Service recovery on restart

**Next:** Integrate with Terminal Dashboard Service and test end-to-end recovery!
