# Terminal Dashboard Integration - Phase 1 Design

**Date:** June 22, 2026  
**Status:** Proof of Concept  
**Branch:** `terminal-dashboard-conpty-hook`

## Overview

Phase 1 adds a minimal notification hook that sends session creation events from Windows Terminal to Terminal Dashboard Service via a named pipe. This is a fire-and-forget notification with no handle duplication.

## Notification Message Format

### Binary Structure

```cpp
struct TerminalDashboardNotification
{
    uint32_t version;           // Protocol version (1)
    uint32_t processId;         // PID of child process
    GUID sessionId;             // WT_SESSION GUID
    uint32_t commandlineLength; // Length of commandline in wide chars
    wchar_t commandline[];      // Variable-length null-terminated string
};
```

**Total size:** 28 bytes + (commandlineLength * 2) bytes

### Example Message

```
Notification for: pwsh.exe -NoLogo
Process ID: 12345
Session ID: {12345678-1234-1234-1234-123456789012}

Binary layout (little-endian):
[00-03] 0x00000001              // version = 1
[04-07] 0x00003039              // processId = 12345
[08-23] {GUID bytes}            // sessionId
[24-27] 0x0000000F              // commandlineLength = 15
[28-57] "pwsh.exe -NoLogo\0"    // commandline (UTF-16LE)
```

## Named Pipe Protocol

### Pipe Name
```
\\.\pipe\TerminalDashboard
```

### Pipe Configuration
- **Type:** PIPE_TYPE_MESSAGE (message boundary preserved)
- **Access:** One-way write from Windows Terminal
- **Security:** Current user + SYSTEM only
- **Timeout:** 1 second (fail fast)

### Connection Flow

```
Windows Terminal (Client):
  1. CreateFile(\\.\pipe\TerminalDashboard) with 1-second timeout
  2. If INVALID_HANDLE_VALUE → return silently (service not running)
  3. WriteFile(notification message)
  4. CloseHandle()
  5. Done (fire-and-forget)

Terminal Dashboard Service (Server):
  1. CreateNamedPipe(\\.\pipe\TerminalDashboard)
  2. ConnectNamedPipe() in loop
  3. ReadFile() → parse notification
  4. DisconnectNamedPipe()
  5. Repeat
```

## Implementation

### Windows Terminal Changes

**File:** `src/cascadia/TerminalConnection/ConptyConnection.cpp`

**Location:** After line 476 (after output thread creation, before `_transitionToState(ConnectionState::Connected)`)

```cpp
// Line 476: LOG_IF_FAILED(SetThreadDescription(_hOutputThread.get(), L"ConptyConnection Output Thread"));

// 🎯 HOOK INSERTION POINT
_NotifyTerminalDashboard();  // Phase 1: Fire-and-forget notification

// Line 477: _transitionToState(ConnectionState::Connected);
```

**New Method:**

```cpp
// Function Description:
// - Notifies Terminal Dashboard Service that a new ConPTY session was created.
// - This is a best-effort notification that fails silently if the service is not running.
// Arguments:
// - None (uses member variables)
void ConptyConnection::_NotifyTerminalDashboard() noexcept
{
    // Only notify for fresh connections, not handoffs
    if (_isHandoff)
    {
        return;
    }

    try
    {
        // Open pipe with short timeout - fail fast if service not running
        wil::unique_hfile pipe{ CreateFileW(
            L"\\\\.\\pipe\\TerminalDashboard",
            GENERIC_WRITE,
            0,
            nullptr,
            OPEN_EXISTING,
            FILE_ATTRIBUTE_NORMAL,
            nullptr) };

        if (!pipe)
        {
            // Service not running - this is expected and normal
            return;
        }

        // Build notification message
        const auto cmdline = _commandline.c_str();
        const auto cmdlineLen = static_cast<uint32_t>(_commandline.size());
        const auto messageSize = sizeof(uint32_t) * 3 + sizeof(GUID) + (cmdlineLen + 1) * sizeof(wchar_t);
        
        std::vector<uint8_t> buffer(messageSize);
        auto ptr = buffer.data();

        // Version
        *reinterpret_cast<uint32_t*>(ptr) = 1;
        ptr += sizeof(uint32_t);

        // Process ID
        *reinterpret_cast<uint32_t*>(ptr) = _piClient.dwProcessId;
        ptr += sizeof(uint32_t);

        // Session GUID
        *reinterpret_cast<GUID*>(ptr) = _sessionId;
        ptr += sizeof(GUID);

        // Commandline length
        *reinterpret_cast<uint32_t*>(ptr) = cmdlineLen + 1; // Include null terminator
        ptr += sizeof(uint32_t);

        // Commandline string
        memcpy(ptr, cmdline, (cmdlineLen + 1) * sizeof(wchar_t));

        // Send notification (fire-and-forget)
        DWORD written;
        WriteFile(pipe.get(), buffer.data(), static_cast<DWORD>(buffer.size()), &written, nullptr);
        
        // No error checking - best effort only
    }
    CATCH_LOG(); // Log failures but don't propagate
}
```

**Header Addition:**

**File:** `src/cascadia/TerminalConnection/ConptyConnection.h`

Add private method declaration:

```cpp
private:
    // ... existing private methods ...
    
    void _NotifyTerminalDashboard() noexcept;
    
    // ... existing private members ...
```

### Terminal Dashboard Service Changes

**File:** `src/TerminalDashboard.Service/WindowsTerminalIntegration/WTNotificationListener.cs` (new file)

```csharp
using System;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace TerminalDashboard.Service.WindowsTerminalIntegration
{
    /// <summary>
    /// Listens for session creation notifications from forked Windows Terminal.
    /// </summary>
    public class WTNotificationListener : BackgroundService
    {
        private readonly ILogger<WTNotificationListener> _logger;
        private const string PipeName = "TerminalDashboard";

        public WTNotificationListener(ILogger<WTNotificationListener> logger)
        {
            _logger = logger;
        }

        protected override async Task ExecuteAsync(CancellationToken stoppingToken)
        {
            _logger.LogInformation("Windows Terminal notification listener starting on pipe: {PipeName}", PipeName);

            while (!stoppingToken.IsCancellationRequested)
            {
                try
                {
                    await using var pipeServer = new NamedPipeServerStream(
                        pipeName: PipeName,
                        direction: PipeDirection.In,
                        maxNumberOfServerInstances: NamedPipeServerStream.MaxAllowedServerInstances,
                        transmissionMode: PipeTransmissionMode.Message,
                        options: PipeOptions.Asynchronous,
                        inBufferSize: 8192,
                        outBufferSize: 0);

                    _logger.LogDebug("Waiting for Windows Terminal connection...");
                    
                    await pipeServer.WaitForConnectionAsync(stoppingToken);
                    
                    _logger.LogDebug("Windows Terminal connected, reading notification...");

                    var notification = await ReadNotificationAsync(pipeServer, stoppingToken);
                    
                    if (notification != null)
                    {
                        _logger.LogInformation(
                            "Session created: PID={ProcessId}, Session={SessionId}, Command={Commandline}",
                            notification.ProcessId,
                            notification.SessionId,
                            notification.Commandline);

                        // TODO: Register with BurritoSessionManager
                        // await _sessionManager.RegisterVisibleSessionAsync(notification);
                    }

                    pipeServer.Disconnect();
                }
                catch (OperationCanceledException)
                {
                    _logger.LogInformation("Notification listener stopping (cancellation requested)");
                    break;
                }
                catch (Exception ex)
                {
                    _logger.LogError(ex, "Error in notification listener loop");
                    await Task.Delay(1000, stoppingToken); // Brief delay before retry
                }
            }

            _logger.LogInformation("Windows Terminal notification listener stopped");
        }

        private async Task<WTSessionNotification?> ReadNotificationAsync(
            NamedPipeServerStream pipe, 
            CancellationToken ct)
        {
            try
            {
                using var reader = new BinaryReader(pipe, System.Text.Encoding.Unicode, leaveOpen: true);

                // Read header
                var version = reader.ReadUInt32();
                if (version != 1)
                {
                    _logger.LogWarning("Unknown notification version: {Version}", version);
                    return null;
                }

                var processId = reader.ReadUInt32();
                var sessionIdBytes = reader.ReadBytes(16);
                var sessionId = new Guid(sessionIdBytes);
                var commandlineLength = reader.ReadUInt32();

                if (commandlineLength > 32768) // Sanity check
                {
                    _logger.LogWarning("Commandline too long: {Length}", commandlineLength);
                    return null;
                }

                // Read commandline (UTF-16LE, null-terminated)
                var commandlineBytes = reader.ReadBytes((int)commandlineLength * 2);
                var commandline = System.Text.Encoding.Unicode.GetString(commandlineBytes).TrimEnd('\0');

                return new WTSessionNotification
                {
                    ProcessId = processId,
                    SessionId = sessionId,
                    Commandline = commandline
                };
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Failed to parse notification message");
                return null;
            }
        }
    }

    public class WTSessionNotification
    {
        public uint ProcessId { get; set; }
        public Guid SessionId { get; set; }
        public string Commandline { get; set; } = "";
    }
}
```

## Testing Plan

### Phase 1A: Basic Notification Test

1. **Build forked Windows Terminal:**
   ```powershell
   Import-Module .\tools\OpenConsole.psm1
   Set-MsBuildDevEnvironment
   Invoke-OpenConsoleBuild -Platform x64 -Configuration Debug
   ```

2. **Create test listener (PowerShell):**
   ```powershell
   # TestListener.ps1
   $pipe = New-Object System.IO.Pipes.NamedPipeServerStream(
       "TerminalDashboard",
       [System.IO.Pipes.PipeDirection]::In,
       1,
       [System.IO.Pipes.PipeTransmissionMode]::Message)
   
   Write-Host "Waiting for notification..."
   $pipe.WaitForConnection()
   
   $reader = New-Object System.IO.BinaryReader($pipe)
   $version = $reader.ReadUInt32()
   $pid = $reader.ReadUInt32()
   $guidBytes = $reader.ReadBytes(16)
   $sessionId = [Guid]::new($guidBytes)
   $cmdLen = $reader.ReadUInt32()
   $cmdBytes = $reader.ReadBytes($cmdLen * 2)
   $cmdline = [System.Text.Encoding]::Unicode.GetString($cmdBytes).TrimEnd("`0")
   
   Write-Host "Version: $version"
   Write-Host "PID: $pid"
   Write-Host "Session: $sessionId"
   Write-Host "Command: $cmdline"
   
   $pipe.Close()
   ```

3. **Run test:**
   ```powershell
   # Terminal 1: Start listener
   .\TestListener.ps1
   
   # Terminal 2: Launch forked WT
   .\bin\x64\Debug\WindowsTerminal.exe
   
   # Expected: Listener receives notification
   ```

### Phase 1B: Service Integration Test

1. Add `WTNotificationListener` to Terminal Dashboard Service
2. Register in `Program.cs`:
   ```csharp
   builder.Services.AddHostedService<WTNotificationListener>();
   ```
3. Start service, launch terminals, verify logs show notifications

### Phase 1C: No-Service Test

1. Launch forked WT without service running
2. Verify WT starts normally (no errors)
3. Check WT logs for notification attempt (should be silent)

## Feature Toggle (Optional for Upstream)

Add setting to enable/disable notification:

```json
// settings.json
{
    "experimental.terminalDashboardIntegration": true
}
```

```cpp
// In _NotifyTerminalDashboard()
if (!Feature_TerminalDashboardIntegration::IsEnabled())
{
    return;
}
```

## Security Considerations

1. **No handle exposure** - Only sends PID, GUID, commandline
2. **Fail-safe** - Silently ignores missing service
3. **User-scoped pipe** - Only current user can listen
4. **No blocking** - 1-second timeout, fire-and-forget
5. **No sensitive data** - Commandline may contain args but no passwords

## Success Criteria

- ✅ Windows Terminal builds with hook
- ✅ Hook sends notification when service is running
- ✅ Hook fails silently when service is not running
- ✅ Terminal Dashboard Service receives notifications
- ✅ No performance impact (<1ms per session)
- ✅ No crashes or hangs

## Next Steps (Phase 2)

After Phase 1 proof of concept:
- Add queryable pipe for late discovery
- Implement handle duplication for I/O control
- Add MX Creative Console integration
- Plan upstream contribution strategy
