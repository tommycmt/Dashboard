param(
    [int]$Port = 0
)

if ($Port -eq 0 -and $args -match '-port=(\d+)') {
    $Port = [int]$Matches[1]
}

if ($Port -eq 0) {
    $Port = 8080
}

$ErrorActionPreference = "Stop"

$BasePath = $PSScriptRoot
$ModulesPath = Join-Path $PSScriptRoot "Modules"

function Import-MonitorModules {
    if (Test-Path $ModulesPath) {
        Get-ChildItem -Path $ModulesPath -Filter "*.psm1" | ForEach-Object {
            Import-Module $_.FullName -Force
            Write-Host "[+] Loaded module: $($_.BaseName)" -ForegroundColor Green
        }
    }
}

function Get-AvailableMonitors {
    $monitors = @()
    
    Get-Command -CommandType Function -Module MonitorModule -ErrorAction SilentlyContinue | ForEach-Object {
        $monitors += @{
            name = $_.Name
            type = "module"
            source = "MonitorModule"
        }
    }
    
    $scriptsPath = Join-Path $PSScriptRoot "Scripts"
    if (Test-Path $scriptsPath) {
        Get-ChildItem -Path $scriptsPath -Filter "*.ps1" | ForEach-Object {
            $monitors += @{
                name = $_.BaseName
                type = "script"
                source = "Scripts\$($_.Name)"
            }
        }
    }
    
    return $monitors
}

function Invoke-Monitor {
    param(
        [string]$Name,
        [hashtable]$Params = @{}
    )
    
    try {
        $cmd = Get-Command -Name $Name -ErrorAction SilentlyContinue
        if ($cmd) {
            $result = & $Name @Params
            return $result
        }
        
        $scriptPath = Join-Path (Join-Path $PSScriptRoot "Scripts") "$Name.ps1"
        if (Test-Path $scriptPath) {
            $result = & $scriptPath @Params
            return $result
        }
        
        throw "Monitor '$Name' not found"
    }
    catch {
        return @{
            error = $true
            message = $_.Exception.Message
        }
    }
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Prefixes.Add("http://127.0.0.1:$Port/")

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Monitor Dashboard API Server" -ForegroundColor Cyan
Write-Host "  Port: $Port" -ForegroundColor Cyan
Write-Host "  Path: $BasePath" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

Import-MonitorModules

Write-Host "`nAPI Endpoints:" -ForegroundColor Yellow
Write-Host "  GET  /                    - Dashboard UI"
Write-Host "  GET  /api/monitors        - List available monitors"
Write-Host "  GET  /api/run/<name>      - Run specific monitor"
Write-Host "  POST /api/run/<name>      - Run with params"
Write-Host "  GET  /api/health          - Health check"
Write-Host "  POST /api/email/preview   - Generate email preview"
Write-Host "  POST /api/email/send      - Send email via Outlook`n" -ForegroundColor Yellow

$listener.Start()

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        $request = $context.Request
        $response = $context.Response
        
        $path = $request.Url.AbsolutePath.TrimEnd('/')
        if ($path -eq "") { $path = "/" }
        
        Write-Host "[$($request.HttpMethod)] $path" -ForegroundColor Gray
        
        try {
            # CORS headers
            $response.Headers.Add("Access-Control-Allow-Origin", "*")
            $response.Headers.Add("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            $response.Headers.Add("Access-Control-Allow-Headers", "Content-Type")
            
            if ($request.HttpMethod -eq "OPTIONS") {
                $response.StatusCode = 200
                $response.Close()
                continue
            }
            
            switch -Regex ($path) {
                '^/api/monitors$' {
                    $response.ContentType = "application/json"
                    $result = Get-AvailableMonitors
                    $buffer = [System.Text.Encoding]::UTF8.GetBytes(($result | ConvertTo-Json -Depth 3))
                    $response.StatusCode = 200
                }
                
                '^/api/run/([^/]+)$' {
                    $response.ContentType = "application/json"
                    $monitorName = $Matches[1]
                    
                    $params = @{}
                    if ($request.QueryString.HasKeys()) {
                        $request.QueryString.AllKeys | ForEach-Object {
                            $params[$_] = $request.QueryString[$_]
                        }
                    }
                    
                    if ($request.HttpMethod -eq "POST") {
                        $bodyStream = New-Object System.IO.MemoryStream
                        $request.InputStream.CopyTo($bodyStream)
                        $bodyJson = [System.Text.Encoding]::UTF8.GetString($bodyStream.ToArray())
                        if ($bodyJson) {
                            $bodyParams = $bodyJson | ConvertFrom-Json -AsHashtable -ErrorAction SilentlyContinue
                            if ($bodyParams) {
                                $params += $bodyParams
                            }
                        }
                    }
                    
                    $result = Invoke-Monitor -Name $monitorName -Params $params
                    $buffer = [System.Text.Encoding]::UTF8.GetBytes(($result | ConvertTo-Json -Depth 5 -Compress))
                    $response.StatusCode = 200
                }
                
                '^/api/health$' {
                    $response.ContentType = "application/json"
                    $result = @{
                        status     = "ok"
                        timestamp  = (Get-Date).ToString("o")
                        uptime     = (Get-Date).ToString("o")
                        monitors   = (Get-AvailableMonitors).Count
                    }
                    $buffer = [System.Text.Encoding]::UTF8.GetBytes(($result | ConvertTo-Json))
                    $response.StatusCode = 200
                }
                
                '^/api/email/preview$' {
                    $response.ContentType = "application/json"
                    
                    $bodyStream = New-Object System.IO.MemoryStream
                    $request.InputStream.CopyTo($bodyStream)
                    $bodyJson = [System.Text.Encoding]::UTF8.GetString($bodyStream.ToArray())
                    $bodyParams = $bodyJson | ConvertFrom-Json -AsHashtable
                    
                    $monitorName = $bodyParams.monitorName
                    $monitorData = $bodyParams.data
                    
                    $emailBody = @"
<h2>Monitor Dashboard Report</h2>
<p><strong>Monitor:</strong> $monitorName</p>
<p><strong>Time:</strong> $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')</p>
<hr>
<pre>$($monitorData | ConvertTo-Json -Depth 5)</pre>
"@
                    
                    $result = @{
                        to = $bodyParams.to
                        subject = "Monitor Report: $monitorName"
                        body = $emailBody
                    }
                    $buffer = [System.Text.Encoding]::UTF8.GetBytes(($result | ConvertTo-Json -Depth 5))
                    $response.StatusCode = 200
                }
                
                '^/api/email/send$' {
                    $response.ContentType = "application/json"
                    
                    $bodyStream = New-Object System.IO.MemoryStream
                    $request.InputStream.CopyTo($bodyStream)
                    $bodyJson = [System.Text.Encoding]::UTF8.GetString($bodyStream.ToArray())
                    $bodyParams = $bodyJson | ConvertFrom-Json -AsHashtable
                    
                    try {
                        $outlook = New-Object -ComObject Outlook.Application
                        $mail = $outlook.CreateItem(0) # 0 = olMailItem
                        $mail.To = $bodyParams.to
                        $mail.Subject = $bodyParams.subject
                        $mail.HTMLBody = $bodyParams.body
                        $mail.Display()
                        
                        $result = @{
                            success = $true
                            message = "Email draft opened in Outlook"
                        }
                        $buffer = [System.Text.Encoding]::UTF8.GetBytes(($result | ConvertTo-Json))
                        $response.StatusCode = 200
                    }
                    catch {
                        $result = @{
                            success = $false
                            error = $_.Exception.Message
                        }
                        $buffer = [System.Text.Encoding]::UTF8.GetBytes(($result | ConvertTo-Json))
                        $response.StatusCode = 500
                    }
                }
                
                default {
                    $filePath = $path -replace '^/', ''
                    if ($filePath -eq "") { $filePath = "index.html" }
                    $fullPath = Join-Path $BasePath $filePath
                    
                    if (Test-Path $fullPath -PathType Leaf) {
                        $ext = [System.IO.Path]::GetExtension($fullPath).ToLower()
                        $contentTypes = @{
                            '.html' = 'text/html'
                            '.css' = 'text/css'
                            '.js' = 'application/javascript'
                            '.json' = 'application/json'
                            '.png' = 'image/png'
                            '.jpg' = 'image/jpeg'
                            '.ico' = 'image/x-icon'
                        }
                        $response.ContentType = $contentTypes[$ext]
                        if (-not $response.ContentType) { $response.ContentType = "text/plain" }
                        
                        $buffer = [System.IO.File]::ReadAllBytes($fullPath)
                        $response.StatusCode = 200
                    }
                    else {
                        $response.ContentType = "application/json"
                        $result = @{
                            error = "Not Found"
                            path = $path
                            available = @("/", "/api/monitors", "/api/run/<name>", "/api/health")
                        }
                        $buffer = [System.Text.Encoding]::UTF8.GetBytes(($result | ConvertTo-Json))
                        $response.StatusCode = 404
                    }
                }
            }
            
            $response.ContentLength64 = $buffer.Length
            $response.OutputStream.Write($buffer, 0, $buffer.Length)
        }
        catch {
            Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
            $response.StatusCode = 500
            $errorResult = @{ error = $_.Exception.Message }
            $buffer = [System.Text.Encoding]::UTF8.GetBytes(($errorResult | ConvertTo-Json))
            $response.ContentLength64 = $buffer.Length
            $response.OutputStream.Write($buffer, 0, $buffer.Length)
        }
        finally {
            $response.Close()
        }
    }
}
finally {
    $listener.Stop()
    $listener.Close()
    Write-Host "`nServer stopped." -ForegroundColor Yellow
}