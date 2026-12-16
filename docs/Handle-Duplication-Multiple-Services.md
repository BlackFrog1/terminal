# Duplicating Pipe Handle to Multiple Services

## Overview

The ConPTY pipe handle (`_pipe`) can be duplicated multiple times to multiple processes. Each duplication creates a new handle value in the target process, but all handles reference the same kernel pipe object.

## Kernel Object Model

```
┌─────────────────────────────────────────────────┐
│ Kernel: Anonymous Pipe Object (ID: 0x12345678)  │
│                                                   │
│ Reference Count: 5                                │
│                                                   │
│ Handles pointing to this object:                 │
│   - WindowsTerminal.exe    → 0xABC               │
│   - OpenConsole.exe        → 0x100               │
│   - TerminalDashboard.svc  → 0x844               │
│   - MonitoringService.exe  → 0x200               │
│   - LoggingService.exe     → 0x300               │
│                                                   │
│ [Pipe Buffer]                                    │
│ [Read Position]                                  │
│ [Write Position]                                 │
└─────────────────────────────────────────────────┘
```

## Code: Duplicate to Multiple Services

### Modify _NotifyTerminalDashboard()

```cpp
void ConptyConnection::_NotifyTerminalDashboard() noexcept
try
{
    // Skip handoff connections
    if (_startupInfo.title.size() > 0) return;

    // Service 1: Terminal Dashboard
    _NotifyService(L"\\\\.\\pipe\\TerminalDashboard");

    // Service 2: MX Creative Console
    _NotifyService(L"\\\\.\\pipe\\MXCreativeConsole");

    // Service 3: Monitoring/Logging (optional)
    _NotifyService(L"\\\\.\\pipe\\TerminalMonitoring");
}
CATCH_LOG();

void ConptyConnection::_NotifyService(const wchar_t* pipeName) noexcept
try
{
    // Open pipe
    wil::unique_hfile pipe{ CreateFileW(
        pipeName,
        GENERIC_WRITE, 0, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr) };

    if (!pipe) return;  // Service not running - OK

    // Discover service PID
    ULONG servicePid = 0;
    if (!GetNamedPipeServerProcessId(pipe.get(), &servicePid))
        return;

    // Open service process for handle duplication
    wil::unique_handle hServiceProcess{ OpenProcess(
        PROCESS_DUP_HANDLE, FALSE, servicePid) };

    if (!hServiceProcess)
        return;

    // Duplicate pipe handle
    uint64_t dupPipeHandle = 0;
    HANDLE hDupPipe = nullptr;
    if (DuplicateHandle(GetCurrentProcess(), _pipe.get(),
        hServiceProcess.get(), &hDupPipe,
        0, FALSE, DUPLICATE_SAME_ACCESS))
    {
        dupPipeHandle = reinterpret_cast<uint64_t>(hDupPipe);
    }

    // Build message (version 2)
    const auto cmdline = _commandline.c_str();
    const auto cmdlineLen = static_cast<uint32_t>(_commandline.size());
    const auto messageSize = sizeof(uint32_t) * 3 + sizeof(GUID) +
                             sizeof(uint64_t) * 2 + (cmdlineLen + 1) * sizeof(wchar_t);

    std::vector<uint8_t> buffer(messageSize);
    auto ptr = buffer.data();

    *reinterpret_cast<uint32_t*>(ptr) = 2;  // Version 2
    ptr += sizeof(uint32_t);

    *reinterpret_cast<uint32_t*>(ptr) = _piClient.dwProcessId;
    ptr += sizeof(uint32_t);

    *reinterpret_cast<GUID*>(ptr) = _sessionId;
    ptr += sizeof(GUID);

    *reinterpret_cast<uint32_t*>(ptr) = cmdlineLen + 1;
    ptr += sizeof(uint32_t);

    *reinterpret_cast<uint64_t*>(ptr) = 0;  // ConPTY handle (always 0)
    ptr += sizeof(uint64_t);

    *reinterpret_cast<uint64_t*>(ptr) = dupPipeHandle;
    ptr += sizeof(uint64_t);

    memcpy(ptr, cmdline, (cmdlineLen + 1) * sizeof(wchar_t));

    // Send notification
    DWORD written;
    WriteFile(pipe.get(), buffer.data(), static_cast<DWORD>(buffer.size()), &written, nullptr);
}
CATCH_LOG();
```

## Multi-Service Architecture

### Service 1: Terminal Dashboard (Main Control)

```csharp
// TerminalDashboard.Service
public class WTSessionManager
{
    private Dictionary<Guid, SessionControl> _sessions = new();

    public void OnNotification(WTSessionNotification notif)
    {
        var control = new SessionControl(notif.PipeHandle);
        _sessions[notif.SessionId] = control;

        // Can send commands to visible terminal
        control.SendCommand("echo Session registered");
    }
}
```

### Service 2: MX Creative Console (Hardware Control)

```csharp
// MXCreativeConsole.Service
public class HardwareController
{
    private Dictionary<Guid, IntPtr> _sessionPipes = new();

    public void OnNotification(WTSessionNotification notif)
    {
        _sessionPipes[notif.SessionId] = new IntPtr((long)notif.PipeHandle);

        // Button press → send command
        OnButtonPress((sessionId) =>
        {
            var pipe = _sessionPipes[sessionId];
            SendCommand(pipe, "git status");
        });
    }
}
```

### Service 3: Monitoring (Read-Only)

```csharp
// MonitoringService.exe
public class TerminalMonitor
{
    public void OnNotification(WTSessionNotification notif)
    {
        // Read-only monitoring
        Task.Run(() => MonitorSession(notif.PipeHandle, notif.SessionId));
    }

    private async Task MonitorSession(ulong pipeHandle, Guid sessionId)
    {
        var pipe = new IntPtr((long)pipeHandle);
        var buffer = new byte[4096];

        while (true)
        {
            uint read;
            if (ReadFile(pipe, buffer, 4096, out read, IntPtr.Zero))
            {
                var output = Encoding.UTF8.GetString(buffer, 0, (int)read);
                _logger.LogInformation("Session {SessionId}: {Output}", sessionId, output);
            }
            else
            {
                // Pipe closed
                break;
            }
        }
    }
}
```

## Handle Reference Counting

### Lifetime Example

```
1. WindowsTerminal creates pipe
   → Ref count = 1 (WT has handle 0xABC)

2. CreatePseudoConsole() gives handle to OpenConsole
   → Ref count = 2 (OC has handle 0x100)

3. DuplicateHandle to Service 1
   → Ref count = 3 (S1 has handle 0x844)

4. DuplicateHandle to Service 2
   → Ref count = 4 (S2 has handle 0x200)

5. DuplicateHandle to Service 3
   → Ref count = 5 (S3 has handle 0x300)

6. Service 1 calls CloseHandle(0x844)
   → Ref count = 4 ✓ Still alive!

7. User closes tab → WT calls CloseHandle(0xABC)
   → Ref count = 3 ✓ Still alive!

8. OpenConsole.exe exits → kernel closes 0x100
   → Ref count = 2 ✓ Still alive!

9. Service 2 closes handle 0x200
   → Ref count = 1 ✓ Still alive!

10. Service 3 closes handle 0x300
    → Ref count = 0 → PIPE DESTROYED ❌
    → All operations on this pipe now fail with ERROR_INVALID_HANDLE
```

## Re-notification Support

### Add Public API to ConptyConnection

```cpp
// ConptyConnection.h
class ConptyConnection
{
public:
    // ... existing methods ...

    // NEW: Allow external re-notification
    void ResendSessionNotification() noexcept;
};

// ConptyConnection.cpp
void ConptyConnection::ResendSessionNotification() noexcept
{
    // Re-send notification to all registered services
    _NotifyTerminalDashboard();
}
```

### Windows Terminal API Extension

```cpp
// TerminalCore.idl
interface ITerminalSession
{
    void ResendNotification();
}

// Usage:
// When user starts MX Creative Console:
foreach (var session in allSessions)
{
    session.ResendNotification();
}
```

## Security Considerations

### Permission Requirements

- `OpenProcess(PROCESS_DUP_HANDLE)` requires:
  - Same user account (most common)
  - Or administrator privileges
  - Or SYSTEM account

### Validation

```cpp
// Verify target process is legitimate
HANDLE hClient = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, servicePid);
if (hClient)
{
    wchar_t exePath[MAX_PATH];
    GetModuleFileNameEx(hClient, NULL, exePath, MAX_PATH);

    // Only duplicate to known services
    if (wcsstr(exePath, L"TerminalDashboard.Service.exe") ||
        wcsstr(exePath, L"MXCreativeConsole.exe"))
    {
        // OK to duplicate
    }
    else
    {
        // Reject
        return;
    }

    CloseHandle(hClient);
}
```

## Race Conditions: Multiple Readers

### Problem

If multiple services call `ReadFile()` on the same pipe:

```
Pipe contains: "hello world\n"

Service 1: ReadFile(4096) → might get "hello"
Service 2: ReadFile(4096) → might get " world\n"

Data is split! ❌
```

### Solution 1: Designate One Reader

```
- Service 1: Main control (read/write)
- Service 2: Write-only (send commands)
- Service 3: Write-only (send commands)

Only Service 1 reads output ✓
```

### Solution 2: Duplicate Input and Output Separately

```cpp
// Duplicate input pipe (write-only)
DuplicateHandle(..., _pipe.get(), ...);        // For sending commands

// Duplicate output pipe (read-only) - need to add to Phase 2
DuplicateHandle(..., _hOutputReadSide.get(), ...);  // For reading output

// Give Service 1: both input + output
// Give Service 2: input only
// Give Service 3: input only
```

## Testing Multiple Duplications

### PowerShell Test Script

```powershell
# TestMultipleServices.ps1

# Start 3 listeners in background jobs
$job1 = Start-Job -ScriptBlock {
    $pipe = New-Object System.IO.Pipes.NamedPipeServerStream("TerminalDashboard", 'In')
    $pipe.WaitForConnection()
    $reader = New-Object System.IO.BinaryReader($pipe)
    $version = $reader.ReadUInt32()
    $pipeHandle = $reader.ReadUInt64()
    Write-Output "Service 1 got handle: 0x$($pipeHandle.ToString('X'))"
    $pipe.Close()
}

$job2 = Start-Job -ScriptBlock {
    $pipe = New-Object System.IO.Pipes.NamedPipeServerStream("MXCreativeConsole", 'In')
    $pipe.WaitForConnection()
    $reader = New-Object System.IO.BinaryReader($pipe)
    $version = $reader.ReadUInt32()
    $pipeHandle = $reader.ReadUInt64()
    Write-Output "Service 2 got handle: 0x$($pipeHandle.ToString('X'))"
    $pipe.Close()
}

$job3 = Start-Job -ScriptBlock {
    $pipe = New-Object System.IO.Pipes.NamedPipeServerStream("TerminalMonitoring", 'In')
    $pipe.WaitForConnection()
    $reader = New-Object System.IO.BinaryReader($pipe)
    $version = $reader.ReadUInt32()
    $pipeHandle = $reader.ReadUInt64()
    Write-Output "Service 3 got handle: 0x$($pipeHandle.ToString('X'))"
    $pipe.Close()
}

Write-Host "Waiting for Windows Terminal to connect..."
Write-Host "Launch: start shell:AppsFolder\WindowsTerminalDev_8wekyb3d8bbwe!App"

# Wait for all jobs
Wait-Job $job1, $job2, $job3

# Show results
Receive-Job $job1
Receive-Job $job2
Receive-Job $job3

# Expected output:
# Service 1 got handle: 0x844
# Service 2 got handle: 0x900
# Service 3 got handle: 0xA00
# (Different handle values, same pipe!)
```

## Summary

**Yes, you can duplicate the pipe handle multiple times!**

✅ Each duplication creates a new handle value
✅ All handles point to the same kernel pipe object
✅ Multiple services can write commands simultaneously
✅ One reader should consume output (to avoid splitting)
✅ Pipe stays alive until ALL handles are closed
✅ Reference counting prevents premature destruction

**Best Practice:**
- Main service: read + write (full control)
- Secondary services: write-only (send commands)
- Monitoring service: read-only (separate output pipe)
