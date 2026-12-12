# Run on a Windows desktop with Explorer. This uses the same WM_COMMAND IDs
# as the real popup menu. NETDIAG_TEST_DIR selects a fresh loopback-only DB.
param(
    [Parameter(Mandatory)]
    [string] $Exe,
    [int] $TimeoutSeconds = 30
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/window_test_support.ps1"

function Wait-TrayLog([string]$Event) {
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    while ($stopwatch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if ((Test-Path -LiteralPath $log) -and
            ((Get-Content -LiteralPath $log -ErrorAction SilentlyContinue) -contains $Event)) {
            Write-Output "Observed $Event"
            return
        }
        if ($app.HasExited) { throw "NetDiag exited before $Event." }
        Start-Sleep -Milliseconds 100
    }
    throw "Timed out waiting for $Event."
}
function Send-TrayCommand([int]$Command) {
    if (-not [NetDiag.TrayTest]::PostMessageW($window, 0x0111, $Command, 0)) {
        throw "Could not post menu command $Command."
    }
}

$binary = (Resolve-Path -LiteralPath $Exe).ProviderPath
$isolated = Join-Path ([IO.Path]::GetTempPath()) "NetDiag-Tray-$([guid]::NewGuid())"
$log = Join-Path $isolated 'tray.log'
$database = Join-Path $isolated 'netdiag.db'
New-Item -ItemType Directory -Path $isolated | Out-Null
$previous = $env:NETDIAG_TEST_DIR
try {
    $env:NETDIAG_TEST_DIR = $isolated
    $app = Start-Process -FilePath $binary -WorkingDirectory (Split-Path -Parent $binary) -WindowStyle Hidden -PassThru
} finally {
    $env:NETDIAG_TEST_DIR = $previous
}
try {
    Wait-TrayLog ready
    $start = [Diagnostics.Stopwatch]::StartNew()
    $firstSample = $false
    while (-not $firstSample -and $start.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if ($app.HasExited) { throw 'NetDiag exited before its first sample.' }
        try {
            $firstSample = (Read-TestHistory $database).sampleCount -gt 0
        } catch [System.Management.Automation.MethodInvocationException] {
            # SQLite may be creating the schema or starting a WAL transaction.
        }
        if (-not $firstSample) { Start-Sleep -Milliseconds 150 }
    }
    if (-not $firstSample) { throw 'Loopback monitoring did not persist a sample.' }
    $window = [NetDiag.TrayTest]::FindWindow($app.Id)
    if ($window -eq [IntPtr]::Zero) { throw 'Missing NetDiag window.' }
    if (-not [NetDiag.TrayTest]::PostMessageW($window, 0x0010, 0, 0)) { throw 'WM_CLOSE failed.' }
    Wait-TrayLog hidden
    if ([NetDiag.TrayTest]::IsWindowVisible($window)) { throw 'Close did not hide the window.' }
    Send-TrayCommand 41001
    Wait-TrayLog shown
    if (-not [NetDiag.TrayTest]::IsWindowVisible($window)) { throw 'Show command failed.' }
    Send-TrayCommand 41002
    Wait-TrayLog paused
    Send-TrayCommand 41003
    Wait-TrayLog mark
    Send-TrayCommand 41002
    Wait-TrayLog resumed
    Send-TrayCommand 41004
    if (-not $app.WaitForExit($TimeoutSeconds * 1000)) { throw 'Exit timed out.' }
    Wait-TrayLog quit
    if ($app.ExitCode -ne 0) { throw "Unexpected exit code $($app.ExitCode)." }
    $history = Read-TestHistory $database
    if (-not $history.quickCheckPassed -or -not $history.resumeSaved -or $history.manualEventsWithFindings -ne 1) {
        throw 'Isolated history did not persist the manual mark, findings and resumed setting.'
    }
    Write-Output 'Confirmed saved mark, findings, resumed state and SQLite quick_check.'
    Write-Output 'Tray command integration OK. Visual menu inspection is separate.'
} finally {
    if (-not $app.HasExited) {
        $app.Kill()
        $app.WaitForExit()
    }
    # Only clean files directly inside this run's isolated directory.
    Get-ChildItem -LiteralPath $isolated -File | Remove-Item -Force
    if (-not (Get-ChildItem -LiteralPath $isolated -Force)) {
        Remove-Item -LiteralPath $isolated
    }
}
