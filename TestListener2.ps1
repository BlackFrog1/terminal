# Terminal Dashboard Notification Test Listener (with cleanup)
# Listens on \\.\pipe\TerminalDashboard for session creation notifications from forked Windows Terminal

Write-Host "Terminal Dashboard Notification Test Listener" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Creating named pipe: \\.\pipe\TerminalDashboard" -ForegroundColor Yellow

$pipe = $null
try {
    # Try to create the pipe
    $pipe = New-Object System.IO.Pipes.NamedPipeServerStream(
        "TerminalDashboard",
        [System.IO.Pipes.PipeDirection]::In,
        1,
        [System.IO.Pipes.PipeTransmissionMode]::Message,
        [System.IO.Pipes.PipeOptions]::None)

    Write-Host "Pipe created successfully!" -ForegroundColor Green
    Write-Host ""
    Write-Host "Waiting for Windows Terminal to connect..." -ForegroundColor Yellow
    Write-Host "(Launch WindowsTerminal.exe from bin\x64\Debug\)" -ForegroundColor Gray
    Write-Host ""

    $pipe.WaitForConnection()

    Write-Host "Connection received! Reading notification..." -ForegroundColor Green
    Write-Host ""

    $reader = New-Object System.IO.BinaryReader($pipe)

    # Read version
    $version = $reader.ReadUInt32()
    Write-Host "  Protocol Version: $version" -ForegroundColor White

    # Read PID
    $processId = $reader.ReadUInt32()
    Write-Host "  Process ID:       $processId" -ForegroundColor White

    # Read session GUID
    $guidBytes = $reader.ReadBytes(16)
    $sessionId = [Guid]::new($guidBytes)
    Write-Host "  Session ID:       $sessionId" -ForegroundColor White

    # Read commandline length
    $cmdLen = $reader.ReadUInt32()
    Write-Host "  Commandline Len:  $cmdLen chars" -ForegroundColor White

    # Phase 2: Read handle values (if version 2)
    if ($version -ge 2) {
        $conptyHandle = $reader.ReadUInt64()
        $pipeHandle = $reader.ReadUInt64()
        Write-Host "  ConPTY Handle:    0x$($conptyHandle.ToString('X16'))" -ForegroundColor Cyan
        Write-Host "  Pipe Handle:      0x$($pipeHandle.ToString('X16'))" -ForegroundColor Cyan

        if ($conptyHandle -eq 0 -or $pipeHandle -eq 0) {
            Write-Host "  ⚠ Warning: Handle duplication failed!" -ForegroundColor Yellow
        }
        else {
            Write-Host "  ✓ Handles duplicated successfully!" -ForegroundColor Green
        }
    }

    # Read commandline string (UTF-16LE)
    $cmdBytes = $reader.ReadBytes($cmdLen * 2)
    $cmdline = [System.Text.Encoding]::Unicode.GetString($cmdBytes).TrimEnd("`0")
    Write-Host "  Commandline:      $cmdline" -ForegroundColor White

    Write-Host ""
    Write-Host "✓ Notification received successfully!" -ForegroundColor Green

    # Verify process exists
    try {
        $process = Get-Process -Id $processId -ErrorAction Stop
        Write-Host ""
        Write-Host "Process verification:" -ForegroundColor Cyan
        Write-Host "  Name:             $($process.ProcessName)" -ForegroundColor White
        Write-Host "  Path:             $($process.Path)" -ForegroundColor White
        Write-Host "  Start Time:       $($process.StartTime)" -ForegroundColor White
    }
    catch {
        Write-Host ""
        Write-Host "⚠ Warning: Process $processId not found (may have already exited)" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "Test completed successfully! 🎉" -ForegroundColor Green
}
catch {
    if ($_.Exception.InnerException -is [System.UnauthorizedAccessException]) {
        Write-Host ""
        Write-Host "❌ Error: Pipe is already in use!" -ForegroundColor Red
        Write-Host ""
        Write-Host "The pipe \\.\pipe\TerminalDashboard is already open by another process." -ForegroundColor Yellow
        Write-Host ""
        Write-Host "Solutions:" -ForegroundColor Cyan
        Write-Host "  1. Close any other PowerShell windows running TestListener.ps1" -ForegroundColor White
        Write-Host "  2. Stop Terminal Dashboard Service if it's running" -ForegroundColor White
        Write-Host "  3. Restart your computer (nuclear option)" -ForegroundColor White
        Write-Host ""
        Write-Host "Finding processes that might have the pipe open..." -ForegroundColor Yellow
        Get-Process -Name powershell, pwsh, TerminalDashboard* -ErrorAction SilentlyContinue |
            Select-Object Id, ProcessName, StartTime |
            Format-Table -AutoSize
        exit 1
    }
    else {
        Write-Host ""
        Write-Host "❌ Error: $_" -ForegroundColor Red
        Write-Host $_.Exception.ToString() -ForegroundColor Red
        exit 1
    }
}
finally {
    if ($pipe) {
        Write-Host ""
        Write-Host "Cleaning up pipe..." -ForegroundColor Gray
        $pipe.Dispose()
    }
}
