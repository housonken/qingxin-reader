param(
  [Parameter(Mandatory = $true)][string]$DebuggerBaseUrl,
  [Parameter(Mandatory = $true)][string[]]$Files
)

$ErrorActionPreference = 'Stop'
$target = $null
for ($attempt = 0; $attempt -lt 30 -and -not $target; $attempt++) {
  try {
    $targets = Invoke-RestMethod "$DebuggerBaseUrl/json"
    $target = $targets | Where-Object { $_.type -eq 'page' } | Select-Object -First 1
  } catch { Start-Sleep -Milliseconds 250 }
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
  $socket.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text, $true, $token).GetAwaiter().GetResult()
  while ($true) {
    $stream = [IO.MemoryStream]::new()
    do {
      $buffer = [byte[]]::new(65536)
      $result = $socket.ReceiveAsync([ArraySegment[byte]]::new($buffer), $token).GetAwaiter().GetResult()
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
Invoke-Cdp 'DOM.setFileInputFiles' @{ files = $Files; objectId = $inputResult.result.objectId } | Out-Null
Invoke-Cdp 'Runtime.evaluate' @{
  expression = "window.__qingYueDroppedFiles=Array.from(window.__qingYueTestInput.files);window.chrome.webview.postMessage(JSON.stringify({action:'webDrop',count:window.__qingYueDroppedFiles.length}));"
  returnByValue = $true
} | Out-Null
Start-Sleep -Seconds 2

Invoke-Cdp 'Runtime.evaluate' @{ expression = "document.getElementById('continuousMode').click()"; returnByValue = $true } | Out-Null
Start-Sleep -Seconds 4
$continuous = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const a=[...document.querySelectorAll('.continuous-image')];const r=a.map(i=>i.getBoundingClientRect());return {count:a.length,rendered:a.every(i=>i.complete&&i.naturalWidth>0),reserved:a.every(i=>Number(i.getAttribute('width'))===i.naturalWidth&&Number(i.getAttribute('height'))===i.naturalHeight),seamless:r.every((x,i)=>i===0||Math.abs(r[i-1].bottom-x.top)<0.02),noUpscale:a.every((x,i)=>r[i].width<=x.naturalWidth+0.02),onlyImages:[...document.getElementById('continuous').children].every(x=>x.tagName==='IMG')};})()"
  returnByValue = $true
}

Invoke-Cdp 'Runtime.evaluate' @{
  expression = "window.__qingYueBaseWidths=[...document.querySelectorAll('.continuous-image')].map(i=>i.getBoundingClientRect().width)"
  returnByValue = $true
} | Out-Null
Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),r=w.getBoundingClientRect();w.dispatchEvent(new WheelEvent('wheel',{deltaY:-100,ctrlKey:true,clientX:r.left+r.width/2,clientY:r.top+r.height/2,bubbles:true,cancelable:true}));})()"
  returnByValue = $true
} | Out-Null
Start-Sleep -Seconds 1
$windowedZoom = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const a=[...document.querySelectorAll('.continuous-image')],r=a.map(i=>i.getBoundingClientRect());return {scaled:a.every((x,i)=>r[i].width>window.__qingYueBaseWidths[i]*1.1),toast:document.getElementById('toast').textContent};})()"
  returnByValue = $true
}
Invoke-Cdp 'Runtime.evaluate' @{ expression = "window.chrome.webview.postMessage(JSON.stringify({action:'toggleFullscreen'}))"; returnByValue = $true } | Out-Null
Start-Sleep -Seconds 1
Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),r=w.getBoundingClientRect();w.dispatchEvent(new WheelEvent('wheel',{deltaY:-100,ctrlKey:true,clientX:r.left+r.width/2,clientY:r.top+r.height/2,bubbles:true,cancelable:true}));})()"
  returnByValue = $true
} | Out-Null
Start-Sleep -Seconds 1
$continuousZoom = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const a=[...document.querySelectorAll('.continuous-image')],r=a.map(i=>i.getBoundingClientRect());return {scaled:a.every((x,i)=>r[i].width>window.__qingYueBaseWidths[i]*1.1),seamless:r.every((x,i)=>i===0||Math.abs(r[i-1].bottom-x.top)<0.02),toolbarScale:document.getElementById('toast').textContent};})()"
  returnByValue = $true
}
Invoke-Cdp 'Runtime.evaluate' @{ expression = "window.chrome.webview.postMessage(JSON.stringify({action:'toggleFullscreen'}))"; returnByValue = $true } | Out-Null
Start-Sleep -Seconds 1
$continuousReset = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),a=[...document.querySelectorAll('.continuous-image')],r=a.map(i=>i.getBoundingClientRect());return {reset:a.every((x,i)=>Math.abs(r[i].width*devicePixelRatio-Math.round(Math.min(x.naturalWidth,w.clientWidth*devicePixelRatio)))<0.1)};})()"
  returnByValue = $true
}

Invoke-Cdp 'Runtime.evaluate' @{ expression = "document.getElementById('fullscreenTop').click()"; returnByValue = $true } | Out-Null
Start-Sleep -Milliseconds 300
$continuousImmersive = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),r=w.getBoundingClientRect();w.dispatchEvent(new MouseEvent('mousemove',{clientX:r.right-2,clientY:r.top+20,bubbles:true}));w.dispatchEvent(new Event('scroll'));window.__qingYueScrollHeightBefore=w.scrollHeight;window.__qingYueThumbRatioBefore=w.clientHeight/w.scrollHeight;return {active:document.body.classList.contains('immersive'),toolbar:getComputedStyle(document.querySelector('.toolbar')).display,scrollbarWidth:getComputedStyle(w,'::-webkit-scrollbar').width,thumbColor:getComputedStyle(w,'::-webkit-scrollbar-thumb').backgroundColor,near:document.body.classList.contains('continuous-scrollbar-near'),scrolling:document.body.classList.contains('continuous-scrollbar-active')};})()"
  returnByValue = $true
}
Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),r=w.getBoundingClientRect();w.dispatchEvent(new WheelEvent('wheel',{deltaY:-100,ctrlKey:true,clientX:r.left+r.width/2,clientY:r.top+r.height/2,bubbles:true,cancelable:true}));})()"
  returnByValue = $true
} | Out-Null
Start-Sleep -Milliseconds 500
$scrollbarZoom = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),ratio=w.clientHeight/w.scrollHeight;window.__qingYueThumbRatioZoomed=ratio;window.__qingYueScrollHeightZoomed=w.scrollHeight;return {ratioBefore:window.__qingYueThumbRatioBefore,ratioAfter:ratio,shorter:ratio<window.__qingYueThumbRatioBefore,totalIncreased:w.scrollHeight>window.__qingYueScrollHeightBefore};})()"
  returnByValue = $true
}
Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),r=w.getBoundingClientRect();w.dispatchEvent(new WheelEvent('wheel',{deltaY:100,ctrlKey:true,clientX:r.left+r.width/2,clientY:r.top+r.height/2,bubbles:true,cancelable:true}));})()"
  returnByValue = $true
} | Out-Null
Start-Sleep -Milliseconds 500
$scrollbarRestore = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "(()=>{const w=document.getElementById('continuousWrap'),ratio=w.clientHeight/w.scrollHeight;return {ratioZoomed:window.__qingYueThumbRatioZoomed,ratioRestored:ratio,longer:ratio>window.__qingYueThumbRatioZoomed,totalDecreased:w.scrollHeight<window.__qingYueScrollHeightZoomed};})()"
  returnByValue = $true
}
Invoke-Cdp 'Runtime.evaluate' @{ expression = "document.querySelector('.continuous-image').click();document.getElementById('singleMode').click()"; returnByValue = $true } | Out-Null
Start-Sleep -Seconds 1
Invoke-Cdp 'Runtime.evaluate' @{ expression = "document.getElementById('singleImage').click()"; returnByValue = $true } | Out-Null
$singleImmersive = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "({active:document.body.classList.contains('immersive'),toolbar:getComputedStyle(document.querySelector('.toolbar')).display,bottom:getComputedStyle(document.querySelector('.single-bottom')).opacity,nav:getComputedStyle(document.querySelector('.nav')).opacity})"
  returnByValue = $true
}
Invoke-Cdp 'Runtime.evaluate' @{ expression = "document.getElementById('singleImage').click();document.getElementById('fullscreenTop').click()"; returnByValue = $true } | Out-Null
Start-Sleep -Milliseconds 300
Invoke-Cdp 'Runtime.evaluate' @{ expression = "window.appReceive({type:'folderLoaded',folder:'X:/synthetic/测试文件夹',files:[],settings:{mode:'continuous',sortBy:'name',ascending:true},restorePosition:false})"; returnByValue = $true } | Out-Null
$folderLabel = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "({text:document.getElementById('folderName').textContent,title:document.getElementById('folderName').title})"
  returnByValue = $true
}
Invoke-Cdp 'Runtime.evaluate' @{ expression = "window.__qingYueConfirmCalled=false;window.confirm=()=>{window.__qingYueConfirmCalled=true;return false};document.getElementById('closeFolder').click()"; returnByValue = $true } | Out-Null
Start-Sleep -Seconds 1
$closed = Invoke-Cdp 'Runtime.evaluate' @{
  expression = "({count:document.getElementById('count').textContent,label:document.getElementById('folderName').textContent,emptyVisible:!document.getElementById('empty').classList.contains('hidden'),closeHidden:document.getElementById('closeFolder').classList.contains('hidden'),confirmCalled:window.__qingYueConfirmCalled})"
  returnByValue = $true
}

$socket.CloseAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'done', $token).GetAwaiter().GetResult()
$socket.Dispose()

$c = $continuous.result.value
$wz = $windowedZoom.result.value
$cz = $continuousZoom.result.value
$cr = $continuousReset.result.value
$ci = $continuousImmersive.result.value
$sz = $scrollbarZoom.result.value
$sr = $scrollbarRestore.result.value
$si = $singleImmersive.result.value
$fl = $folderLabel.result.value
$fc = $closed.result.value
$passed = $c.count -eq $Files.Count -and $c.rendered -and $c.reserved -and $c.seamless -and $c.noUpscale -and $c.onlyImages `
  -and $wz.scaled -and $wz.toast -match '112%' -and $cz.scaled -and $cz.seamless -and $cr.reset `
  -and $ci.active -and $ci.toolbar -eq 'none' -and $ci.scrollbarWidth -eq '6px' -and $ci.thumbColor -ne 'rgba(0, 0, 0, 0)' -and $ci.near -and $ci.scrolling `
  -and $sz.shorter -and $sz.totalIncreased -and $sr.longer -and $sr.totalDecreased `
  -and $si.active -and $si.toolbar -eq 'none' -and $si.bottom -eq '0' -and $si.nav -eq '0' `
  -and $fl.text -eq '测试文件夹' -and $fl.title -eq '测试文件夹' `
  -and $fc.count -eq '0 张' -and $fc.label -eq '尚未选择文件夹' -and $fc.emptyVisible -and $fc.closeHidden -and -not $fc.confirmCalled

[pscustomobject]@{
  Continuous = $c
  WindowedZoom = $wz
  ContinuousZoom = $cz
  ContinuousReset = $cr
  ContinuousImmersive = $ci
  ScrollbarZoom = $sz
  ScrollbarRestore = $sr
  SingleImmersive = $si
  FolderLabel = $fl
  FolderClosed = $fc
  Passed = $passed
}
if (-not $passed) { exit 1 }
