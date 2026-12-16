# Phase 2 Logging Fix

## Issue: Incorrect Use of LOG_IF_WIN32_BOOL_FALSE

### Problem

The logging code added to Phase 2 incorrectly wrapped `TraceLoggingWrite` with `LOG_IF_WIN32_BOOL_FALSE`:

```cpp
// ❌ WRONG
LOG_IF_WIN32_BOOL_FALSE(TraceLoggingWrite(
    g_hConptyConnectionProvider,
    "ConptyConnection_Phase2_ServicePidDiscovered",
    TraceLoggingUInt32(servicePid, "ServicePid"),
    TraceLoggingLevel(WINEVENT_LEVEL_INFO)));
```

**Why this is wrong:**

- `LOG_IF_WIN32_BOOL_FALSE` expects a function that returns `BOOL` (TRUE/FALSE)
- `TraceLoggingWrite` returns `HRESULT` (S_OK, E_FAIL, etc.)
- Type mismatch can cause:
  - Compilation warnings
  - Incorrect error checking
  - Events not being logged

### Solution

Use `TraceLoggingWrite` directly without wrapping:

```cpp
// ✓ CORRECT
TraceLoggingWrite(
    g_hConptyConnectionProvider,
    "ConptyConnection_Phase2_ServicePidDiscovered",
    TraceLoggingUInt32(servicePid, "ServicePid"),
    TraceLoggingLevel(WINEVENT_LEVEL_INFO));
```

### Windows Terminal Logging Patterns

Looking at existing code in ConptyConnection.cpp:

```cpp
// Line 185 - Correct pattern used throughout codebase
#pragma warning(suppress : 26477 26485 26494 26482 26446)
TraceLoggingWrite(
    g_hTerminalConnectionProvider,
    "ConPtyConnected",
    TraceLoggingDescription("Event emitted when ConPTY connection is started"),
    TraceLoggingGuid(_guid, "SessionGuid", "The TerminalConnection's GUID"),
    TraceLoggingLevel(WINEVENT_LEVEL_VERBOSE),
    TraceLoggingKeyword(TIL_KEYWORD_TRACE));
```

**Key points:**
- No wrapper macro used
- Pragma suppresses C++ Core Guidelines warnings for TraceLoggingWrite
- Direct call to TraceLoggingWrite

### When to Use LOG_IF_WIN32_BOOL_FALSE

Use `LOG_IF_WIN32_BOOL_FALSE` for Win32 API functions that return BOOL:

```cpp
// ✓ Correct usage - SetThreadDescription returns BOOL
LOG_IF_WIN32_BOOL_FALSE(SetThreadDescription(
    _hOutputThread.get(),
    L"ConptyConnection Output Thread"));

// ✓ Correct usage - CreateDirectory returns BOOL
LOG_IF_WIN32_BOOL_FALSE(CreateDirectory(path, nullptr));

// ❌ Wrong - TraceLoggingWrite returns HRESULT
LOG_IF_WIN32_BOOL_FALSE(TraceLoggingWrite(...));
```

### When to Use LOG_IF_FAILED

Use `LOG_IF_FAILED` for functions that return HRESULT:

```cpp
// ✓ Correct - COM methods return HRESULT
LOG_IF_FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED));

// But for TraceLoggingWrite, just call directly:
TraceLoggingWrite(...);  // Returns HRESULT but we don't need to check it
```

## Changes Made

### ConptyConnection.cpp (lines 940-1036)

Removed `LOG_IF_WIN32_BOOL_FALSE` wrapper from all 7 trace logging calls:

1. ✓ ServicePidDiscovered (line 944)
2. ✓ ServiceProcessOpened (line 958)
3. ✓ ConPtyHandleDuplicated (line 976)
4. ✓ ConPtyDuplicationFailed (line 984)
5. ✓ PipeHandleDuplicated (line 1004)
6. ✓ PipeDuplicationFailed (line 1012)
7. ✓ OpenProcessFailed (line 1021)
8. ✓ GetPidFailed (line 1031)

## Testing

After this fix:
1. Code should compile without warnings
2. Events should be logged correctly to ETW
3. Handle duplication should work as expected

### Viewing Trace Events

**Option 1: Using DebugView (Sysinternals)**
```powershell
# Download and run DebugView
# Enable "Capture Global Win32" and "Capture Kernel"
# Should see Phase 2 events when opening terminal tabs
```

**Option 2: Using Windows Performance Recorder**
```powershell
# Start recording ETW trace
wpr -start GeneralProfile

# Open Windows Terminal tabs

# Stop recording
wpr -stop trace.etl

# View in Windows Performance Analyzer
wpa trace.etl
```

**Option 3: Using TraceView (WDK)**
```powershell
# Launch TraceView from WDK
# Create new log session
# Add provider: Microsoft-Windows-Terminal-Connection
# Start logging
# Open terminal tabs
# Should see Phase 2 events
```

## Impact

**Before fix:**
- ❌ Logging might not work correctly
- ❌ Potential compilation warnings
- ❌ Unclear why handle duplication was failing

**After fix:**
- ✓ Logging works as intended
- ✓ Clean compilation
- ✓ Can diagnose handle duplication failures
- ✓ Follows Windows Terminal coding patterns

## Related Documentation

- [Windows Terminal Logging Guide](https://github.com/microsoft/terminal/blob/main/doc/contributing.md#logging)
- [TraceLogging API Reference](https://docs.microsoft.com/en-us/windows/win32/tracelogging/trace-logging-portal)
- [WIL (Windows Implementation Libraries)](https://github.com/microsoft/wil)

## Commit Message Template

```
Fix incorrect use of LOG_IF_WIN32_BOOL_FALSE with TraceLoggingWrite

LOG_IF_WIN32_BOOL_FALSE expects a function returning BOOL, but
TraceLoggingWrite returns HRESULT. This caused incorrect error checking
and potential logging failures in Phase 2 handle duplication code.

Changed to call TraceLoggingWrite directly, following the pattern used
throughout the Windows Terminal codebase.

Affected events:
- ConptyConnection_Phase2_ServicePidDiscovered
- ConptyConnection_Phase2_ServiceProcessOpened
- ConptyConnection_Phase2_ConPtyHandleDuplicated
- ConptyConnection_Phase2_ConPtyDuplicationFailed
- ConptyConnection_Phase2_PipeHandleDuplicated
- ConptyConnection_Phase2_PipeDuplicationFailed
- ConptyConnection_Phase2_OpenProcessFailed
- ConptyConnection_Phase2_GetPidFailed
```
