# Native smoke test. Requires PowerShell 7 (x64) and a built Windows DLL.
# It sends only loopback traffic and prints no addresses or adapter names.
param(
    [Parameter(Mandatory)]
    [string] $Dll,
    [switch] $CompareSystem
)

$ErrorActionPreference = 'Stop'
$library = (Resolve-Path -LiteralPath $Dll).ProviderPath
if (-not ('NetDiag.NativeTest' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace NetDiag {
    public static class NativeTest {
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        public delegate IntPtr Snapshot();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        public delegate IntPtr Ping([MarshalAs(UnmanagedType.LPUTF8Str)] string address, int timeout);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        public delegate void Release(IntPtr ptr);
    }
}
'@
}
function ConvertFrom-NativeResult([IntPtr]$Pointer) {
    if ($Pointer -eq [IntPtr]::Zero) { throw 'Native returned a null pointer.' }
    try {
        [Runtime.InteropServices.Marshal]::PtrToStringUTF8($Pointer) | ConvertFrom-Json
    } finally {
        $release.Invoke($Pointer)
    }
}
function Compare-DefaultRoute($Snapshot) {
    $routes = foreach ($family in 'IPv4', 'IPv6') {
        $prefix = if ($family -eq 'IPv4') { '0.0.0.0/0' } else { '::/0' }
        $connected = Get-NetIPInterface -AddressFamily $family -ConnectionState Connected -ErrorAction SilentlyContinue
        foreach ($route in Get-NetRoute -DestinationPrefix $prefix -PolicyStore ActiveStore -ErrorAction SilentlyContinue) {
            $nic = $connected | Where-Object InterfaceIndex -eq $route.InterfaceIndex
            if ($nic) {
                [pscustomobject]@{
                    Rank = if ($family -eq 'IPv4') { 0 } else { 1 }
                    Cost = [long]$route.RouteMetric + [long]$nic.InterfaceMetric
                    Index = $route.InterfaceIndex
                    Gateway = if ($route.NextHop -notin '0.0.0.0', '::') { $route.NextHop }
                }
            }
        }
    }
    $best = $routes | Sort-Object Rank, Cost | Select-Object -First 1
    if (-not $best) {
        if ($null -ne $Snapshot.defaultIndex) { throw 'Unexpected default route.' }
        Write-Output 'No default route. Gateway and DNS comparison skipped.'
        return
    }
    $gateway = [string]$Snapshot.gateway -replace '%\d+$', ''
    $match = $routes | Where-Object {
        $_.Rank -eq $best.Rank -and $_.Cost -eq $best.Cost -and
        $_.Index -eq $Snapshot.defaultIndex -and
        ([string]$_.Gateway -replace '%\d+$', '') -eq $gateway
    }
    if (-not $match) { throw 'Selected default route differs from the OS route table.' }
    $dns = Get-DnsClientServerAddress -InterfaceIndex $Snapshot.defaultIndex
    $systemServers = @($dns.ServerAddresses -replace '%\d+$', '' | Sort-Object -Unique)
    $nativeServers = @($Snapshot.dns -replace '%\d+$', '' | Sort-Object -Unique)
    if (Compare-Object -ReferenceObject $systemServers -DifferenceObject $nativeServers) {
        throw 'Selected DNS servers differ from the OS interface DNS list.'
    }
    Write-Output 'Default route and DNS match PowerShell network APIs.'
}

$handle = [Runtime.InteropServices.NativeLibrary]::Load($library)
try {
    $snapshot = [Runtime.InteropServices.Marshal]::GetDelegateForFunctionPointer(
        [Runtime.InteropServices.NativeLibrary]::GetExport($handle, 'nd_snapshot'), [NetDiag.NativeTest+Snapshot])
    $ping = [Runtime.InteropServices.Marshal]::GetDelegateForFunctionPointer(
        [Runtime.InteropServices.NativeLibrary]::GetExport($handle, 'nd_ping'), [NetDiag.NativeTest+Ping])
    $release = [Runtime.InteropServices.Marshal]::GetDelegateForFunctionPointer(
        [Runtime.InteropServices.NativeLibrary]::GetExport($handle, 'nd_free'), [NetDiag.NativeTest+Release])
    $data = ConvertFrom-NativeResult $snapshot.Invoke()
    if ($data.adapterCode -notin 0, 232 -or $data.routeCode -ne 0 -or
        $data.interfaces -isnot [array] -or $data.dns -isnot [array]) {
        throw 'Native adapter, DNS or route table read failed.'
    }
    if ($data.proxy -notmatch '^(unknown|none|((manual|pac|auto)\+)*(manual|pac|auto))$') {
        throw 'Proxy value must contain safe flags only.'
    }
    foreach ($nic in $data.interfaces) {
        if ($nic.name -isnot [string] -or $nic.up -isnot [bool] -or
            $nic.addresses -isnot [array] -or $nic.dns -isnot [array]) {
            throw 'Unexpected adapter data types.'
        }
        foreach ($value in $nic.addresses + $nic.dns) {
            if (-not [IPAddress]::TryParse($value, [ref]$null)) { throw 'Bad IP address.' }
        }
    }
    Write-Output "Native snapshot OK. Interfaces $($data.interfaces.Count), DNS $($data.dns.Count), proxy mode $($data.proxy)."
    if ($CompareSystem) { Compare-DefaultRoute $data }

    foreach ($invalid in '', 'invalid.test', '::1%bad', '255.255.255.255', 'ff02::1') {
        $result = ConvertFrom-NativeResult $ping.Invoke($invalid, 100)
        if ($result.status -ne 'error' -or $null -ne $result.ms) {
            throw 'Invalid ping input must produce an error with no RTT.'
        }
    }
    $result = ConvertFrom-NativeResult $ping.Invoke('127.0.0.1', 0)
    if ($result.status -ne 'error') { throw 'Zero timeout was accepted.' }
    foreach ($loopback in '127.0.0.1', '::1') {
        if ($loopback -eq '::1' -and -not [Net.Sockets.Socket]::OSSupportsIPv6) {
            Write-Output 'IPv6 unavailable. Skipping IPv6 echo.'
            continue
        }
        $result = ConvertFrom-NativeResult $ping.Invoke($loopback, 1000)
        if ($result.status -ne 'ok' -or $null -eq $result.ms -or $result.ms -lt 0) {
            throw "Loopback echo failed. Status $($result.status), code $($result.code)."
        }
        Write-Output "ICMP $loopback OK. RTT $($result.ms) ms."
    }
} finally {
    [Runtime.InteropServices.NativeLibrary]::Free($handle)
}
