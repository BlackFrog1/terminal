# Testing Phase 1 Terminal Dashboard Integration

## Quick Start

### 1. Build the Forked Windows Terminal

```powershell
# Open PowerShell in repository root
Import-Module .\tools\OpenConsole.psm1 -Force
Set-MsBuildDevEnvironment
Invoke-OpenConsoleBuild /p:Platform=x64 /p:Configuration=Debug
```

Build output location: `.\bin\x64\Debug\WindowsTerminal.exe`

### 2. Test with PowerShell Listener

**Terminal 1 - Start Listener:**
```powershell
.\TestListener.ps1
```

Expected output:
```
Terminal Dashboard Notification Test Listener
=============================================

Creating named pipe: \\.\pipe\TerminalDashboard
Pipe created successfully!

Waiting for Windows Terminal to connect...
(Launch WindowsTerminal.exe from bin\x64\Debug\)
```

**Terminal 2 - Launch Forked WT:**
```powershell
.\bin\x64\Debug\WindowsTerminal.exe
```

**Expected Result in Terminal 1:**
```
Connection received! Reading notification...

  Protocol Version: 1
  Process ID:       12345
  Session ID:       a1b2c3d4-e5f6-7890-abcd-ef1234567890
  Commandline Len:  15 chars
  Commandline:      pwsh.exe -NoLogo

✓ Notification received successfully!

Process verification:
  Name:             pwsh
  Path:             C:\Program Files\PowerShell\7\pwsh.exe
  Start Time:       6/22/2026 10:45:30 AM

Test completed successfully! 🎉
```

## Test Scenarios

### Test 1: Service Running (Happy Path)
- ✅ Start TestListener.ps1
- ✅ Launch WindowsTerminal.exe
- ✅ Verify notification received
- ✅ Verify PID matches running process
- ✅ Verify commandline is correct

### Test 2: Service Not Running (Graceful Failure)
- ✅ Do NOT start TestListener.ps1
- ✅ Launch WindowsTerminal.exe
- ✅ Verify WT starts normally (no errors)
- ✅ Verify WT is fully functional
- ✅ Open tabs, run commands, etc.
- ✅ No crashes, no hangs, no errors

### Test 3: Multiple Sessions
- ✅ Start TestListener.ps1
- ✅ Launch WindowsTerminal.exe
- ✅ Open multiple tabs (Ctrl+Shift+T)
- ✅ Verify each tab triggers a notification
- ✅ Verify each has unique session GUID
- ✅ Verify PIDs are different

### Test 4: Different Profiles
- ✅ Start TestListener.ps1
- ✅ Launch WT with PowerShell profile
- ✅ Verify notification
- ✅ Open new tab with CMD profile
- ✅ Verify notification shows "cmd.exe"
- ✅ Open new tab with WSL profile
- ✅ Verify notification shows "wsl.exe"

## Validation Checklist

- [ ] Build completes without errors
- [ ] WindowsTerminal.exe runs normally
- [ ] TestListener.ps1 receives notifications
- [ ] Message format is correct (version=1)
- [ ] PID matches actual process
- [ ] Session GUID is valid
- [ ] Commandline is accurate
- [ ] No errors when service not running
- [ ] No performance degradation
- [ ] No memory leaks (check Task Manager)

## Troubleshooting

### Build Fails
```powershell
# Clean and rebuild
dotnet clean
Invoke-OpenConsoleBuild /p:Platform=x64 /p:Configuration=Debug
```

### TestListener.ps1 Doesn't Receive Notification
1. Check pipe name is correct: `\\.\pipe\TerminalDashboard`
2. Check TestListener is running BEFORE launching WT
3. Check no firewall/antivirus blocking named pipes
4. Check you're running the forked WT from `bin\x64\Debug\`

### Windows Terminal Crashes
1. Check build completed successfully
2. Check all dependencies present
3. Run from Visual Studio debugger for crash details
4. Check Windows Event Viewer for crash logs

### "Access Denied" on Named Pipe
- Named pipes are user-scoped - run both TestListener and WT as same user
- Don't run one elevated and one non-elevated

## Performance Testing

### Startup Time Impact

**Measure WT startup with/without hook:**

```powershell
# Without hook (stock WT)
Measure-Command { Start-Process "wt.exe" -Wait -ArgumentList "exit" }

# With hook (forked WT)
Measure-Command { Start-Process ".\bin\x64\Debug\WindowsTerminal.exe" -Wait -ArgumentList "exit" }
```

Expected: <10ms difference (typically <1ms)

### Memory Impact

```powershell
# Check memory before/after notification
$proc = Get-Process WindowsTerminal
$proc.WorkingSet64 / 1MB  # Memory in MB
```

Expected: <1MB difference

## Next Steps After Successful Testing

1. **Integrate with Terminal Dashboard Service**
   - Replace TestListener.ps1 with real service
   - Implement `WTNotificationListener` background service
   - Register sessions with `BurritoSessionManager`

2. **Test Service Integration**
   - Start Terminal Dashboard Service
   - Launch multiple WT instances
   - Verify sessions appear in Dashboard
   - Test MX Creative Console control

3. **Consider Phase 1B: Queryable Pipe**
   - Add session registry in WindowEmperor
   - Expose query endpoint
   - Test late discovery (service starts after WT)

4. **Plan Phase 2: Handle Duplication**
   - Design handle sharing protocol
   - Implement DUPLICATE_HANDLE request
   - Test I/O control of visible sessions

## Success Criteria

✅ **Phase 1 Complete When:**
- Build succeeds without errors
- Notifications received correctly
- No impact when service not running
- Message format validated
- All test scenarios pass
- No performance degradation
- Ready for service integration
