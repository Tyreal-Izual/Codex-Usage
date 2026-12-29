# Adapted from Lab Machine Monitor (60f73fc).
# Sent through SSH stdin. No profile, script installation or resident service.
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$intervalMs = __INTERVAL_MS__
$warnings = [Collections.Generic.List[string]]::new()

function Get-CoreGroups {
    # Match 0,<logical processor index> counters only on systems with
    # one processor group and one NUMA node.
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CpuSets {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetSystemCpuSetInformation(
        [Out] byte[] data, uint size, out uint needed, IntPtr process, uint flags);
}
'@
    [uint32]$bytes = 0
    $null = [CpuSets]::GetSystemCpuSetInformation($null, 0, [ref]$bytes, [IntPtr]::Zero, 0)
    if (-not $bytes) { return }
    $buf = [byte[]]::new($bytes)
    if (-not [CpuSets]::GetSystemCpuSetInformation($buf, $bytes, [ref]$bytes, [IntPtr]::Zero, 0)) { return }
    $groups = @{}
    for ($offset = 0; $offset -lt $bytes; $offset += $size) {
        # SYSTEM_CPU_SET_INFORMATION records have a variable size and a type tag.
        $size = [BitConverter]::ToUInt32($buf, $offset)
        if ($size -lt 20 -or $offset + $size -gt $bytes) { return }
        if ([BitConverter]::ToUInt32($buf, $offset + 4) -ne 0) { continue }
        if ([BitConverter]::ToUInt16($buf, $offset + 12) -ne 0 -or $buf[$offset + 17] -ne 0) { return }
        $logical = $buf[$offset + 14]
        $core = $buf[$offset + 15]
        $class = $buf[$offset + 18]
        if (-not $groups.ContainsKey($class)) { $groups[$class] = @{} }
        if (-not $groups[$class].ContainsKey($core)) { $groups[$class][$core] = @() }
        $groups[$class][$core] += "0,$logical"
    }
    if ($groups.Count -ne 2) { return }
    $classes = @($groups.Keys | Sort-Object)
    return @{ P = $groups[$classes[1]]; E = $groups[$classes[0]] }
}

function Get-AverageMHz($cores, $before, $after) {
    $sum = 0.0
    $count = 0
    foreach ($threads in $cores.Values) {
        $coreSum = 0.0
        $n = 0
        foreach ($key in $threads) {
            if (-not $key -or -not $before[$key] -or -not $after[$key]) { continue }
            $mhz = [Diagnostics.CounterSample]::Calculate($before[$key].Sample, $after[$key].Sample)
            if ($mhz -gt 0 -and $mhz -lt 10000) {
                $coreSum += $mhz
                $n++
            }
        }
        if ($n) {
            $sum += $coreSum / $n
            $count++
        }
    }
    if ($count) { return [math]::Round($sum / $count, 1) }
}

function Read-Network {
    $counts = @{}
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -in 'Loopback','Tunnel') { continue }
        try {
            $stats = $nic.GetIPStatistics()
            $counts[$nic.Name] = @($stats.BytesReceived, $stats.BytesSent)
        } catch {
            $warnings.Add("Cannot read network counters for $($nic.Name)")
        }
    }
    return $counts
}

function Read-AwccValue($device, [ValidateSet(4, 5)][int]$query, [byte]$channel) {
    # Hardware Deck's Thermal_Information read operations: 4 = Celsius, 5 = RPM.
    if ($null -eq $device) { return $null }
    try {
        $argument = [uint32]($query -bor ([int]$channel -shl 8))
        $raw = $device.Thermal_Information($argument).argr
        $limit = if ($query -eq 4) { 150 } else { 30000 }
        if ($null -ne $raw -and $raw -ge 0 -and $raw -le $limit) {
            return [int]$raw
        }
    } catch {
        # Keep the other readings if this channel is unavailable.
    }
    return $null
}

function Read-AwccMode($device) {
    if ($null -eq $device) { return $null }
    try {
        # Thermal_Information query 11 returns the current firmware profile.
        $id = $device.Thermal_Information([uint32]11).argr
        if ($null -eq $id -or $id -lt 0 -or $id -gt 255) { return $null }
        switch ($id) {
            0   { return 'Custom' }
            160 { return 'Balanced' }
            161 { return 'Performance' }
            163 { return 'Quiet' }
            default { return "Unknown ($id)" }
        }
    } catch {
        return $null
    }
}

function Read-Gpu {
    $proc = [Diagnostics.Process]::new()
    try {
        $proc.StartInfo.FileName = "$env:SystemRoot\System32\nvidia-smi.exe"
        $proc.StartInfo.Arguments = '--query-gpu=__GPU_FIELDS__ --format=csv,noheader,nounits'
        $proc.StartInfo.UseShellExecute = $false
        $proc.StartInfo.RedirectStandardOutput = $true
        $proc.StartInfo.RedirectStandardError = $true
        $null = $proc.Start()
        $output = $proc.StandardOutput.ReadToEndAsync()
        $errors = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(3000)) {
            $proc.Kill()
            $null = $proc.WaitForExit(500)
            throw 'timeout'
        }
        if ($proc.ExitCode -ne 0) { throw 'driver error' }
        return $output.Result
    } catch {
        $warnings.Add('nvidia-smi unavailable')
        return ''
    } finally {
        $proc.Dispose()
    }
}

# Watch the PowerShell SSH session's original parent and connection.
function Test-Session {
    if ($parentProcess.HasExited) { return $false }
    foreach ($conn in $ip.GetActiveTcpConnections()) {
        if ($conn.LocalEndPoint.Port -eq $localPort -and $conn.RemoteEndPoint.Port -eq $peerPort -and
            $conn.RemoteEndPoint.Address.MapToIPv6().Equals($peerAddress) -and $conn.State -eq 'Established') {
            return $true
        }
    }
    return $false
}

if ($intervalMs -gt 0) {
    $parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -Property ParentProcessId).ParentProcessId
    $parentProcess = Get-Process -Id $parentId
    $peer = $env:SSH_CONNECTION.Split(' ')
    $peerAddress = ([ipaddress]$peer[0]).MapToIPv6()
    $peerPort = [int]$peer[1]
    $localPort = [int]$peer[3]
    $ip = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
}
$model = (Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0').ProcessorNameString.Trim()
$groups = $null
try {
    $groups = Get-CoreGroups
    if ($groups) {
        $category = [Diagnostics.PerformanceCounterCategory]::new('Processor Information')
        $previous = $category.ReadCategory()['Actual Frequency']
    }
} catch {
    $groups = $null
}
# Discard the first reading, which has no previous sample to compare against.
$cpu = $null
$counter = $null
try {
    $counter = [Diagnostics.PerformanceCounter]::new('Processor Information', '% Processor Utility', '_Total')
    $null = $counter.NextValue()
} catch {
    $counter = $null
}

# The package channel already includes its subdomains. Its Power counter
# returns milliwatts averaged between consecutive calls, including in --once.
$powerCounter = $null
try {
    $powerCounter = [Diagnostics.PerformanceCounter]::new('Energy Meter', 'Power', 'RAPL_Package0_PKG', $true)
    $null = $powerCounter.NextValue()
} catch {
    if ($null -ne $powerCounter) { $powerCounter.Dispose() }
    $powerCounter = $null
}

$awcc = $null
try {
    $awcc = Get-WmiObject -Namespace root\wmi -Class AWCCWmiMethodFunction | Select-Object -First 1
} catch {
    $awcc = $null
}
$net0 = Read-Network
$timer = [Diagnostics.Stopwatch]::StartNew()
try {
    while ($true) {
        $cycle = [Diagnostics.Stopwatch]::StartNew()
        $warnings.Clear()
        $os = Get-CimInstance Win32_OperatingSystem -Property TotalVisibleMemorySize,FreePhysicalMemory
        $memory = @{
            total_bytes = [long]$os.TotalVisibleMemorySize * 1KB
            used_bytes = ([long]$os.TotalVisibleMemorySize - [long]$os.FreePhysicalMemory) * 1KB
        }
        try {
            $pageTotal = 0L
            $pageUsed = 0L
            foreach ($page in (Get-CimInstance Win32_PageFileUsage)) {
                $pageTotal += [long]$page.AllocatedBaseSize * 1MB
                $pageUsed += [long]$page.CurrentUsage * 1MB
            }
            $memory.swap_total_bytes = $pageTotal
            $memory.swap_used_bytes = $pageUsed
        } catch {
            $warnings.Add('Page file counters unavailable')
        }
        $disks = @(
            foreach ($d in [IO.DriveInfo]::GetDrives()) {
                if ($d.DriveType -ne 'Fixed' -or -not $d.IsReady) { continue }
                try {
                    $total = $d.TotalSize
                    $free = $d.AvailableFreeSpace
                    if ($total -gt 0) {
                        @{
                            mount = $d.Name.TrimEnd('\')
                            total_bytes = $total
                            used_bytes = $total - $free
                            available_bytes = $free
                            used_pct = [math]::Ceiling(100.0 * ($total - $free) / $total)
                        }
                    }
                } catch {
                    $warnings.Add("Cannot read drive $($d.Name)")
                }
            }
        )

        $gpu = Read-Gpu
        if ($null -eq $awcc) { $warnings.Add('AWCC unavailable') }
        $cpuTemp = Read-AwccValue $awcc 4 1
        $fans = [ordered]@{}
        foreach ($channel in 50, 55, 53, 61) {
            $fans["fan$channel"] = Read-AwccValue $awcc 5 $channel
        }

        # Warm up the first CPU/network delta only. Later samples use the time between reads.
        $remaining = 750 - $timer.ElapsedMilliseconds
        if ($remaining -gt 0) { Start-Sleep -Milliseconds $remaining }
        $net1 = Read-Network
        $elapsed = $timer.Elapsed.TotalSeconds
        $network = @{}
        foreach ($name in $net0.Keys) {
            if (-not $net1.ContainsKey($name)) { continue }
            $rx = $net1[$name][0] - $net0[$name][0]
            $tx = $net1[$name][1] - $net0[$name][1]
            if ($rx -ge 0 -and $tx -ge 0) {
                $network[$name] = @{ rx_Bps = [math]::Round($rx / $elapsed); tx_Bps = [math]::Round($tx / $elapsed) }
            }
        }

        $net0 = $net1
        $timer.Restart()
        try {
            $cpu = [math]::Round([math]::Min(100.0, [double]$counter.NextValue()), 1)
        } catch {
            $cpu = $null
            $warnings.Add('CPU utility unavailable')
        }
        $watts = $null
        if ($null -ne $powerCounter) {
            try {
                $mw = $powerCounter.NextValue()
                if ($mw -ge 0 -and $mw -le 500000) {
                    $watts = [math]::Round($mw / 1000.0, 1)
                }
            } catch {
                $watts = $null
            }
        }
        $pMHz = $null
        $eMHz = $null
        if ($groups) {
            try {
                $current = $category.ReadCategory()['Actual Frequency']
                if ($previous -and $current) {
                    $pMHz = Get-AverageMHz $groups.P $previous $current
                    $eMHz = Get-AverageMHz $groups.E $previous $current
                }
                $previous = $current
            } catch {
                $previous = $null
            }
        }
        $snapshot = @{
            sampled_at = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            platform = 'Windows'
            cpu_model = $model
            cpu_pct = $cpu
            p_core_avg_MHz = $pMHz
            e_core_avg_MHz = $eMHz
            cpu_package_power_W = $watts
            cpu_power_source = 'RAPL_Package0_PKG'
            power_mode = Read-AwccMode $awcc
            power_mode_source = 'AWCC'
            logical_cpus = [Environment]::ProcessorCount
            cpu_package_temp_C = $null
            cpu_temp_C = $cpuTemp
            cpu_temp_source = 'awcc.temp.1'
            chassis_fans_rpm = $fans
            load_avg = @()
            memory = $memory
            disks = $disks
            network = $network
            gpu_csv = $gpu
            warnings = $warnings.ToArray()
        }

        [Console]::WriteLine(($snapshot | ConvertTo-Json -Depth 5 -Compress))
        if ($intervalMs -eq 0) { break }
        do {
            $delay = [math]::Min(1000L, ($intervalMs - $cycle.ElapsedMilliseconds))
            if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
            if (-not (Test-Session)) { return }
        } while ($cycle.ElapsedMilliseconds -lt $intervalMs)
    }
} finally {
    if ($null -ne $awcc) { $awcc.Dispose() }
    if ($null -ne $counter) { $counter.Dispose() }
    if ($null -ne $powerCounter) { $powerCounter.Dispose() }
}
