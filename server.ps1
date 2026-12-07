$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root = $PSScriptRoot
$site = Join-Path $root 'site'
$versionFile = Join-Path $site 'version.json'
$raw = 'https://raw.githubusercontent.com/gymsas50-lgtm/new-game/main/site/version.json'
$archive = 'https://codeload.github.com/gymsas50-lgtm/new-game/zip/refs/heads/main'
$script:lastCheck = [datetime]::MinValue
$script:online = $false
$script:message = 'Ожидание GitHub'
function Get-Version {
    try { return (Get-Content $versionFile -Raw | ConvertFrom-Json).version } catch { return 'unknown' }
}
function Update-Site {
    $script:lastCheck = Get-Date
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('new-game-' + [guid]::NewGuid())
    try {
        $remote = Invoke-RestMethod -Uri ($raw + '?t=' + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) -TimeoutSec 5 -Headers @{'Cache-Control'='no-cache'}
        if (-not $remote.version) { throw 'Missing version' }
        if ($remote.version -ne (Get-Version)) {
            New-Item -ItemType Directory $temp | Out-Null
            $zip = Join-Path $temp 'update.zip'
            Invoke-WebRequest -UseBasicParsing -Uri $archive -OutFile $zip -TimeoutSec 30
            Expand-Archive -LiteralPath $zip -DestinationPath $temp
            $download = Join-Path $temp 'new-game-main/site'
            $downloadVersion = Join-Path $download 'version.json'
            if (-not (Test-Path (Join-Path $download 'index.html'))) { throw 'Invalid update' }
            if ((Get-Content $downloadVersion -Raw | ConvertFrom-Json).version -ne $remote.version) { throw 'Version mismatch; retry later' }
            Get-ChildItem $download | Where-Object { $_.Name -ne 'version.json' } | Copy-Item -Destination $site -Recurse -Force
            Copy-Item $downloadVersion $versionFile -Force
            Write-Host ('Updated to ' + $remote.version) -ForegroundColor Green
        }
        $script:online = $true
        $script:message = 'Актуальная версия'
    } catch {
        $script:online = $false
        $script:message = 'GitHub недоступен — локальная версия'
        Write-Host ('Update: ' + $_.Exception.Message) -ForegroundColor Yellow
    } finally {
        if (Test-Path $temp) { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
$listener = $null
foreach ($port in  @(8765,8766,8767,8768,8769)) {
    try {
        $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $port)
        $listener.Start()
        break
    } catch { $listener = $null }
}
if (-not $listener) { throw 'Ports 8765-8769 are busy. Close an older server and retry.' }
$url = 'http://localhost:' + $port + '/'
Write-Host ''
Write-Host 'NEW GAME - LOCAL SERVER' -ForegroundColor Green
Write-Host $url
Write-Host 'Keep this window open. Close it to stop the server.'
Write-Host 'Updates: GitHub main, every 20 seconds.'
Start-Process $url
try {
    while ($true) {
        if (((Get-Date) - $script:lastCheck).TotalSeconds -ge 20) { Update-Site }
        if (-not $listener.Pending()) { Start-Sleep -Milliseconds 60; continue }
        $client = $listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 3000
            $client.SendTimeout = 3000
            $stream = $client.GetStream()
            $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII, $false, 1024, $true)
            $line = $reader.ReadLine()
            if (-not $line) { continue }
            do { $header = $reader.ReadLine() } while ($header)
            $request = $line.Split(' ')
            $path = $request[1].Split('?')[0]
            $status = '200 OK'
            $type = 'text/html; charset=utf-8'
            if ($path -eq '/__status') {
                if ($request[1] -match 'check=1') { Update-Site }
                $json = @{version=(Get-Version); online=$script:online; message=$script:message} | ConvertTo-Json -Compress
                $bytes = [Text.Encoding]::UTF8.GetBytes($json)
                $type = 'application/json; charset=utf-8'
            } elseif ($path -eq '/' -or $path -eq '/index.html') {
                $bytes = [IO.File]::ReadAllBytes((Join-Path $site 'index.html'))
            } elseif ($path -eq '/version.json') {
                $bytes = [IO.File]::ReadAllBytes($versionFile)
                $type = 'application/json; charset=utf-8'
            } else {
                $status = '404 Not Found'
                $bytes = [Text.Encoding]::UTF8.GetBytes('Not found')
                $type = 'text/plain; charset=utf-8'
            }
            $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: $type`r`nContent-Length: $($bytes.Length)`r`nCache-Control: no-store`r`nConnection: close`r`nX-Content-Type-Options: nosniff`r`n`r`n")
            $stream.Write($head, 0, $head.Length)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        } catch { Write-Host ('Request: ' + $_.Exception.Message) -ForegroundColor Yellow }
        finally { $client.Close() }
    }
} finally { $listener.Stop() }
