# Service Recovery: Handling Service Restarts

## The Problem

**Notifications are fire-and-forget at tab creation:**

```
Timeline:

T+0s:  User opens Terminal tab 1
       → Windows Terminal sends notification
       → Service receives pipe handle 0x844 ✓

T+10s: User opens Terminal tab 2
       → Windows Terminal sends notification
       → Service receives pipe handle 0x900 ✓

T+20s: ❌ SERVICE CRASHES

T+30s: Service restarts

T+40s: User opens Terminal tab 3
       → Windows Terminal sends notification
       → Service receives pipe handle 0xA00 ✓

❌ Problem: Service has no handles for tabs 1 and 2!
   They're still open but service can't control them.
```

## Root Cause

**Handles are process-specific and cannot be persisted:**

- Handles are indices into a process's handle table
- When a process exits, all its handles are closed
- New process = new handle table = handles lost
- Cannot save to disk, cannot transfer between process lifetimes

## Solution 1: Query API for Re-Notification

### Design

Windows Terminal exposes a query pipe that services can call to request re-notification of all active sessions.

### Implementation

#### Step 1: Windows Terminal Query Listener

```cpp
// Add to TerminalApp/App.cpp or dedicated service manager

class SessionManager
{
private:
    static inline std::vector<winrt::weak_ref<ConptyConnection>> _activeConnections;
    static inline std::mutex _connectionsMutex;
    static inline std::unique_ptr<std::thread> _queryThread;

public:
    static void RegisterConnection(const winrt::com_ptr<ConptyConnection>& conn)
    {
        std::lock_guard lock(_connectionsMutex);
        _activeConnections.push_back(winrt::make_weak(conn.get()));
    }

    static void UnregisterConnection(const winrt::com_ptr<ConptyConnection>& conn)
    {
        std::lock_guard lock(_connectionsMutex);
        _activeConnections.erase(
            std::remove_if(_activeConnections.begin(), _activeConnections.end(),
                [&](const auto& weak) {
                    auto strong = weak.get();
                    return !strong || strong == conn.get();
                }),
            _activeConnections.end());
    }

    static void StartQueryListener()
    {
        _queryThread = std::make_unique<std::thread>([]() {
            while (true)
            {
                wil::unique_hfile queryPipe{ CreateNamedPipeW(
                    L"\\\\.\\pipe\\WindowsTerminal-Query",
                    PIPE_ACCESS_DUPLEX,
                    PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT,
                    PIPE_UNLIMITED_INSTANCES,
                    1024, 1024, 0, nullptr) };

                if (!queryPipe)
                {
                    Sleep(1000);
                    continue;
                }

                if (!ConnectNamedPipe(queryPipe.get(), nullptr) &&
                    GetLastError() != ERROR_PIPE_CONNECTED)
                {
                    continue;
                }

                // Read command
                char cmd[256] = {};
                DWORD read = 0;
                ReadFile(queryPipe.get(), cmd, sizeof(cmd) - 1, &read, nullptr);

                if (strcmp(cmd, "RESEND_ALL") == 0)
                {
                    // Re-notify all active connections
                    ResendAllNotifications();

                    // Send response
                    const char* response = "OK";
                    DWORD written;
                    WriteFile(queryPipe.get(), response, 3, &written, nullptr);
                }

                FlushFileBuffers(queryPipe.get());
                DisconnectNamedPipe(queryPipe.get());
            }
        });
    }

    static void ResendAllNotifications()
    {
        std::lock_guard lock(_connectionsMutex);

        int count = 0;
        for (auto& weak : _activeConnections)
        {
            if (auto conn = weak.get())
            {
                conn->ResendNotification();
                count++;
            }
        }

        OutputDebugStringW(
            fmt::format(L"Resent notifications for {} active sessions\n", count).c_str());
    }
};
```

#### Step 2: Modify ConptyConnection to Register/Unregister

```cpp
// ConptyConnection.cpp

void ConptyConnection::Start()
{
    // ... existing startup code ...

    // Register with session manager
    SessionManager::RegisterConnection(winrt::make_self<ConptyConnection>(*this));

    _NotifyTerminalDashboard();

    // ... rest of startup ...
}

void ConptyConnection::Close() noexcept
{
    // Unregister before closing
    SessionManager::UnregisterConnection(winrt::make_self<ConptyConnection>(*this));

    // ... existing close code ...
}

// Add new method for re-notification
void ConptyConnection::ResendNotification() noexcept
{
    _NotifyTerminalDashboard();
}
```

#### Step 3: Initialize Query Listener at Startup

```cpp
// App.cpp or TerminalApp initialization

void App::OnLaunched(...)
{
    // ... existing initialization ...

    // Start query listener thread
    SessionManager::StartQueryListener();

    // ... rest of initialization ...
}
```

### Terminal Dashboard Service: Recovery on Startup

```csharp
// TerminalDashboard.Service/Services/WTNotificationListener.cs

public class WTNotificationListener : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Try to recover existing sessions
        await RecoverExistingSessionsAsync(stoppingToken);

        // Then start listening for new notifications
        await ListenForNotificationsAsync(stoppingToken);
    }

    private async Task RecoverExistingSessionsAsync(CancellationToken ct)
    {
        _logger.LogInformation("Attempting to recover existing Windows Terminal sessions...");

        try
        {
            using var queryPipe = new NamedPipeClientStream(
                ".", "WindowsTerminal-Query", PipeDirection.InOut);

            // Try to connect with timeout
            var connectTask = queryPipe.ConnectAsync(ct);
            var timeoutTask = Task.Delay(TimeSpan.FromSeconds(5), ct);

            if (await Task.WhenAny(connectTask, timeoutTask) == timeoutTask)
            {
                _logger.LogWarning(
                    "Windows Terminal not running or query API not available - " +
                    "no existing sessions to recover");
                return;
            }

            // Send RESEND_ALL command
            var command = Encoding.UTF8.GetBytes("RESEND_ALL");
            await queryPipe.WriteAsync(command, ct);
            await queryPipe.FlushAsync(ct);

            // Wait for response
            var response = new byte[128];
            var read = await queryPipe.ReadAsync(response, ct);
            var responseText = Encoding.UTF8.GetString(response, 0, read);

            if (responseText == "OK")
            {
                // Wait a moment for notifications to arrive
                await Task.Delay(TimeSpan.FromSeconds(2), ct);

                _logger.LogInformation(
                    "Successfully recovered {Count} existing sessions",
                    _sessionRegistry.Count);
            }
        }
        catch (TimeoutException)
        {
            _logger.LogWarning("Timeout connecting to Windows Terminal query API");
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to recover existing sessions");
        }
    }
}
```

## Solution 2: Session Registry File

### Design

Windows Terminal maintains a JSON file listing all active sessions. Service reads this on startup to discover existing sessions.

### Implementation

```cpp
// ConptyConnection.cpp

void ConptyConnection::_NotifyTerminalDashboard() noexcept
{
    // ... existing notification code ...

    // Also write to registry file
    _UpdateSessionRegistry(true);
}

void ConptyConnection::Close() noexcept
{
    // Remove from registry before closing
    _UpdateSessionRegistry(false);

    // ... existing close code ...
}

void ConptyConnection::_UpdateSessionRegistry(bool add) noexcept
try
{
    namespace fs = std::filesystem;

    // Registry file path
    const auto registryPath = fs::path(
        _wgetenv(L"ProgramData")) / L"WindowsTerminal" / L"active-sessions.json";

    // Ensure directory exists
    fs::create_directories(registryPath.parent_path());

    // Lock file for thread-safe updates
    wil::unique_hfile lockFile{ CreateFileW(
        (registryPath.parent_path() / L"sessions.lock").c_str(),
        GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_DELETE_ON_CLOSE,
        nullptr) };

    if (!lockFile) return;

    // Read existing sessions
    nlohmann::json sessions = nlohmann::json::array();
    if (fs::exists(registryPath))
    {
        std::ifstream file(registryPath);
        try { sessions = nlohmann::json::parse(file); }
        catch (...) { /* corrupted file, start fresh */ }
    }

    const auto sessionIdStr = winrt::to_string(winrt::to_hstring(_sessionId));

    if (add)
    {
        // Add/update this session
        nlohmann::json entry = {
            {"sessionId", sessionIdStr},
            {"pid", _piClient.dwProcessId},
            {"wtPid", GetCurrentProcessId()},
            {"commandline", winrt::to_string(_commandline)},
            {"timestamp", std::time(nullptr)}
        };

        // Remove existing entry for this session (if any)
        sessions.erase(
            std::remove_if(sessions.begin(), sessions.end(),
                [&](const auto& s) {
                    return s["sessionId"] == sessionIdStr;
                }),
            sessions.end());

        sessions.push_back(entry);
    }
    else
    {
        // Remove this session
        sessions.erase(
            std::remove_if(sessions.begin(), sessions.end(),
                [&](const auto& s) {
                    return s["sessionId"] == sessionIdStr;
                }),
            sessions.end());
    }

    // Write back
    std::ofstream file(registryPath);
    file << sessions.dump(2);
}
CATCH_LOG();
```

### Terminal Dashboard Service: Read Registry on Startup

```csharp
private async Task RecoverFromRegistryAsync(CancellationToken ct)
{
    var registryPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "WindowsTerminal", "active-sessions.json");

    if (!File.Exists(registryPath))
    {
        _logger.LogInformation("No session registry found");
        return;
    }

    try
    {
        var json = await File.ReadAllTextAsync(registryPath, ct);
        var sessions = JsonSerializer.Deserialize<List<SessionRegistryEntry>>(json);

        foreach (var entry in sessions)
        {
            // Verify process still exists
            try
            {
                var process = Process.GetProcessById(entry.Pid);

                // Track as known session (no handle yet)
                _knownSessions[entry.SessionId] = new SessionState
                {
                    SessionId = entry.SessionId,
                    ProcessId = entry.Pid,
                    Commandline = entry.Commandline,
                    HasHandle = false
                };

                _logger.LogInformation(
                    "Discovered existing session {SessionId} (PID {Pid}) - " +
                    "waiting for re-notification",
                    entry.SessionId, entry.Pid);
            }
            catch (ArgumentException)
            {
                // Process no longer exists - stale entry
                _logger.LogWarning(
                    "Stale session entry {SessionId} (PID {Pid} not found)",
                    entry.SessionId, entry.Pid);
            }
        }

        // Now request re-notification via query API
        await RequestResendAllAsync(ct);
    }
    catch (Exception ex)
    {
        _logger.LogError(ex, "Failed to read session registry");
    }
}
```

## Solution 3: Named Pipes Per Session (Phase 3)

### Design

Instead of duplicating anonymous pipes, create a named pipe for each session. Service can connect to these pipes anytime.

**Pros:**
- Service can recover handles by connecting to known pipe names
- No need for re-notification
- Works even if service starts BEFORE terminal

**Cons:**
- More complex (requires proxy thread in Windows Terminal)
- Higher overhead (extra thread per session)
- Named pipe creation might fail (name conflicts)

### Deferred to Phase 3

This approach is more complex and should be evaluated after Phase 2 is proven in production.

## Comparison

| Solution | Pros | Cons | Complexity |
|----------|------|------|------------|
| **Query API** | Clean, explicit recovery | Requires WT changes | Medium |
| **Registry File** | Simple, no WT changes needed | Stale entries possible | Low |
| **Named Pipes** | Most robust | High overhead | High |
| **Handle Broker** | Always available | Extra service to maintain | Very High |

## Recommendation

**Implement Query API (Solution 1) for Phase 2:**

1. Add query listener thread to Windows Terminal
2. Implement `RESEND_ALL` command
3. Service calls query API on startup
4. Falls back gracefully if Windows Terminal not running

**This provides the best balance of:**
- ✅ Clean recovery mechanism
- ✅ Explicit service contract
- ✅ Low overhead
- ✅ No stale data issues
- ✅ Works for all services (Terminal Dashboard, MX Creative Console, etc.)

## Implementation Checklist

- [ ] Add `SessionManager` class to Windows Terminal
- [ ] Implement query pipe listener thread
- [ ] Register/unregister connections on start/close
- [ ] Add `RESEND_ALL` command handler
- [ ] Implement `ResendNotification()` in ConptyConnection
- [ ] Add recovery logic to Terminal Dashboard Service
- [ ] Test: Start service, open 3 tabs, restart service, verify recovery
- [ ] Test: Start service before Windows Terminal, verify no errors
- [ ] Test: Multiple services requesting recovery simultaneously

## Future Enhancement: Lazy Connection

**Phase 3 could add lazy handle recovery:**

```csharp
// Service discovers sessions without handles
// On first use, requests re-notification for specific session
public async Task<bool> EnsureHandleAsync(Guid sessionId)
{
    if (_sessions[sessionId].HasHandle)
        return true;

    // Request re-notification for this specific session
    await RequestResendForSessionAsync(sessionId);

    // Wait a moment for notification
    await Task.Delay(100);

    return _sessions[sessionId].HasHandle;
}
```

This avoids spamming Windows Terminal with `RESEND_ALL` on every service restart.
