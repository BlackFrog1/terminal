# Query Event Viewer for Terminal Connection Provider logs
# Provider GUID: {e912fe7b-eeb6-52a5-c628-abe388e5f792}

# Get recent events from the provider (last 100)
$events = Get-WinEvent -FilterHashtable @{
    ProviderName = 'Microsoft.Windows.Terminal.Connection'
    StartTime = (Get-Date).AddHours(-1)
} -MaxEvents 100 -ErrorAction SilentlyContinue

if ($events) {
    Write-Host "Found $($events.Count) events in the last hour" -ForegroundColor Green
    Write-Host ""

    # Filter for RESEND_ALL related events
    $resendEvents = $events | Where-Object {
        $_.Message -like "*Resend*" -or
        $_.Message -like "*Query*" -or
        $_.TaskDisplayName -like "*SessionManager*"
    }

    Write-Host "RESEND_ALL Related Events:" -ForegroundColor Cyan
    Write-Host "=" * 80

    foreach ($event in $resendEvents) {
        Write-Host ""
        Write-Host "Time: $($event.TimeCreated)" -ForegroundColor Yellow
        Write-Host "ID: $($event.Id)"
        Write-Host "Level: $($event.LevelDisplayName)"
        Write-Host "Task: $($event.TaskDisplayName)"
        Write-Host "Message: $($event.Message)"
        Write-Host "-" * 80
    }

    # Show all recent events
    Write-Host ""
    Write-Host ""
    Write-Host "All Recent Terminal Connection Events:" -ForegroundColor Cyan
    Write-Host "=" * 80

    foreach ($event in $events | Select-Object -First 20) {
        Write-Host ""
        Write-Host "Time: $($event.TimeCreated)" -ForegroundColor Yellow
        Write-Host "ID: $($event.Id)"
        Write-Host "Message: $($event.Message)"
        Write-Host "-" * 40
    }
} else {
    Write-Host "No events found from Microsoft.Windows.Terminal.Connection provider" -ForegroundColor Red
    Write-Host ""
    Write-Host "This could mean:" -ForegroundColor Yellow
    Write-Host "  1. The Terminal has not been launched yet"
    Write-Host "  2. ETW logging is not enabled"
    Write-Host "  3. You need to run as Administrator to view these logs"
    Write-Host ""
    Write-Host "Try running this script as Administrator" -ForegroundColor Cyan
}

# Alternative: Use logman to check if provider is registered
Write-Host ""
Write-Host "Checking if provider is registered..." -ForegroundColor Cyan
logman query providers "Microsoft.Windows.Terminal.Connection" 2>&1 | Out-String | Write-Host
