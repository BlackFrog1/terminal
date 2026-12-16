# Test Phase 2.5: Service Recovery
# This script tests the RESEND_ALL query API

Write-Host "Terminal Dashboard Phase 2.5 Service Recovery Test" -ForegroundColor Cyan
Write-Host "====================================================" -ForegroundColor Cyan
Write-Host ""

# Step 1: Start notification listener
Write-Host "Step 1: Starting notification listener..." -ForegroundColor Yellow

$listenerJob = Start-Job -ScriptBlock {
    $sessions = @{}

    while ($true) {
        try {
            $pipe = New-Object System.IO.Pipes.NamedPipeServerStream(
                "TerminalDashboard",
                [System.IO.Pipes.PipeDirection]::In,
                [System.IO.Pipes.PipeOptions]::Asynchronous)

            $pipe.WaitForConnection()
            $reader = New-Object System.IO.BinaryReader($pipe)

            # Read notification
            $version = $reader.ReadUInt32()
            $processId = $reader.ReadUInt32()
            $guidBytes = $reader.ReadBytes(16)
            $sessionId = [Guid]::new($guidBytes)
            $cmdLen = $reader.ReadUInt32()

            if ($version -ge 2) {
                $conptyHandle = $reader.ReadUInt64()
                $pipeHandle = $reader.ReadUInt64()
                $cmdBytes = $reader.ReadBytes($cmdLen * 2)

                $sessions[$sessionId] = @{
                    ProcessId = $processId
                    PipeHandle = $pipeHandle
                    Timestamp = Get-Date
                }

                Write-Output "✓ Received session $sessionId (PID: $processId, Handle: 0x$($pipeHandle.ToString('X')))"
            }

            $pipe.Close()
        }
        catch {
            break
        }
    }

    return $sessions
}

Start-Sleep -Milliseconds 500
Write-Host "✓ Listener started" -ForegroundColor Green
Write-Host ""

# Step 2: Open Windows Terminal tabs
Write-Host "Step 2: Please open 3 Windows Terminal tabs" -ForegroundColor Yellow
Write-Host "  Press ENTER when ready..." -ForegroundColor Gray
$null = Read-Host

# Step 3: Simulate service restart (stop listener)
Write-Host ""
Write-Host "Step 3: Simulating service restart..." -ForegroundColor Yellow
Stop-Job $listenerJob
$sessionsBeforeRestart = Receive-Job $listenerJob
Write-Host "  Received $($sessionsBeforeRestart.Count) sessions before restart" -ForegroundColor White

if ($sessionsBeforeRestart.Count -eq 0) {
    Write-Host "❌ No sessions received! Make sure you:" -ForegroundColor Red
    Write-Host "  1. Opened Windows Terminal tabs" -ForegroundColor Yellow
    Write-Host "  2. Used the MSIX-deployed Windows Terminal Dev" -ForegroundColor Yellow
    Write-Host "  3. Started this script BEFORE opening tabs" -ForegroundColor Yellow
    exit 1
}

Write-Host "✓ Service stopped (handles lost!)" -ForegroundColor Green
Write-Host ""

# Step 4: Restart listener
Write-Host "Step 4: Restarting service (new listener)..." -ForegroundColor Yellow

$listenerJob2 = Start-Job -ScriptBlock {
    $sessions = @{}

    # Give 5 seconds to receive notifications
    $timeout = (Get-Date).AddSeconds(5)

    while ((Get-Date) -lt $timeout) {
        try {
            $pipe = New-Object System.IO.Pipes.NamedPipeServerStream(
                "TerminalDashboard",
                [System.IO.Pipes.PipeDirection]::In,
                [System.IO.Pipes.PipeOptions]::Asynchronous,
                10)

            # Short timeout
            $connected = $pipe.BeginWaitForConnection($null, $null)
            if (!$connected.AsyncWaitHandle.WaitOne(1000)) {
                $pipe.Close()
                continue
            }
            $pipe.EndWaitForConnection($connected)

            $reader = New-Object System.IO.BinaryReader($pipe)

            # Read notification
            $version = $reader.ReadUInt32()
            $processId = $reader.ReadUInt32()
            $guidBytes = $reader.ReadBytes(16)
            $sessionId = [Guid]::new($guidBytes)
            $cmdLen = $reader.ReadUInt32()

            if ($version -ge 2) {
                $conptyHandle = $reader.ReadUInt64()
                $pipeHandle = $reader.ReadUInt64()
                $cmdBytes = $reader.ReadBytes($cmdLen * 2)

                $sessions[$sessionId] = @{
                    ProcessId = $processId
                    PipeHandle = $pipeHandle
                    Timestamp = Get-Date
                }

                Write-Output "✓ Received session $sessionId (PID: $processId)"
            }

            $pipe.Close()
        }
        catch {
            # Ignore errors
        }
    }

    return $sessions
}

Start-Sleep -Milliseconds 500
Write-Host "✓ New listener started" -ForegroundColor Green
Write-Host ""

# Step 5: Query Windows Terminal for RESEND_ALL
Write-Host "Step 5: Sending RESEND_ALL query to Windows Terminal..." -ForegroundColor Yellow

try {
    $queryPipe = New-Object System.IO.Pipes.NamedPipeClientStream(
        ".", "WindowsTerminal-Query", [System.IO.Pipes.PipeDirection]::InOut)

    $queryPipe.Connect(5000)
    Write-Host "  ✓ Connected to query pipe" -ForegroundColor Green

    # Send RESEND_ALL command
    $command = [System.Text.Encoding]::UTF8.GetBytes("RESEND_ALL")
    $queryPipe.Write($command, 0, $command.Length)
    $queryPipe.Flush()
    Write-Host "  ✓ Sent RESEND_ALL command" -ForegroundColor Green

    # Read response
    $response = New-Object byte[] 128
    $read = $queryPipe.Read($response, 0, $response.Length)
    $responseText = [System.Text.Encoding]::UTF8.GetString($response, 0, $read)
    Write-Host "  ✓ Response: $responseText" -ForegroundColor Green

    $queryPipe.Close()
}
catch {
    Write-Host "❌ Failed to connect to query pipe: $_" -ForegroundColor Red
    Write-Host ""
    Write-Host "This could mean:" -ForegroundColor Yellow
    Write-Host "  1. Windows Terminal query listener not started" -ForegroundColor White
    Write-Host "  2. Phase 2.5 code not deployed" -ForegroundColor White
    Write-Host "  3. Windows Terminal not running" -ForegroundColor White
    Stop-Job $listenerJob2
    Remove-Job $listenerJob2
    exit 1
}

# Wait for notifications to arrive
Write-Host ""
Write-Host "Step 6: Waiting for re-notifications..." -ForegroundColor Yellow
Start-Sleep -Seconds 3

# Step 7: Check results
Write-Host ""
Write-Host "Step 7: Checking recovered sessions..." -ForegroundColor Yellow

Stop-Job $listenerJob2 -ErrorAction SilentlyContinue
$sessionsAfterRestart = Receive-Job $listenerJob2
Remove-Job $listenerJob2

Write-Host ""
Write-Host "Results:" -ForegroundColor Cyan
Write-Host "========" -ForegroundColor Cyan
Write-Host "  Sessions before restart:  $($sessionsBeforeRestart.Count)" -ForegroundColor White
Write-Host "  Sessions after restart:   $($sessionsAfterRestart.Count)" -ForegroundColor White
Write-Host ""

if ($sessionsAfterRestart.Count -eq $sessionsBeforeRestart.Count) {
    Write-Host "✓ SUCCESS! All sessions recovered!" -ForegroundColor Green
    Write-Host ""
    Write-Host "Phase 2.5 RESEND_ALL is working correctly! 🎉" -ForegroundColor Green
    exit 0
}
elseif ($sessionsAfterRestart.Count -gt 0) {
    Write-Host "⚠ PARTIAL SUCCESS: Recovered $($sessionsAfterRestart.Count) of $($sessionsBeforeRestart.Count) sessions" -ForegroundColor Yellow
    exit 0
}
else {
    Write-Host "❌ FAILURE: No sessions recovered" -ForegroundColor Red
    Write-Host ""
    Write-Host "Possible issues:" -ForegroundColor Yellow
    Write-Host "  1. RESEND_ALL command sent but notifications not received" -ForegroundColor White
    Write-Host "  2. SessionManager not tracking connections correctly" -ForegroundColor White
    Write-Host "  3. Timing issue (notifications sent before listener ready)" -ForegroundColor White
    exit 1
}
