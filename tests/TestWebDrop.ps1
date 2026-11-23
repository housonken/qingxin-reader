param(
  [Parameter(Mandatory = $true)][string]$DebuggerBaseUrl,
  [Parameter(Mandatory = $true)][string[]]$Files,
  [ValidateSet('image','pdf','book')][string]$ExpectKind = 'image'
)

$ErrorActionPreference = 'Stop'
$target = $null
for ($attempt = 0; $attempt -lt 30 -and -not $target; $attempt++) {
  try {
    $targets = Invoke-RestMethod "$DebuggerBaseUrl/json"
    $target = $targets | Where-Object { $_.type -eq 'page' } | Select-Object -First 1
  } catch {
    Start-Sleep -Milliseconds 250
  }
}
if (-not $target) { throw '未找到 WebView2 调试页面。' }

$socket = [System.Net.WebSockets.ClientWebSocket]::new()
$token = [Threading.CancellationToken]::None
$socket.ConnectAsync([Uri]$target.webSocketDebuggerUrl, $token).GetAwaiter().GetResult()
$script:messageId = 0

function Invoke-Cdp([string]$Method, [hashtable]$Parameters) {
  $script:messageId++
  $currentId = $script:messageId
  $payload = @{ id = $currentId; method = $Method; params = $Parameters } | ConvertTo-Json -Depth 12 -Compress
  $bytes = [Text.Encoding]::UTF8.GetBytes($payload)
  $segment = [ArraySegment[byte]]::new($bytes)
  $socket.SendAsync($segment, [Net.WebSockets.WebSocketMessageType]::Text, $true, $token).GetAwaiter().GetResult()

  while ($true) {
    $stream = [IO.MemoryStream]::new()
    do {
      $buffer = [byte[]]::new(65536)
      $receiveSegment = [ArraySegment[byte]]::new($buffer)
      $result = $socket.ReceiveAsync($receiveSegment, $token).GetAwaiter().GetResult()
      $stream.Write($buffer, 0, $result.Count)
    } while (-not $result.EndOfMessage)
    $response = [Text.Encoding]::UTF8.GetString($stream.ToArray()) | ConvertFrom-Json -Depth 20
    $stream.Dispose()
    if ($response.id -eq $currentId) {
      if ($response.error) { throw ($response.error | ConvertTo-Json -Compress) }
      return $response.result
    }
  }
}

$inputResult = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const i=document.createElement('input');i.type='file';i.multiple=true;window.__qingYueTestInput=i;return i})()"
  returnByValue = $false
}
$inputObjectId = $inputResult.result.objectId
if (-not $inputObjectId) { throw '无法创建测试文件输入对象。' }

Invoke-Cdp 'DOM.setFileInputFiles' @{ files = $Files; objectId = $inputObjectId } | Out-Null
Invoke-Cdp 'Runtime.evaluate' @{
  expression = "window.__qingYueDroppedFiles=Array.from(window.__qingYueTestInput.files);window.chrome.webview.postMessage(JSON.stringify({action:'webDrop',count:window.__qingYueDroppedFiles.length}));"
  returnByValue = $true
} | Out-Null

Start-Sleep -Seconds 2
$label = Invoke-Cdp 'Runtime.evaluate' @{ expression = "document.getElementById('folderName').textContent"; returnByValue = $true }
$count = Invoke-Cdp 'Runtime.evaluate' @{ expression = "document.getElementById('count').textContent"; returnByValue = $true }
$pdfVisible = Invoke-Cdp 'Runtime.evaluate' @{ expression = "!document.getElementById('pdfApp').classList.contains('hidden')"; returnByValue = $true }
$bookVisible = Invoke-Cdp 'Runtime.evaluate' @{ expression = "!document.getElementById('bookApp').classList.contains('hidden')"; returnByValue = $true }
$socket.CloseAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'done', $token).GetAwaiter().GetResult()
$socket.Dispose()

$passed = if ($ExpectKind -eq 'pdf') { $pdfVisible.result.value } elseif ($ExpectKind -eq 'book') { $bookVisible.result.value } else { $label.result.value -eq ('已拖入 ' + $Files.Count + ' 张图片') -and $count.result.value -eq ($Files.Count.ToString() + ' 张') }
[pscustomobject]@{
  FolderLabel = $label.result.value
  ImageCount = $count.result.value
  Expected = $ExpectKind
  Passed = $passed
}
