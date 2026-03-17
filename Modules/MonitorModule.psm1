function Get-SystemInfo {
    $cpu = Get-WmiObject Win32_Processor | Measure-Object -Property LoadPercentage -Average
    $mem = Get-WmiObject Win32_OperatingSystem
    $memUsed = [math]::Round(($mem.TotalVisibleMemorySize - $mem.FreePhysicalMemory) / 1MB, 2)
    $memTotal = [math]::Round($mem.TotalVisibleMemorySize / 1MB, 2)
    $memPercent = [math]::Round(($memUsed / $memTotal) * 100, 1)
    
    $disks = Get-WmiObject Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
        @{
            drive = $_.DeviceID
            label = $_.VolumeName
            totalGB = [math]::Round($_.Size / 1GB, 1)
            freeGB = [math]::Round($_.FreeSpace / 1GB, 1)
            usedPercent = [math]::Round((($_.Size - $_.FreeSpace) / $_.Size) * 100, 1)
        }
    }
    
    return @{
        timestamp = (Get-Date).ToString("o")
        hostname = $env:COMPUTERNAME
        os = $mem.Caption
        uptime = (Get-Date).AddMilliseconds(-[Environment]::TickCount).ToString("dd:hh:mm:ss")
        cpu = @{
            usage = $cpu.Average
            cores = (Get-WmiObject Win32_Processor).NumberOfCores
        }
        memory = @{
            usedGB = $memUsed
            totalGB = $memTotal
            usagePercent = $memPercent
        }
        disks = $disks
    }
}

function Get-NetworkStatus {
    $adapters = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | ForEach-Object {
        @{
            name = $_.Name
            status = $_.Status
            speed = "$($_.LinkSpeed)"
            ip = (Get-NetIPAddress -InterfaceIndex $_.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress
        }
    }
    
    $connections = Get-NetTCPConnection -State Established | 
        Where-Object { $_.OwningProcess -ne 4 } | 
        Select-Object -First 10 | ForEach-Object {
            $proc = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
            @{
                localAddr = $_.LocalAddress
                localPort = $_.LocalPort
                remoteAddr = $_.RemoteAddress
                remotePort = $_.RemotePort
                process = $proc.ProcessName
                pid = $_.OwningProcess
            }
        }
    
    return @{
        adapters = $adapters
        connections = $connections
    }
}

function Get-ServiceStatus {
    param(
        [string]$Filter = "*"
    )
    
    $services = Get-Service -Name $Filter -ErrorAction SilentlyContinue | 
        Select-Object -First 20 | ForEach-Object {
            @{
                name = $_.Name
                displayName = $_.DisplayName
                status = $_.Status.ToString()
                startType = $_.StartType.ToString()
            }
        }
    
    return @{
        filter = $Filter
        count = $services.Count
        services = $services
    }
}

function Get-ProcessList {
    param(
        [int]$Top = 10,
        [string]$SortBy = "CPU"
    )
    
    $processes = Get-Process | 
        Sort-Object -Property $SortBy -Descending | 
        Select-Object -First $Top | ForEach-Object {
            @{
                name = $_.ProcessName
                pid = $_.Id
                cpu = [math]::Round($_.CPU, 2)
                memoryMB = [math]::Round($_.WorkingSet64 / 1MB, 1)
                threads = $_.Threads.Count
                handles = $_.HandleCount
            }
        }
    
    return @{
        sortBy = $SortBy
        count = $processes.Count
        processes = $processes
    }
}

function Get-EventLogErrors {
    param(
        [int]$Hours = 24,
        [int]$MaxEvents = 20
    )
    
    $startTime = (Get-Date).AddHours(-$Hours)
    $events = Get-WinEvent -FilterHashtable @{
        LogName = 'Application', 'System'
        Level = 2 # Error
        StartTime = $startTime
    } -MaxEvents $MaxEvents -ErrorAction SilentlyContinue | ForEach-Object {
        @{
            time = $_.TimeCreated.ToString("o")
            log = $_.LogName
            source = $_.ProviderName
            id = $_.Id
            message = $_.Message.Substring(0, [Math]::Min(200, $_.Message.Length))
        }
    }
    
    return @{
        periodHours = $Hours
        count = $events.Count
        events = $events
    }
}

Export-ModuleMember -Function Get-SystemInfo, Get-NetworkStatus, Get-ServiceStatus, Get-ProcessList, Get-EventLogErrors