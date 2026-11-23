param(
  [Parameter(Mandatory = $true)][string]$DebuggerBaseUrl,
  [Parameter(Mandatory = $true)][ValidateSet('home','pdf','pdfprogress','txt','epub','bookprogress')][string]$Kind
)

$ErrorActionPreference = 'Stop'
$target = $null
for ($attempt = 0; $attempt -lt 40 -and -not $target; $attempt++) {
  try {
    $targets = Invoke-RestMethod "$DebuggerBaseUrl/json" -TimeoutSec 2
    $target = $targets | Where-Object { $_.type -eq 'page' -and $_.url -eq 'https://qingyue-app.example/index.html' } | Select-Object -First 1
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

function Evaluate([string]$Expression) {
  $result = Invoke-Cdp 'Runtime.evaluate' @{ expression = $Expression; returnByValue = $true; awaitPromise = $true }
  return $result.result.value
}

if ($Kind -eq 'home') {
  Start-Sleep -Seconds 2
  $initial = Evaluate "({home:!document.getElementById('home').classList.contains('hidden'),cards:document.querySelectorAll('.home-card').length,imageHidden:document.getElementById('imageApp').classList.contains('hidden'),pdfHidden:document.getElementById('pdfApp').classList.contains('hidden'),bookHidden:document.getElementById('bookApp').classList.contains('hidden'),viewport:innerWidth})"
  Evaluate "document.getElementById('homeBook').click()" | Out-Null
  $bookFits = Evaluate "document.querySelector('#bookApp .toolbar').scrollWidth<=document.querySelector('#bookApp .toolbar').clientWidth"
  Evaluate "document.getElementById('bookHome').click();document.getElementById('homePdf').click()" | Out-Null
  $pdfFits = Evaluate "document.querySelector('#pdfApp .toolbar').scrollWidth<=document.querySelector('#pdfApp .toolbar').clientWidth"
  Evaluate "document.getElementById('pdfHome').click();document.getElementById('homeImage').click()" | Out-Null
  $imageFits = Evaluate "document.querySelector('#imageApp .toolbar').scrollWidth<=document.querySelector('#imageApp .toolbar').clientWidth"
  Evaluate "document.getElementById('imageHome').click()" | Out-Null
  $value = [pscustomobject]@{ Initial=$initial; BookFits=$bookFits; PdfFits=$pdfFits; ImageFits=$imageFits }
  $passed = $initial.home -and $initial.cards -eq 3 -and $initial.imageHidden -and $initial.pdfHidden -and $initial.bookHidden -and $bookFits -and $pdfFits -and $imageFits
}
elseif ($Kind -eq 'pdfprogress') {
  for ($i=0; $i -lt 80; $i++) { if ((Evaluate "document.getElementById('pdfPageTotal').textContent") -eq '/ 3') { break }; Start-Sleep -Milliseconds 250 }
  Start-Sleep -Seconds 1
  $value = Evaluate "({page:document.getElementById('pdfPageInput').value,zoom:document.getElementById('pdfZoomReset').textContent,single:!document.getElementById('pdfSingle').classList.contains('hidden')})"
  $passed = $value.page -eq '2' -and $value.zoom -eq '120%' -and $value.single
}
elseif ($Kind -eq 'pdf') {
  for ($i=0; $i -lt 80; $i++) { if ((Evaluate "document.querySelectorAll('.pdf-page').length") -eq 3) { break }; Start-Sleep -Milliseconds 250 }
  Start-Sleep -Seconds 1
  $continuous = Evaluate "({module:!document.getElementById('pdfApp').classList.contains('hidden'),pages:document.querySelectorAll('.pdf-page').length,total:document.getElementById('pdfPageTotal').textContent,canvas:[...document.querySelectorAll('.pdf-page canvas')].some(c=>c.width>0)})"
  Evaluate "document.getElementById('pdfSingleMode').click()" | Out-Null
  Start-Sleep -Seconds 1
  $singleBefore = Evaluate "({visible:!document.getElementById('pdfSingle').classList.contains('hidden'),width:document.getElementById('pdfSingleCanvas').style.width,height:document.getElementById('pdfSingleCanvas').style.height,page:document.getElementById('pdfPageInput').value})"
  Evaluate "document.getElementById('pdfNext').click();document.getElementById('pdfZoomIn').click()" | Out-Null
  Start-Sleep -Seconds 1
  $afterNext = Evaluate "({page:document.getElementById('pdfPageInput').value,zoom:document.getElementById('pdfZoomReset').textContent})"
  Evaluate "document.getElementById('pdfRotate').click()" | Out-Null
  Start-Sleep -Seconds 1
  $rotated = Evaluate "({width:document.getElementById('pdfSingleCanvas').style.width,height:document.getElementById('pdfSingleCanvas').style.height})"
  Evaluate "window.__readerConfirm=false;window.confirm=()=>{window.__readerConfirm=true;return false};document.getElementById('pdfHome').click()" | Out-Null
  $returned = Evaluate "({home:!document.getElementById('home').classList.contains('hidden'),confirm:window.__readerConfirm})"
  $value = [pscustomobject]@{ Continuous=$continuous; Single=$singleBefore; AfterNext=$afterNext; Rotated=$rotated; Returned=$returned }
  $passed = $continuous.module -and $continuous.pages -eq 3 -and $continuous.total -eq '/ 3' -and $continuous.canvas `
    -and $singleBefore.visible -and $afterNext.page -eq '2' -and $afterNext.zoom -eq '120%' `
    -and $singleBefore.width -ne $rotated.width -and $singleBefore.height -ne $rotated.height -and $returned.home -and -not $returned.confirm
}
elseif ($Kind -eq 'bookprogress') {
  for ($i=0; $i -lt 80; $i++) { if (-not (Evaluate "document.getElementById('bookPaged').classList.contains('hidden')")) { break }; Start-Sleep -Milliseconds 250 }
  Start-Sleep -Seconds 1
  $value = Evaluate "({paged:!document.getElementById('bookPaged').classList.contains('hidden'),font:getComputedStyle(document.getElementById('bookPageFrame').contentDocument.body).fontSize,status:document.getElementById('bookStatus').textContent})"
  $passed = $value.paged -and $value.font -eq '20px' -and $value.status.Contains('· 2/')
}
else {
  $expected = if ($Kind -eq 'epub') { 2 } else { 4 }
  for ($i=0; $i -lt 80; $i++) {
    if (Evaluate "document.querySelectorAll('.toc-item').length===$expected && !document.getElementById('bookApp').classList.contains('hidden')") { break }
    Start-Sleep -Milliseconds 125
  }
  Evaluate "document.getElementById('bookContinuousMode').click()" | Out-Null
  for ($i=0; $i -lt 80; $i++) { if ((Evaluate "document.querySelectorAll('#bookScroll iframe').length") -eq $expected) { break }; Start-Sleep -Milliseconds 250 }
  Start-Sleep -Seconds 2
  $continuous = Evaluate "({module:!document.getElementById('bookApp').classList.contains('hidden'),frames:document.querySelectorAll('#bookScroll iframe').length,toc:document.querySelectorAll('.toc-item').length,firstText:document.querySelector('#bookScroll iframe')?.contentDocument?.body?.innerText||''})"
  Evaluate "document.getElementById('bookSearch').click();document.getElementById('searchInput').value='关键词';document.getElementById('searchGo').click()" | Out-Null
  $search = Evaluate "document.querySelectorAll('.search-result').length"
  Evaluate "document.getElementById('sidebarClose').click();document.getElementById('bookPagedMode').click()" | Out-Null
  Start-Sleep -Seconds 2
  $paged = Evaluate "({visible:!document.getElementById('bookPaged').classList.contains('hidden'),text:document.getElementById('bookPageFrame').contentDocument?.body?.innerText||'',status:document.getElementById('bookStatus').textContent,fontBefore:getComputedStyle(document.getElementById('bookPageFrame').contentDocument.body).fontSize})"
  $pageTurned = $true
  if ($Kind -eq 'txt') {
    Evaluate "document.getElementById('bookNext').click()" | Out-Null
    Start-Sleep -Milliseconds 500
    $pageTurned = (Evaluate "document.getElementById('bookStatus').textContent.includes('· 2/')")
  }
  Evaluate "document.getElementById('bookFontIn').click()" | Out-Null
  Start-Sleep -Seconds 1
  $fontAfter = Evaluate "getComputedStyle(document.getElementById('bookPageFrame').contentDocument.body).fontSize"
  Evaluate "window.__readerConfirm=false;window.confirm=()=>{window.__readerConfirm=true;return false};document.getElementById('bookHome').click()" | Out-Null
  $returned = Evaluate "({home:!document.getElementById('home').classList.contains('hidden'),confirm:window.__readerConfirm})"
  $value = [pscustomobject]@{ Continuous=$continuous; SearchResults=$search; Paged=$paged; PageTurned=$pageTurned; FontAfter=$fontAfter; Returned=$returned }
  $passed = $continuous.module -and $continuous.frames -eq $expected -and $continuous.toc -eq $expected -and $continuous.firstText.Length -gt 10 `
    -and $search -gt 0 -and $paged.visible -and $paged.text.Length -gt 10 -and $pageTurned -and $paged.fontBefore -ne $fontAfter -and $returned.home -and -not $returned.confirm
}

$socket.CloseAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'done', $token).GetAwaiter().GetResult()
$socket.Dispose()
[pscustomobject]@{ Kind=$Kind; Value=$value; Passed=$passed }
