# Windows desktop only. Sends real probes using NetDiag's default targets.
# Explicitly opt in by running this script. Do not include in offline CI.
param(
    [Parameter(Mandatory)]
    [string] $Exe,
    [ValidateRange(30, 86400)]
    [int] $Seconds = 60
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/window_test_support.ps1"

function Get-DatabaseFootprint([string]$Path) {
    $sizes = foreach ($suffix in '', '-wal', '-shm') {
        $file = Get-Item -LiteralPath ($Path + $suffix) -ErrorAction SilentlyContinue
        if ($file) { $file.Length } else { 0L }
    }
    [ordered]@{
        dbBytes = $sizes[0]
        walBytes = $sizes[1]
        shmBytes = $sizes[2]
        dataBytes = ($sizes[0] + $sizes[1])
        totalBytes = ($sizes[0] + $sizes[1] + $sizes[2])
    }
}
function ConvertTo-MiB([double]$Bytes) {
    [Math]::Round($Bytes / 1MB, 2)
}

$binary = (Resolve-Path -LiteralPath $Exe).ProviderPath
$os = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$hostInfo = Get-CimInstance Win32_ComputerSystem
$logical = $hostInfo.NumberOfLogicalProcessors
$isolated = Join-Path ([IO.Path]::GetTempPath()) "NetDiag-Measure-$([guid]::NewGuid())"
$database = Join-Path $isolated 'netdiag.db'
$app = $null
New-Item -ItemType Directory -Path $isolated | Out-Null
try {
    $oldData = $env:NETDIAG_DATA_DIR
    $oldTest = $env:NETDIAG_TEST_DIR
    try {
        $env:NETDIAG_DATA_DIR = $isolated
        $env:NETDIAG_TEST_DIR = $null
        $app = Start-Process -FilePath $binary -WorkingDirectory (Split-Path -Parent $binary) -WindowStyle Hidden -PassThru
    } finally {
        $env:NETDIAG_TEST_DIR = $oldTest
        $env:NETDIAG_DATA_DIR = $oldData
    }

    Start-Sleep -Seconds 8
    $window = [NetDiag.TrayTest]::FindWindow($app.Id)
    if ($app.HasExited -or $window -eq [IntPtr]::Zero -or -not (Test-Path -LiteralPath $database)) {
        throw 'NetDiag did not initialize the expected isolated database and window.'
    }
    if (-not [NetDiag.TrayTest]::PostMessageW($window, 0x0010, 0, 0)) { throw 'WM_CLOSE failed.' }
    Start-Sleep -Milliseconds 500
    if ($app.HasExited -or [NetDiag.TrayTest]::IsWindowVisible($window)) {
        throw 'NetDiag could not enter tray mode.'
    }

    $initial = Get-DatabaseFootprint $database
    $app.Refresh()
    $startCpu = $app.TotalProcessorTime
    $startPrivate = $app.PrivateMemorySize64
    $startWorking = $app.WorkingSet64
    $started = [DateTimeOffset]::UtcNow
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $interval = if ($Seconds -gt 300) { 5000 } else { 1000 }
    $samples = 0
    $totalPrivate = $totalWorking = 0L
    $peakPrivate = $peakWorking = 0L
    while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
        $remaining = [Math]::Ceiling($Seconds * 1000 - $timer.Elapsed.TotalMilliseconds)
        if ($remaining -le 0) { break }
        Start-Sleep -Milliseconds ([Math]::Min($interval, [int]$remaining))
        $app.Refresh()
        if ($app.HasExited -or [NetDiag.TrayTest]::IsWindowVisible($window)) {
            throw 'NetDiag left tray mode during measurement.'
        }
        $totalWorking += $app.WorkingSet64
        $totalPrivate += $app.PrivateMemorySize64
        $peakWorking = [Math]::Max($peakWorking, $app.WorkingSet64)
        $peakPrivate = [Math]::Max($peakPrivate, $app.PrivateMemorySize64)
        $samples++
    }
    $processSeconds = ($app.TotalProcessorTime - $startCpu).TotalSeconds
    $timer.Stop()
    $elapsed = $timer.Elapsed.TotalSeconds
    $lastPrivate = $app.PrivateMemorySize64
    $lastWorking = $app.WorkingSet64
    $final = Get-DatabaseFootprint $database
    if (-not [NetDiag.TrayTest]::PostMessageW($window, 0x0111, 41004, 0)) { throw 'Quit command failed.' }
    if (-not $app.WaitForExit(20000) -or $app.ExitCode -ne 0) { throw 'NetDiag did not exit cleanly.' }
    $afterExit = Get-DatabaseFootprint $database
    $history = Read-TestHistory $database

    [ordered]@{
        startedUtc = $started.ToString('o')
        buildVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($binary).ProductVersion
        windows = "$($os.Caption) $($os.Version)"
        processor = $cpu.Name.Trim()
        logicalProcessors = $logical
        physicalRamMiB = ConvertTo-MiB $hostInfo.TotalPhysicalMemory
        mode = 'tray-defaults'
        warmupSeconds = 8
        elapsedSeconds = [Math]::Round($elapsed, 3)
        samplePeriodMs = $interval
        memorySamples = $samples
        cpuSeconds = $processSeconds
        cpuPercentMachine = [Math]::Round(100 * $processSeconds / ($elapsed * $logical), 4)
        workingSetMiB = [ordered]@{
            start = ConvertTo-MiB $startWorking
            mean = ConvertTo-MiB ($totalWorking / $samples)
            peak = ConvertTo-MiB $peakWorking
            end = ConvertTo-MiB $lastWorking
        }
        privateMiB = [ordered]@{
            start = ConvertTo-MiB $startPrivate
            mean = ConvertTo-MiB ($totalPrivate / $samples)
            peak = ConvertTo-MiB $peakPrivate
            end = ConvertTo-MiB $lastPrivate
        }
        database = [ordered]@{
            start = $initial
            end = $final
            afterExit = $afterExit
            dbAndWalGrowthBytes = ($final.dataBytes - $initial.dataBytes)
            totalGrowthBytes = ($final.totalBytes - $initial.totalBytes)
            sampleCountIncludingWarmup = $history.sampleCount
            sampleSpanSecondsIncludingWarmup = $history.sampleSpanSeconds
            quickCheckPassed = $history.quickCheckPassed
        }
        observedPayloadBytesIncludingWarmup = $history.payloadBytes
        samplesWithPayload = $history.samplesWithPayload
        trafficBytes = $null
        trafficNote = '仅统计可见 HTTP、显式 DNS 和成功 IPv4 回显数据部分。线路总量未知，不含系统 DNS、TLS 握手、传输及链路开销。'
        exitCode = $app.ExitCode
    } | ConvertTo-Json -Depth 5
} finally {
    if ($app) {
        if (-not $app.HasExited) {
            $window = [NetDiag.TrayTest]::FindWindow($app.Id)
            if ($window -ne [IntPtr]::Zero) {
                [void][NetDiag.TrayTest]::PostMessageW($window, 0x0111, 41004, 0)
            }
            if (-not $app.WaitForExit(15000)) {
                $app.Kill()
                $app.WaitForExit()
            }
        }
        $app.Dispose()
    }
    foreach ($suffix in '', '-wal', '-shm', '-journal') {
        $path = $database + $suffix
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
    }
    if (-not (Get-ChildItem -LiteralPath $isolated -Force)) { Remove-Item -LiteralPath $isolated }
}
