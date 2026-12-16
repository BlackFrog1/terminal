// Copyright (c) Microsoft Corporation.
// Licensed under the MIT license.

#pragma once

#include "pch.h"

namespace winrt::Microsoft::Terminal::TerminalConnection::implementation
{
    // Forward declaration
    struct ConptyConnection;

    // SessionManager - Tracks active ConPTY connections and provides query API
    // for service recovery (Phase 2.5)
    class SessionManager
    {
    public:
        // Register a connection when it starts
        static void RegisterConnection(const winrt::com_ptr<ConptyConnection>& conn);

        // Unregister a connection when it closes
        static void UnregisterConnection(const winrt::com_ptr<ConptyConnection>& conn);

        // Start the query listener thread that handles RESEND_ALL requests
        static void StartQueryListener();

        // Stop the query listener thread
        static void StopQueryListener();

        // Re-send notifications for all active connections
        static void ResendAllNotifications();

        // Get count of active connections (for diagnostics)
        static size_t GetActiveConnectionCount();

    private:
        static void QueryListenerThread();

        // Store raw pointers to implementation objects (they manage their own lifetime)
        static inline std::vector<ConptyConnection*> _activeConnections;
        static inline std::mutex _connectionsMutex;

        // Query listener thread
        static inline std::unique_ptr<std::thread> _queryThread;
        static inline std::atomic<bool> _stopRequested{ false };
    };
}
