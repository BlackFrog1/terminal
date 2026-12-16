// Copyright (c) Microsoft Corporation.
// Licensed under the MIT license.

#include "pch.h"
#include "SessionManager.h"
#include "ConptyConnection.h"

#include <winmeta.h>

using namespace winrt::Microsoft::Terminal::TerminalConnection::implementation;

void SessionManager::RegisterConnection(const winrt::com_ptr<ConptyConnection>& conn)
{
    std::lock_guard lock(_connectionsMutex);

    // Start query listener on first connection
    if (_activeConnections.empty() && !_queryThread)
    {
        StartQueryListener();
    }

    // Add new connection (raw pointer)
    _activeConnections.push_back(conn.get());

    TraceLoggingWrite(
        g_hTerminalConnectionProvider,
        "SessionManager_ConnectionRegistered",
        TraceLoggingUInt64(_activeConnections.size(), "ActiveCount"),
        TraceLoggingLevel(WINEVENT_LEVEL_INFO));
}

void SessionManager::UnregisterConnection(const winrt::com_ptr<ConptyConnection>& conn)
{
    std::lock_guard lock(_connectionsMutex);

    // Remove by raw pointer comparison
    const auto* targetPtr = conn.get();
    _activeConnections.erase(
        std::remove(_activeConnections.begin(), _activeConnections.end(), targetPtr),
        _activeConnections.end());

    TraceLoggingWrite(
        g_hTerminalConnectionProvider,
        "SessionManager_ConnectionUnregistered",
        TraceLoggingUInt64(_activeConnections.size(), "ActiveCount"),
        TraceLoggingLevel(WINEVENT_LEVEL_INFO));
}

void SessionManager::StartQueryListener()
{
    _stopRequested = false;
    _queryThread = std::make_unique<std::thread>(QueryListenerThread);

    TraceLoggingWrite(
        g_hTerminalConnectionProvider,
        "SessionManager_QueryListenerStarted",
        TraceLoggingLevel(WINEVENT_LEVEL_INFO));
}

void SessionManager::StopQueryListener()
{
    _stopRequested = true;

    if (_queryThread && _queryThread->joinable())
    {
        _queryThread->join();
    }

    TraceLoggingWrite(
        g_hTerminalConnectionProvider,
        "SessionManager_QueryListenerStopped",
        TraceLoggingLevel(WINEVENT_LEVEL_INFO));
}

void SessionManager::QueryListenerThread()
try
{
    while (!_stopRequested)
    {
        // Create named pipe for query requests
        wil::unique_hfile queryPipe{ CreateNamedPipeW(
            L"\\\\.\\pipe\\WindowsTerminal-Query",
            PIPE_ACCESS_DUPLEX,
            PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT,
            PIPE_UNLIMITED_INSTANCES,
            1024,  // Out buffer size
            1024,  // In buffer size
            0,     // Default timeout
            nullptr) };

        if (!queryPipe)
        {
            TraceLoggingWrite(
                g_hTerminalConnectionProvider,
                "SessionManager_QueryPipeCreateFailed",
                TraceLoggingUInt32(GetLastError(), "Error"),
                TraceLoggingLevel(WINEVENT_LEVEL_ERROR));

            Sleep(1000);
            continue;
        }

        // Wait for client to connect
        const auto connected = ConnectNamedPipe(queryPipe.get(), nullptr);
        if (!connected && GetLastError() != ERROR_PIPE_CONNECTED)
        {
            if (_stopRequested)
                break;

            TraceLoggingWrite(
                g_hTerminalConnectionProvider,
                "SessionManager_QueryPipeConnectFailed",
                TraceLoggingUInt32(GetLastError(), "Error"),
                TraceLoggingLevel(WINEVENT_LEVEL_WARNING));

            continue;
        }

        TraceLoggingWrite(
            g_hTerminalConnectionProvider,
            "SessionManager_QueryClientConnected",
            TraceLoggingLevel(WINEVENT_LEVEL_INFO));

        // Read command from client
        char commandBuffer[256] = {};
        DWORD bytesRead = 0;
        if (!ReadFile(queryPipe.get(), commandBuffer, sizeof(commandBuffer) - 1, &bytesRead, nullptr))
        {
            TraceLoggingWrite(
                g_hTerminalConnectionProvider,
                "SessionManager_QueryReadFailed",
                TraceLoggingUInt32(GetLastError(), "Error"),
                TraceLoggingLevel(WINEVENT_LEVEL_WARNING));

            DisconnectNamedPipe(queryPipe.get());
            continue;
        }

        commandBuffer[bytesRead] = '\0';
        const std::string command(commandBuffer);

        TraceLoggingWrite(
            g_hTerminalConnectionProvider,
            "SessionManager_QueryCommandReceived",
            TraceLoggingString(command.c_str(), "Command"),
            TraceLoggingLevel(WINEVENT_LEVEL_INFO));

        // Handle command
        if (command == "RESEND_ALL")
        {
            ResendAllNotifications();

            // Send success response
            const char* response = "OK";
            DWORD bytesWritten = 0;
            WriteFile(queryPipe.get(), response, static_cast<DWORD>(strlen(response)), &bytesWritten, nullptr);
        }
        else if (command == "GET_COUNT")
        {
            // Return count of active connections
            const auto count = GetActiveConnectionCount();
            const auto response = std::to_string(count);
            DWORD bytesWritten = 0;
            WriteFile(queryPipe.get(), response.c_str(), static_cast<DWORD>(response.size()), &bytesWritten, nullptr);
        }
        else
        {
            // Unknown command
            const char* response = "ERROR:UNKNOWN_COMMAND";
            DWORD bytesWritten = 0;
            WriteFile(queryPipe.get(), response, static_cast<DWORD>(strlen(response)), &bytesWritten, nullptr);

            TraceLoggingWrite(
                g_hTerminalConnectionProvider,
                "SessionManager_UnknownQueryCommand",
                TraceLoggingString(command.c_str(), "Command"),
                TraceLoggingLevel(WINEVENT_LEVEL_WARNING));
        }

        FlushFileBuffers(queryPipe.get());
        DisconnectNamedPipe(queryPipe.get());
    }
}
CATCH_LOG();

void SessionManager::ResendAllNotifications()
{
    std::lock_guard lock(_connectionsMutex);

    int successCount = 0;
    int failureCount = 0;

    for (auto* conn : _activeConnections)
    {
        try
        {
            conn->ResendNotification();
            successCount++;
        }
        catch (...)
        {
            failureCount++;
        }
    }

    TraceLoggingWrite(
        g_hTerminalConnectionProvider,
        "SessionManager_ResendAllCompleted",
        TraceLoggingInt32(successCount, "SuccessCount"),
        TraceLoggingInt32(failureCount, "FailureCount"),
        TraceLoggingLevel(WINEVENT_LEVEL_INFO));
}

size_t SessionManager::GetActiveConnectionCount()
{
    std::lock_guard lock(_connectionsMutex);
    return _activeConnections.size();
}
