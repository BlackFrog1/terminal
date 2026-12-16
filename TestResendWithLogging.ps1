# Test RESEND_ALL command and check Event Viewer logs immediately

Write-Host "Testing RESEND_ALL with Event Viewer logging..." -ForegroundColor Cyan
Write-Host ""

# Step 1: Send RESEND_ALL command
Write-Host "Step 1: Sending RESEND_ALL command..." -ForegroundColor Yellow

try {
    $pipe = New-Object System.IO.Pipes.NamedPipeClientStream(".", "WindowsTerminal-Query", [System.IO.Pipes.PipeDirection]::InOut)
    $pipe.Connect(2000)

    $writer = New-Object System.IO.StreamWriter($pipe)
    $writer.AutoFlush = $true
    $reader = New-Object System.IO.StreamReader($pipe)

    # Send command
    $writer.WriteLine("RESEND_ALL")
    Write-Host "  Command sent" -ForegroundColor Green

    # Read response
    $response = $reader.ReadLine()
    Write-Host "  Response: $response" -ForegroundColor Green

    $reader.Close()
    $writer.Close()
    $pipe.Close()

    Write-Host ""
    Write-Host "Step 2: Waiting 1 second for logs to flush..." -ForegroundColor Yellow
    Start-Sleep -Seconds 1

} catch {
    Write-Host "  Error: $_" -ForegroundColor Red
    Write-Host "  (Service may not be running - that's OK for testing logs)" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Step 3: Querying Event Viewer for RESEND_ALL logs..." -ForegroundColor Yellow
Write-Host ""

# Query for events in the last 5 minutes
$startTime = (Get-Date).AddMinutes(-5)

try {
    $events = Get-WinEvent -FilterHashtable @{
        ProviderName = 'Microsoft.Windows.Terminal.Connection'
        StartTime = $startTime
    } -ErrorAction Stop | Sort-Object TimeCreated -Descending

    Write-Host "Found $($events.Count) events in the last 5 minutes" -ForegroundColor Green
    Write-Host ""

    # Look for specific RESEND_ALL related events
    $queryEvents = $events | Where-Object {
        $xml = [xml]$_.ToXml()
        $eventName = $xml.Event.EventData.Data | Where-Object { $_.Name -eq 'EventName' } | Select-Object -ExpandProperty '#text' -ErrorAction SilentlyContinue
        $eventName -like "*Query*" -or $eventName -like "*Resend*"
    }

    if ($queryEvents) {
        Write-Host "RESEND_ALL Related Events:" -ForegroundColor Cyan
        Write-Host "=" * 80

        foreach ($event in $queryEvents) {
            Write-Host ""
            Write-Host "Time: $($event.TimeCreated)" -ForegroundColor Yellow
            Write-Host "Level: $($event.LevelDisplayName)"

            # Parse XML to get structured data
            $xml = [xml]$event.ToXml()
            $eventData = @{}
            foreach ($data in $xml.Event.EventData.Data) {
                if ($data.Name) {
                    $eventData[$data.Name] = $data.'#text'
                }
            }

            Write-Host "Event Data:"
            $eventData.GetEnumerator() | Sort-Object Name | ForEach-Object {
                Write-Host "  $($_.Key): $($_.Value)"
            }
            Write-Host "-" * 80
        }
    } else {
        Write-Host "No RESEND_ALL related events found" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "Showing all recent Terminal Connection events:" -ForegroundColor Cyan
        Write-Host ""

        foreach ($event in $events | Select-Object -First 10) {
            Write-Host "Time: $($event.TimeCreated) - Level: $($event.LevelDisplayName)" -ForegroundColor Yellow

            $xml = [xml]$event.ToXml()
            $eventData = @{}
            foreach ($data in $xml.Event.EventData.Data) {
                if ($data.Name) {
                    $eventData[$data.Name] = $data.'#text'
                }
            }

            if ($eventData.Count -gt 0) {
                $eventData.GetEnumerator() | Sort-Object Name | ForEach-Object {
                    Write-Host "  $($_.Key): $($_.Value)"
                }
            } else {
                Write-Host "  (No structured data)"
            }
            Write-Host ""
        }
    }

} catch {
    Write-Host "Error querying Event Viewer: $_" -ForegroundColor Red
    Write-Host ""

    if ($_.Exception.Message -like "*Administrator*" -or $_.CategoryInfo.Reason -eq "UnauthorizedAccessException") {
        Write-Host "You need to run this script as Administrator to view ETW logs" -ForegroundColor Yellow
    } else {
        Write-Host "Possible reasons:" -ForegroundColor Yellow
        Write-Host "  1. No Terminal sessions have been created yet"
        Write-Host "  2. ETW provider is not registered"
        Write-Host "  3. Insufficient permissions (try running as Administrator)"
    }
}

Write-Host ""
Write-Host "Tip: You can also view these logs in Event Viewer:" -ForegroundColor Cyan
Write-Host "  Applications and Services Logs -> Microsoft -> Windows -> Terminal"
