# Testing Phase 2: Handle Duplication

## What Phase 2 Adds

Phase 2 extends the notification to include **duplicated handles**, enabling Terminal Dashboard Service to perform I/O operations on visible terminal sessions.

### Phase 1 vs Phase 2

| Feature | Phase 1 | Phase 2 |
|---------|---------|---------|
| Protocol Version | 1 | 2 |
| Process ID | ✅ | ✅ |
| Session GUID | ✅ | ✅ |
| Commandline | ✅ | ✅ |
| **ConPTY Handle** | ❌ | ✅ NEW |
| **Pipe Handle** | ❌ | ✅ NEW |
| **Write to stdin** | ❌ | ✅ |
| **Read from stdout** | ❌ | ✅ |

## Testing Phase 2

### Test 1: Verify Handle Duplication

**Terminal 1:**
```powershell
cd C:\TFS\TerminalDashboard\external\terminal
.\TestListener.ps1
```

**Terminal 2:**
```powershell
start shell:AppsFolder\WindowsTerminalDev_8wekyb3d8bbwe!App
```

**Expected Output:**
```
Terminal Dashboard Notification Test Listener
=============================================

Creating named pipe: \\.\pipe\TerminalDashboard
Pipe created successfully!

Waiting for Windows Terminal to connect...

Connection received! Reading notification...

  Protocol Version: 2                           <-- Phase 2!
  Process ID:       12345
  Session ID:       a14a7d0a-0f8b-47c8-ba12-98f482c5925d
  Commandline Len:  41 chars
  ConPTY Handle:    0x00000000000001A4          <-- NEW!
  Pipe Handle:      0x00000000000001B8          <-- NEW!
  ✓ Handles duplicated successfully!            <-- NEW!
  Commandline:      "C:\Program Files\PowerShell\7\pwsh.exe"

✓ Notification received successfully!

Process verification:
  Name:             pwsh
  Path:             C:\Program Files\PowerShell\7\pwsh.exe
  Start Time:       06/22/2026 12:00:00

Test completed successfully! 🎉
```

### Success Criteria

✅ Protocol Version = **2**
✅ ConPTY Handle **NOT zero** (e.g., 0x1A4)
✅ Pipe Handle **NOT zero** (e.g., 0x1B8)
✅ "Handles duplicated successfully!" message

### Test 2: Verify Handles Are Valid

The TestListener receives handle values, but they're only valid in the TestListener process (PowerShell).

To truly verify, we need Terminal Dashboard Service to:
1. Receive the handles
2. Use them to write to stdin
3. See the command execute in the visible terminal

## Next Steps: Terminal Dashboard Service Integration

### C# Code to Receive Phase 2 Notification

```csharp
// In TerminalDashboard.Service/WindowsTerminalIntegration/WTNotificationListener.cs

public class WTSessionNotification
{
    public uint Version { get; set; }
    public uint ProcessId { get; set; }
    public Guid SessionId { get; set; }
    public string Commandline { get; set; } = "";

    // Phase 2: Handle values (duplicated into our process)
    public ulong ConPtyHandle { get; set; }  // NEW
    public ulong PipeHandle { get; set; }    // NEW
}

private async Task<WTSessionNotification?> ReadNotificationAsync(
    NamedPipeServerStream pipe,
    CancellationToken ct)
{
    using var reader = new BinaryReader(pipe, System.Text.Encoding.Unicode, leaveOpen: true);

    // Read version
    var version = reader.ReadUInt32();
    if (version < 1 || version > 2)
    {
        _logger.LogWarning("Unknown notification version: {Version}", version);
        return null;
    }

    var processId = reader.ReadUInt32();
    var sessionIdBytes = reader.ReadBytes(16);
    var sessionId = new Guid(sessionIdBytes);
    var commandlineLength = reader.ReadUInt32();

    // Phase 2: Read handles if version >= 2
    ulong conptyHandle = 0;
    ulong pipeHandle = 0;
    if (version >= 2)
    {
        conptyHandle = reader.ReadUInt64();
        pipeHandle = reader.ReadUInt64();

        if (conptyHandle != 0 && pipeHandle != 0)
        {
            _logger.LogInformation("Phase 2: Received handles ConPTY=0x{ConPTY:X}, Pipe=0x{Pipe:X}",
                conptyHandle, pipeHandle);
        }
        else
        {
            _logger.LogWarning("Phase 2: Handle duplication failed");
        }
    }

    var commandlineBytes = reader.ReadBytes((int)commandlineLength * 2);
    var commandline = System.Text.Encoding.Unicode.GetString(commandlineBytes).TrimEnd('\0');

    return new WTSessionNotification
    {
        Version = version,
        ProcessId = processId,
        SessionId = sessionId,
        Commandline = commandline,
        ConPtyHandle = conptyHandle,  // NEW
        PipeHandle = pipeHandle       // NEW
    };
}
```

### Using the Handles for I/O

```csharp
// In TerminalDashboard.Service or TerminalDashboard.Core

[DllImport("kernel32.dll", SetLastError = true)]
static extern bool WriteFile(
    IntPtr hFile,
    byte[] lpBuffer,
    uint nNumberOfBytesToWrite,
    out uint lpNumberOfBytesWritten,
    IntPtr lpOverlapped);

[DllImport("kernel32.dll", SetLastError = true)]
static extern bool ReadFile(
    IntPtr hFile,
    byte[] lpBuffer,
    uint nNumberOfBytesToRead,
    out uint lpNumberOfBytesRead,
    IntPtr lpOverlapped);

public class VisibleConPtySession
{
    private readonly IntPtr _pipeHandle;

    public VisibleConPtySession(ulong pipeHandle)
    {
        _pipeHandle = new IntPtr((long)pipeHandle);
    }

    public bool SendCommand(string command)
    {
        if (_pipeHandle == IntPtr.Zero)
            return false;

        var bytes = Encoding.UTF8.GetBytes(command + "\r\n");
        uint written;

        return WriteFile(_pipeHandle, bytes, (uint)bytes.Length, out written, IntPtr.Zero);
    }

    public string? ReadOutput(int maxBytes = 4096)
    {
        if (_pipeHandle == IntPtr.Zero)
            return null;

        var buffer = new byte[maxBytes];
        uint read;

        if (ReadFile(_pipeHandle, buffer, (uint)maxBytes, out read, IntPtr.Zero))
        {
            return Encoding.UTF8.GetString(buffer, 0, (int)read);
        }

        return null;
    }
}

// Usage in BurritoSessionManager:
var session = new VisibleConPtySession(notification.PipeHandle);
session.SendCommand("git status");  // Executes in visible terminal! ✅
```

## Troubleshooting

### Handles Are Zero

**Symptoms:**
```
ConPTY Handle:    0x0000000000000000
Pipe Handle:      0x0000000000000000
⚠ Warning: Handle duplication failed!
```

**Causes:**
1. Service PID discovery failed (GetNamedPipeServerProcessId returned 0)
2. OpenProcess(PROCESS_DUP_HANDLE) failed (permission denied)
3. DuplicateHandle() failed

**Debug:**
- Check Windows Event Viewer for access denied errors
- Ensure service and Windows Terminal run as same user
- Check if antivirus is blocking handle duplication

### Protocol Version Still Shows 1

**Symptom:**
```
Protocol Version: 1
```

**Cause:** Old binaries still deployed

**Fix:**
```powershell
# Rebuild and redeploy
Import-Module .\tools\OpenConsole.psm1 -Force
Set-MsBuildDevEnvironment
Invoke-OpenConsoleBuild /p:Platform=x64 /p:Configuration=Debug

# Redeploy
Push-Location .\src\cascadia\CascadiaPackage
& "C:\Program Files\Microsoft Visual Studio\18\Professional\Common7\IDE\DeployAppRecipe.exe" bin\x64\Debug\CascadiaPackage.build.appxrecipe
Pop-Location

# Close all Windows Terminal instances
Get-Process WindowsTerminal -ErrorAction SilentlyContinue | Stop-Process

# Restart TestListener and Windows Terminal
```

### Can Receive Handles But Cannot Write

**Symptom:**
- Handles are non-zero
- WriteFile() returns false
- GetLastError() = 6 (ERROR_INVALID_HANDLE)

**Cause:** Handles are valid in the receiving process but the pipe might be closed or the handle type is wrong

**Verify:**
```csharp
// Check handle validity
var handleInfo = GetHandleInformation(_pipeHandle, out uint flags);
if (!handleInfo) {
    _logger.LogError("Handle is invalid: {Error}", Marshal.GetLastWin32Error());
}
```

## Security Notes

### Phase 2 Security Model

- **Discovery:** Uses `GetNamedPipeServerProcessId()` - only after service connects
- **Duplication:** Requires `PROCESS_DUP_HANDLE` permission
- **Target:** Duplicates to the process that connected to our pipe
- **Safe:** Cannot be exploited by random processes (they must connect to the pipe first)

### Future Hardening

For production, add validation:
```cpp
// Verify client is Terminal Dashboard Service
HANDLE hClient = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, servicePid);
wchar_t clientPath[MAX_PATH];
GetModuleFileNameEx(hClient, NULL, clientPath, MAX_PATH);

if (wcsstr(clientPath, L"TerminalDashboard.Service.exe") == NULL) {
    // Not our service - don't duplicate handles!
    return;
}
```

## Success Criteria

### Phase 2 Complete When:

- ✅ Protocol version = 2
- ✅ ConPTY handle != 0
- ✅ Pipe handle != 0
- ✅ Terminal Dashboard Service receives handles
- ✅ Service can write to stdin using handle
- ✅ Command executes in visible terminal
- ✅ Service can read from stdout using handle
- ✅ MX Creative Console sends commands successfully

**Current Status After This Build:** Ready for service integration testing!
