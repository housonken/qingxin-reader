# Only launch viewer instances with an isolated settings directory.
$script:testProject = $PSScriptRoot
$script:testWorkspace = Split-Path -Parent $PSScriptRoot
$script:testTemp = $null
$script:testInstances = [Collections.Generic.List[object]]::new()
$script:appVariables = @('USERPROFILE','LOCALAPPDATA','WEBVIEW2_USER_DATA_FOLDER','WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS')
$script:prodSettings = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'QingYueImageViewer\settings.json'
$script:prodHash = if (Test-Path -LiteralPath $script:prodSettings) { (Get-FileHash -LiteralPath $script:prodSettings).Hash }

function New-ViewerProfile([string]$Name) {
    if ($Name -notmatch '^[a-zA-Z0-9-]+$') { throw "Invalid test profile name: $Name" }
    if (!$script:testTemp) {
        $script:testTemp = (New-Item -ItemType Directory -Path (Join-Path $script:testWorkspace ('.QingYue-test-' + [Guid]::NewGuid().ToString('N')))).FullName
    }
    $homeDir = Join-Path $script:testTemp $Name
    $localDir = Join-Path $homeDir 'AppData\Local'
    $settingsDir = Join-Path $localDir 'QingYueImageViewer'
    New-Item -ItemType Directory -Force -Path $settingsDir | Out-Null
    [pscustomobject]@{ Home=$homeDir; Local=$localDir; Settings=(Join-Path $settingsDir 'settings.json') }
}

function Start-TestViewer([string]$Exe, $Profile, [string]$OpenPath, [switch]$Visible, [switch]$Maximized) {
    $Exe = (Resolve-Path -LiteralPath $Exe).Path
    $oldEnv = @{}
    foreach ($name in $script:appVariables) { $oldEnv[$name] = [Environment]::GetEnvironmentVariable($name,'Process') }
    $portProbe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $portProbe.Start()
        $port = $portProbe.LocalEndpoint.Port
    } finally { $portProbe.Stop() }
    try {
        $env:USERPROFILE = $Profile.Home
        $env:LOCALAPPDATA = $Profile.Local
        $probe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $resolvedLocal = (& $probe -NoProfile -Command '[Console]::WriteLine([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData))' | Out-String).Trim()
        if ($resolvedLocal -ne $Profile.Local -or $Profile.Settings -eq $script:prodSettings) {
            throw 'Windows did not isolate LocalAppData. The test reader was not launched.'
        }
        $env:WEBVIEW2_USER_DATA_FOLDER = Join-Path $Profile.Local ('WebView2-test-' + $port)
        $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=$port --remote-debugging-address=127.0.0.1 --disable-background-networking"
        $params = @{FilePath=$Exe;WorkingDirectory=(Split-Path -Parent $Exe);PassThru=$true;WindowStyle='Hidden'}
        if ($OpenPath) { $params.ArgumentList = @('"' + (Resolve-Path -LiteralPath $OpenPath).Path + '"') }
        if ($Visible) { $params.WindowStyle = 'Normal' }
        if ($Maximized) { $params.WindowStyle = 'Maximized' }
        $process = Start-Process @params
    } finally {
        foreach ($name in $script:appVariables) { [Environment]::SetEnvironmentVariable($name,$oldEnv[$name],'Process') }
    }
    $url = "http://127.0.0.1:$port"
    $instance = [pscustomobject]@{Process=$process;BaseUrl=$url;Socket=$null;Id=0;Profile=$Profile}
    $script:testInstances.Add($instance)
    $target = $null
    for ($i=0; $i -lt 80 -and !$target; $i++) {
        if ($process.HasExited) { throw "Viewer exited during startup: $($process.ExitCode)" }
        try {
            $targets = Invoke-RestMethod -Uri "$url/json" -TimeoutSec 1
            $target = $targets | Where-Object { $_.type -eq 'page' -and $_.url -eq 'https://qingyue-app.example/index.html' } | Select-Object -First 1
        } catch {}
        if (!$target) { Start-Sleep -Milliseconds 160 }
    }
    if (!$target) { throw "No test WebView2 page at $url (PID $($process.Id))" }
    $instance.Socket = [Net.WebSockets.ClientWebSocket]::new()
    $timeout = [Threading.CancellationTokenSource]::new(6000)
    try { $instance.Socket.ConnectAsync([Uri]$target.webSocketDebuggerUrl,$timeout.Token).GetAwaiter().GetResult() | Out-Null }
    finally { $timeout.Dispose() }
    Wait-Viewer $instance 'typeof window.appReceive==="function"'
    $instance
}

function Invoke-ViewerProtocol($Viewer, [string]$Method, [hashtable]$Parameters) {
    $Viewer.Id++
    $message = @{id=$Viewer.Id;method=$Method;params=$Parameters} | ConvertTo-Json -Depth 12 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($message)
    $timeout = [Threading.CancellationTokenSource]::new(12000)
    try {
        $Viewer.Socket.SendAsync([ArraySegment[byte]]::new($bytes),[Net.WebSockets.WebSocketMessageType]::Text,$true,$timeout.Token).GetAwaiter().GetResult() | Out-Null
        while ($true) {
            $buffer = [byte[]]::new(65536)
            $stream = [IO.MemoryStream]::new()
            try {
                do {
                    $read = $Viewer.Socket.ReceiveAsync([ArraySegment[byte]]::new($buffer),$timeout.Token).GetAwaiter().GetResult()
                    if ($read.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) { throw 'Test WebView2 socket closed' }
                    $stream.Write($buffer,0,$read.Count)
                } until ($read.EndOfMessage)
                $reply = [Text.Encoding]::UTF8.GetString($stream.ToArray()) | ConvertFrom-Json -Depth 20
            } finally { $stream.Dispose() }
            if ($reply.id -ne $Viewer.Id) { continue }
            if ($reply.error) { throw ($reply.error | ConvertTo-Json -Compress) }
            return $reply.result
        }
    } finally { $timeout.Dispose() }
}

function Read-Viewer($Viewer, [string]$Expression) {
    $result = Invoke-ViewerProtocol $Viewer 'Runtime.evaluate' @{expression=$Expression;returnByValue=$true;awaitPromise=$true}
    if ($result.exceptionDetails) { throw ($result.exceptionDetails.exception.description ?? $result.exceptionDetails.text) }
    $result.result.value
}

function Wait-Viewer($Viewer, [string]$Expression) {
    for ($attempt=0; $attempt -lt 80; $attempt++) {
        if (Read-Viewer $Viewer $Expression) { return }
        Start-Sleep -Milliseconds 125
    }
    throw "Viewer state not reached: $Expression"
}

function Open-TestDrop($Viewer, [string[]]$Paths) {
    $input = Invoke-ViewerProtocol $Viewer 'Runtime.evaluate' @{
        expression='(()=>{const input=document.createElement("input");input.type="file";input.multiple=true;window.testDropInput=input;return input})()'
    }
    Invoke-ViewerProtocol $Viewer 'DOM.setFileInputFiles' @{files=$Paths;objectId=$input.result.objectId} | Out-Null
    Read-Viewer $Viewer 'window.__qingYueDroppedFiles=Array.from(window.testDropInput.files);window.chrome.webview.postMessage(JSON.stringify({action:"webDrop",count:window.__qingYueDroppedFiles.length}))' | Out-Null
}

function Read-TestSettings($Profile) {
    if (Test-Path -LiteralPath $Profile.Settings -PathType Leaf) {
        return (Get-Content -Raw -LiteralPath $Profile.Settings | ConvertFrom-Json -AsHashtable)
    }
    return @{}
}

function Stop-TestViewer($Viewer) {
    if ($Viewer.Socket) { $Viewer.Socket.Dispose();$Viewer.Socket=$null }
    if (!$Viewer.Process.HasExited) { $Viewer.Process.Kill();$null=$Viewer.Process.WaitForExit(3000) }
}

function Clear-ViewerTests {
    foreach ($viewer in $script:testInstances) { Stop-TestViewer $viewer }
    if ($script:testTemp -and (Test-Path -LiteralPath $script:testTemp)) {
        $dir = Get-Item -LiteralPath (Resolve-Path -LiteralPath $script:testTemp).Path -Force
        if ($dir.Parent.FullName -ne $script:testWorkspace -or $dir.Name -notmatch '^\.QingYue-test-[0-9a-f]{32}$' -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Unexpected test directory, refusing to remove it.'
        }
        for ($i=0; $i -lt 10; $i++) {
            try { Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction Stop; break }
            catch {
                if ($i -eq 9) { Write-Warning "Temporary WebView2 files still in use at $($dir.FullName)"; break }
                Start-Sleep -Milliseconds 250
            }
        }
    }
    $finalHash = if (Test-Path -LiteralPath $script:prodSettings) { (Get-FileHash -LiteralPath $script:prodSettings).Hash }
    if ($finalHash -ne $script:prodHash) { throw 'The real user settings changed during the tests.' }
}
