param(
    [Parameter(Mandatory=$true)][string]$AppPath,
    [ValidateSet('Books','Parallel','Fullscreen','Pointer','Layout','Smoke')][string[]]$Case = @('Books','Parallel','Fullscreen','Pointer','Layout','Smoke'),
    [ValidateSet('','Image','Book','Pdf')][string]$Desktop = '',
    [int]$ExpectedPdfPage = 0
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ViewerTestSupport.ps1')
$fixtures = Join-Path $PSScriptRoot 'test-fixtures'
$jpg = Join-Path $fixtures '日本語测试\测试 图片 #1.jpg'
$images = @(Get-ChildItem -LiteralPath (Split-Path -Parent $jpg) -File | Sort-Object Name | Select-Object -ExpandProperty FullName)
$txt = Join-Path $fixtures 'reader\轻阅测试文本.txt'
$epub = Join-Path $fixtures 'reader\轻阅测试电子书.epub'
$pdf = Join-Path $fixtures 'reader\轻阅测试文档.pdf'
$app = (Resolve-Path -LiteralPath $AppPath).Path
$script:failures = 0

function Check([string]$Name, [bool]$OK, $Details) {
    if (!$OK) { $script:failures++ }
    [pscustomobject]@{Test=$Name;Passed=$OK;Details=$Details} | ConvertTo-Json -Depth 10 -Compress | Write-Host
}

function Wait-Book($Viewer, [string]$Name) {
    $value = ConvertTo-Json $Name -Compress
    Wait-Viewer $Viewer "document.getElementById('bookName').textContent === $value"
}

function Read-PagedBook($Viewer) {
    Wait-Viewer $Viewer '!document.getElementById("bookPaged").classList.contains("hidden") && document.getElementById("bookPageFrame").contentDocument?.body?.innerText?.trim().length>10'
    Read-Viewer $Viewer '(()=>{const f=document.getElementById("bookPageFrame");return {url:f.contentDocument.URL,hasSrcdoc:f.hasAttribute("srcdoc"),text:f.contentDocument.body.innerText.slice(0,90)}})()'
}

function Check-CurrentBook($Viewer, [string]$Mode, [string]$Needle, [string]$Other) {
    if ($Mode -eq 'paged') {
        Read-Viewer $Viewer 'document.getElementById("bookPagedMode").click()' | Out-Null
        $result = Read-PagedBook $Viewer
    } else {
        Read-Viewer $Viewer 'document.getElementById("bookContinuousMode").click()' | Out-Null
        Wait-Viewer $Viewer 'document.querySelector("#bookScroll iframe")?.contentDocument?.body?.innerText?.trim().length>10'
        $result = Read-Viewer $Viewer '({text:document.querySelector("#bookScroll iframe").contentDocument.body.innerText.slice(0,90)})'
    }
    Check "Current book in $Mode ($Needle)" ($result.text.Contains($Needle) -and !$result.text.Contains($Other)) $result
}

function Test-Books {
    $v = Start-TestViewer $app (New-ViewerProfile 'books') $txt
    try {
        Wait-Book $v '轻阅测试文本'
        Check-CurrentBook $v 'paged' '晨风' '星海'
        Read-Viewer $v 'document.getElementById("bookHome").click()' | Out-Null
        Open-TestDrop $v @($epub)
        Wait-Book $v '轻阅测试电子书'
        # Read the mode chosen from the previous book before clicking anything.
        $firstEpub = Read-PagedBook $v
        Check 'TXT -> Home -> EPUB, open directly in paged mode' ($firstEpub.text.Contains('星海') -and !$firstEpub.hasSrcdoc) $firstEpub
        Check-CurrentBook $v 'continuous' '星海' '晨风'
        Check-CurrentBook $v 'paged' '星海' '晨风'
        Open-TestDrop $v @($txt)
        Wait-Book $v '轻阅测试文本'
        Check-CurrentBook $v 'paged' '晨风' '星海'
        Check-CurrentBook $v 'continuous' '晨风' '星海'
        Open-TestDrop $v @($epub)
        Wait-Book $v '轻阅测试电子书'
        Check-CurrentBook $v 'paged' '星海' '晨风'
        Check-CurrentBook $v 'continuous' '星海' '晨风'
        Read-Viewer $v 'document.getElementById("bookPagedMode").click();document.getElementById("bookContinuousMode").click();document.getElementById("bookPagedMode").click()' | Out-Null
        $afterRapidSwitch = Read-PagedBook $v
        Check 'Rapid mode switches still attach only the current EPUB' ($afterRapidSwitch.text.Contains('星海') -and !$afterRapidSwitch.hasSrcdoc) $afterRapidSwitch
    } finally { Stop-TestViewer $v }
}

function Wait-Pdf($Viewer) {
    Wait-Viewer $Viewer 'document.getElementById("pdfPageTotal").textContent==="/ 3"'
}

function Set-TestPdfPage($Viewer, [int]$Page) {
    $script = "(()=>{const p=document.getElementById('pdfPageInput');p.value=$Page;p.dispatchEvent(new Event('change'))})()"
    Read-Viewer $Viewer $script | Out-Null
}

function Save-PdfAndHome($Viewer, [int]$Page) {
    Read-Viewer $Viewer 'document.getElementById("pdfSingleMode").click()' | Out-Null
    Set-TestPdfPage $Viewer $Page
    Wait-Viewer $Viewer 'document.getElementById("pdfSingleCanvas").width>0'
    Read-Viewer $Viewer 'document.getElementById("pdfHome").click()' | Out-Null
    Start-Sleep -Milliseconds 500
}

function Test-Parallel {
    $profile = New-ViewerProfile 'parallel'
    $legacy = Join-Path (Split-Path -Parent $epub) 'legacy.epub'
    $seed = @{keepKey='existing preference';documentProgress=@{$legacy=@{chapter=1;page=2;mode='paged';note='preserve'}}}
    [IO.File]::WriteAllText($profile.Settings,($seed | ConvertTo-Json -Depth 6),[Text.UTF8Encoding]::new($false))
    $a = Start-TestViewer $app $profile $pdf
    $b = Start-TestViewer $app $profile $txt
    try {
        Wait-Pdf $a
        Wait-Book $b '轻阅测试文本'
        Save-PdfAndHome $a 2
        Read-Viewer $b 'document.getElementById("bookPagedMode").click()' | Out-Null
        $null = Read-PagedBook $b
        Read-Viewer $b 'document.getElementById("bookNext").click(); document.getElementById("bookHome").click()' | Out-Null
        Start-Sleep -Milliseconds 550
        Open-TestDrop $a @($pdf)
        Wait-Pdf $a
        Save-PdfAndHome $a 3
        $saved = Read-TestSettings $profile
        $map = $saved.documentProgress
        Check 'Alternating saves keep PDF, TXT and legacy records' ($map[$pdf].page -eq 3 -and $map[$txt].mode -eq 'paged' -and $map[$legacy].note -eq 'preserve' -and $saved.keepKey -eq 'existing preference') @{
            PDF=$map[$pdf];TXT=$map[$txt];Legacy=$map[$legacy];DocumentCount=$map.Count
        }
        Open-TestDrop $a @($pdf)
        Open-TestDrop $b @($pdf)
        Wait-Pdf $a
        Wait-Pdf $b
        Set-TestPdfPage $b 1
        Read-Viewer $b 'document.getElementById("pdfHome").click()' | Out-Null
        Start-Sleep -Milliseconds 450
        Read-Viewer $a 'document.getElementById("pdfHome").click()' | Out-Null
        Start-Sleep -Milliseconds 450
        $current = (Read-TestSettings $profile).documentProgress[$pdf]
        Check 'Leaving an untouched window does not replace a newer save for the same PDF' ($current.page -eq 1) $current
        Open-TestDrop $a @($pdf)
        Wait-Pdf $a
        $reopenedPage = Read-Viewer $a 'document.getElementById("pdfPageInput").value'
        Check 'Already-running window reads the latest saved page' ($reopenedPage -eq '1') $reopenedPage

        Open-TestDrop $b @($pdf)
        Wait-Pdf $b
        Set-TestPdfPage $a 2
        Start-Sleep -Milliseconds 400
        Set-TestPdfPage $b 3
        Read-Viewer $b 'document.getElementById("pdfHome").click()' | Out-Null
        Start-Sleep -Milliseconds 500
        Read-Viewer $a 'document.getElementById("pdfHome").click()' | Out-Null
        Start-Sleep -Milliseconds 500
        $current = (Read-TestSettings $profile).documentProgress[$pdf]
        Check 'A delayed save cannot overwrite a newer change for the same PDF' ($current.page -eq 3) $current

        Open-TestDrop $a @($pdf)
        Open-TestDrop $b @($txt)
        Wait-Pdf $a
        Wait-Book $b '轻阅测试文本'
        $null = Read-PagedBook $b
        $at = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()+1200
        Read-Viewer $a "setTimeout(()=>{document.getElementById('pdfPrev').click();document.getElementById('pdfHome').click()},Math.max(0,$at-Date.now()))" | Out-Null
        Read-Viewer $b "setTimeout(()=>{document.getElementById('bookFontIn').click();document.getElementById('bookHome').click()},Math.max(0,$at-Date.now()))" | Out-Null
        Start-Sleep -Seconds 2
        $map = (Read-TestSettings $profile).documentProgress
        Check 'Near-simultaneous saves for different documents are both committed' ($map[$pdf].page -eq 2 -and $map[$txt].fontSize -eq 20 -and $map[$legacy].note -eq 'preserve') @{PDF=$map[$pdf];TXT=$map[$txt]}

        Open-TestDrop $a @($pdf)
        Wait-Pdf $a
        Set-TestPdfPage $a 3
        $pendingBeforeDrop = Read-Viewer $a '(()=>{const read=window.readPendingDocumentProgress;window.testProgressReads=[];window.readPendingDocumentProgress=()=>{const pending=read();window.testProgressReads.push(pending);return pending};return read()})()'
        $time = [Diagnostics.Stopwatch]::StartNew()
        Open-TestDrop $a @($epub)
        Wait-Book $a '轻阅测试电子书'
        $savedPage = (Read-TestSettings $profile).documentProgress[$pdf].page
        Check 'Opening another document preserves the previous PDF update' ($savedPage -eq 3) @{
            Page=$savedPage; Pending=$pendingBeforeDrop.progress; ReadCount=(Read-Viewer $a 'window.testProgressReads.length'); OpenMs=$time.ElapsedMilliseconds
        }
    } finally { Stop-TestViewer $a; Stop-TestViewer $b }

    $broken = New-ViewerProfile 'malformed'
    $fragment = '{"documentProgress":'
    [IO.File]::WriteAllText($broken.Settings,$fragment,[Text.UTF8Encoding]::new($false))
    $v = Start-TestViewer $app $broken $pdf
    try {
        Wait-Pdf $v
        Save-PdfAndHome $v 2
        Check 'Invalid legacy JSON is left intact on save' ((Get-Content -Raw -LiteralPath $broken.Settings) -eq $fragment) $null
    } finally { Stop-TestViewer $v }
}

function Click-ReadingArea($Viewer) {
    $point = Read-Viewer $Viewer '({x:innerWidth/2,y:innerHeight/2})'
    Move-TestPointer $Viewer 'mouseMoved' $point.x $point.y 0
    Move-TestPointer $Viewer 'mousePressed' $point.x $point.y 1
    Move-TestPointer $Viewer 'mouseReleased' $point.x $point.y 0
}

function Test-ToolbarCycle($Viewer,[string]$Label,[string]$Button) {
    $bar="document.getElementById('$Button').closest('header')"
    $shown="$bar.offsetHeight>0"
    $hidden="$bar.offsetHeight===0"
    $full="document.getElementById('$Button').textContent==='⊠'"
    Click-ReadingArea $Viewer
    Check "$Label keeps toolbar pinned in a window" (Read-Viewer $Viewer "$shown && !($full)") $null
    Read-Viewer $Viewer "document.getElementById('$Button').click()" | Out-Null
    Wait-Viewer $Viewer "$full && $hidden"
    Click-ReadingArea $Viewer
    Wait-Viewer $Viewer "$full && $shown"
    Click-ReadingArea $Viewer
    Wait-Viewer $Viewer "$full && $hidden"
    Read-Viewer $Viewer 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}))' | Out-Null
    Wait-Viewer $Viewer "!($full) && $shown"
    Check "$Label hides controls on entry, toggles on click and restores on Escape" $true $null
}

function Test-Fullscreen {
    $v = Start-TestViewer $app (New-ViewerProfile 'fullscreen') $txt
    try {
        Wait-Book $v '轻阅测试文本'
        $geometry = '({width:innerWidth,height:innerHeight,dpr:devicePixelRatio})'
        $original = Read-Viewer $v $geometry
        Read-Viewer $v 'document.getElementById("bookFullscreen").click()' | Out-Null
        Wait-Viewer $v 'document.getElementById("bookFullscreen").textContent==="⊠"'
        Start-Sleep -Milliseconds 220
        $full = Read-Viewer $v $geometry
        Click-ReadingArea $v
        Wait-Viewer $v 'bookFullscreen.offsetHeight>0'
        Read-Viewer $v 'bookFullscreen.click()' | Out-Null
        Wait-Viewer $v 'bookFullscreen.textContent==="⛶"'
        Start-Sleep -Milliseconds 220
        $restored = Read-Viewer $v $geometry
        Check 'Fullscreen restores original viewport' (($full.width -ne $original.width -or $full.height -ne $original.height) -and $original.width -eq $restored.width -and $original.height -eq $restored.height) @{Original=$original;Fullscreen=$full;Restored=$restored}
        Test-ToolbarCycle $v 'TXT scrolling' 'bookFullscreen'
        Open-TestDrop $v @((Join-Path $fixtures 'reader\多页章节.epub'))
        Wait-Viewer $v 'bookName.textContent==="多页章节"&&bookScroll.querySelector("iframe")?.contentDocument?.body?.innerText.includes("段落")'
        Test-ToolbarCycle $v 'EPUB scrolling' 'bookFullscreen'
        Read-Viewer $v 'bookPagedMode.click()' | Out-Null
        Wait-Viewer $v 'bookPageFrame.contentDocument?.body?.innerText?.includes("段落")'
        Test-ToolbarCycle $v 'EPUB paging' 'bookFullscreen'
        Open-TestDrop $v @($pdf)
        Wait-Viewer $v 'pdfContinuous.querySelector("canvas")?.width>0'
        Test-ToolbarCycle $v 'PDF scrolling' 'pdfFullscreen'
        Read-Viewer $v 'pdfSingleMode.click()' | Out-Null
        Wait-Viewer $v 'pdfSingleCanvas.width>0&&pdfSingle.offsetHeight>0'
        Test-ToolbarCycle $v 'PDF single page' 'pdfFullscreen'
        Open-TestDrop $v $images
        Wait-Viewer $v 'singleImage.naturalWidth>0&&single.offsetHeight>0'
        Test-ToolbarCycle $v 'Single image' 'fullscreenTop'
        Check 'Single image bottom bar restored on exit' (Read-Viewer $v 'getComputedStyle(document.querySelector(".single-bottom")).visibility==="visible"&&zoomReset.offsetHeight>0') $null
        Read-Viewer $v 'continuousMode.click()' | Out-Null
        Wait-Viewer $v 'continuous.querySelector("img")?.naturalWidth>0'
        Test-ToolbarCycle $v 'Image scrolling' 'fullscreenTop'
    } finally { Stop-TestViewer $v }
}

function Test-ImageLayout {
    $v = Start-TestViewer $app (New-ViewerProfile 'layout') (Split-Path -Parent $jpg)
    try {
        Wait-Viewer $v 'document.getElementById("count").textContent==="3 张"'
        Read-Viewer $v 'document.getElementById("singleMode").click()' | Out-Null
        $layout = Read-Viewer $v '(()=>{const bar=document.querySelector("#imageApp .toolbar");const bounds=id=>document.getElementById(id).getBoundingClientRect();return {viewport:innerWidth,dpr:devicePixelRatio,toolbar:bar.clientWidth,scrollWidth:bar.scrollWidth,fullscreenRight:bounds("fullscreenTop").right,closeFolderRight:bounds("closeFolder").right,sortWidth:bounds("sortBy").width,playWidth:bounds("slideshow").width}})()'
        Check 'Image toolbar fits opened folder; actions stay accessible' ($layout.scrollWidth -le $layout.toolbar -and $layout.fullscreenRight -le $layout.viewport -and $layout.closeFolderRight -le $layout.viewport -and $layout.sortWidth -gt 0 -and $layout.playWidth -gt 0) $layout
        $safe = Read-Viewer $v @'
(()=>{
  let prompted=false;
  window.confirm=()=>{prompted=true;return false};
  const noControls=!document.querySelector('#deleteTop,#deleteSingle')&&!/删除|回收站/.test(imageApp.textContent);
  const untouched=['Delete','Backspace'].every(key=>document.body.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true})));
  return noControls&&untouched&&!prompted;
})()
'@
        Check 'Image viewer has no file deletion controls or shortcuts' $safe $null
    } finally { Stop-TestViewer $v }
}

function Move-TestPointer($Viewer, [string]$Type, [double]$X, [double]$Y, [int]$Buttons) {
    $params = @{type=$Type; x=$X; y=$Y; buttons=$Buttons}
    if ($Type -ne 'mouseMoved') { $params.button='left'; $params.clickCount=1 }
    Invoke-ViewerProtocol $Viewer 'Input.dispatchMouseEvent' $params | Out-Null
}

function Test-Pointer {
    $v = Start-TestViewer $app (New-ViewerProfile 'pointer') $jpg
    try {
        Wait-Viewer $v 'document.getElementById("singleImage").naturalWidth>0 && !document.getElementById("single").classList.contains("hidden")'
        $locate = '(()=>{const r=document.getElementById("singleImage").getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()'
        $center = Read-Viewer $v $locate
        $isImmersive = 'document.body.classList.contains("immersive")'
        Read-Viewer $v 'window.testPointerEvents=[];for(const name of ["pointerdown","pointerup","click"])document.addEventListener(name,e=>window.testPointerEvents.push({type:e.type,target:e.target.id,trusted:e.isTrusted}),true);' | Out-Null
        Move-TestPointer $v 'mouseMoved' $center.x $center.y 0
        Wait-Viewer $v 'document.querySelector("#singleImage:hover")!==null'
        Move-TestPointer $v 'mousePressed' $center.x $center.y 1
        Wait-Viewer $v 'window.testPointerEvents.some(e=>e.type==="pointerdown")'
        Move-TestPointer $v 'mouseReleased' $center.x $center.y 0
        Wait-Viewer $v 'window.testPointerEvents.some(e=>e.type==="click")'
        $bothVisible = 'document.querySelector("#imageApp .toolbar").offsetHeight>0 && getComputedStyle(document.querySelector(".single-bottom")).visibility==="visible"'
        Check 'Windowed image click keeps both toolbars visible' (Read-Viewer $v $bothVisible) (Read-Viewer $v 'window.testPointerEvents')
        Read-Viewer $v 'fullscreenTop.click()' | Out-Null
        Wait-Viewer $v 'fullscreenTop.textContent==="⊠" && fullscreenTop.offsetWidth===0 && getComputedStyle(document.querySelector(".single-bottom")).visibility==="hidden"'
        $center = Read-Viewer $v $locate
        $before = Read-Viewer $v 'document.getElementById("singleImage").style.transform'
        Move-TestPointer $v 'mousePressed' $center.x $center.y 1
        Wait-Viewer $v 'window.testPointerEvents.filter(e=>e.type==="pointerdown").length>=2'
        Move-TestPointer $v 'mouseMoved' ($center.x+44) ($center.y+20) 1
        Move-TestPointer $v 'mouseReleased' ($center.x+44) ($center.y+20) 0
        Wait-Viewer $v 'window.testPointerEvents.filter(e=>e.type==="pointerup").length>=2'
        $after = Read-Viewer $v 'document.getElementById("singleImage").style.transform'
        Check 'Fullscreen drag pans without revealing controls' ($before -ne $after -and (Read-Viewer $v $isImmersive)) @{Before=$before;After=$after}
        $center = Read-Viewer $v $locate
        Move-TestPointer $v 'mousePressed' $center.x $center.y 1
        Wait-Viewer $v 'window.testPointerEvents.filter(e=>e.type==="pointerdown").length>=3'
        Move-TestPointer $v 'mouseReleased' $center.x $center.y 0
        Wait-Viewer $v 'window.testPointerEvents.filter(e=>e.type==="pointerup").length>=3 && window.testPointerEvents.at(-1)?.type==="click"'
        Check 'Click after drag reveals both toolbars in fullscreen' (Read-Viewer $v $bothVisible) (Read-Viewer $v 'window.testPointerEvents')
        Read-Viewer $v 'singleActual.click()' | Out-Null
        Wait-Viewer $v 'zoomReset.textContent==="100%" && Math.abs(singleImage.getBoundingClientRect().width*devicePixelRatio-singleImage.naturalWidth)<0.05'
        Invoke-ViewerProtocol $v 'Input.dispatchMouseEvent' @{type='mouseWheel';x=$center.x;y=$center.y;deltaX=0;deltaY=-120} | Out-Null
        Wait-Viewer $v 'document.getElementById("zoomReset").textContent==="112%"'
        Check 'Pointer-wheel zoom still reaches 112%' $true (Read-Viewer $v 'document.getElementById("zoomReset").textContent')
    } finally { Stop-TestViewer $v }
}

function Run-ReaderSmoke([string]$Kind, $Viewer) {
    $result = & (Join-Path $PSScriptRoot 'TestReaderModule.ps1') -DebuggerBaseUrl $Viewer.BaseUrl -Kind $Kind | Where-Object { $_.PSObject.Properties.Name -contains 'Passed' }
    Check "Original reader regression ($Kind)" ([bool]$result.Passed) $result.Value
}

function Test-Smoke {
    $profile = New-ViewerProfile 'smoke'
    $v = Start-TestViewer $app $profile
    Run-ReaderSmoke 'home' $v
    $drop = & (Join-Path $PSScriptRoot 'TestWebDrop.ps1') -DebuggerBaseUrl $v.BaseUrl -Files $images | Where-Object { $_.PSObject.Properties.Name -contains 'Passed' }
    Check 'Original image drop' ([bool]$drop.Passed) $drop
    $experience = & (Join-Path $PSScriptRoot 'TestExperience.ps1') -DebuggerBaseUrl $v.BaseUrl -Files $images | Where-Object { $_.PSObject.Properties.Name -contains 'Passed' }
    Check 'Original image experience' ([bool]$experience.Passed) $experience
    Stop-TestViewer $v
    foreach ($item in @(@('pdf',$pdf),@('pdfprogress',$pdf),@('txt',$txt),@('bookprogress',$txt),@('epub',$epub))) {
        $v = Start-TestViewer $app $profile $item[1]
        Run-ReaderSmoke $item[0] $v
        Stop-TestViewer $v
    }
}

try {
    if ($Desktop) {
        $file = switch ($Desktop) { 'Image' { $jpg }; 'Book' { $txt }; 'Pdf' { $pdf } }
        $profile = New-ViewerProfile 'desktop'
        $v = Start-TestViewer $app $profile $file -Visible
        Write-Host ("Desktop $Desktop (PID $($v.Process.Id), $($v.BaseUrl), profile $($profile.Home))")
        if (!$v.Process.WaitForExit(300000)) { throw 'Desktop test window did not close in time.' }
        Check 'Desktop window closed normally' ($v.Process.ExitCode -eq 0) $v.Process.ExitCode
        if ($Desktop -eq 'Image') {
            $saved = Read-TestSettings $profile
            Check 'Normal exit clears image session' (!$saved.Contains('lastFolder') -and !$saved.Contains('currentName')) @{ScrollY=$saved.scrollY}
            $v = Start-TestViewer $app $profile
            Check 'Restart shows a fresh homepage' (Read-Viewer $v '!document.getElementById("home").classList.contains("hidden") && document.getElementById("count").textContent==="0 张"') (Read-Viewer $v 'document.getElementById("folderName").textContent')
        } elseif ($Desktop -eq 'Pdf' -and $ExpectedPdfPage) {
            $saved = (Read-TestSettings $profile).documentProgress[$pdf]
            Check 'Native window close persists the current PDF page' ($saved.page -eq $ExpectedPdfPage) $saved
            $v = Start-TestViewer $app $profile $pdf
            Wait-Pdf $v
            $page = Read-Viewer $v 'document.getElementById("pdfPageInput").value'
            Check 'PDF restarts on the saved page' ($page -eq [string]$ExpectedPdfPage) $page
        }
    } else {
        foreach ($name in $Case) {
            try {
                switch ($name) {
                    'Books' { Test-Books }
                    'Parallel' { Test-Parallel }
                    'Fullscreen' { Test-Fullscreen }
                    'Pointer' { Test-Pointer }
                    'Layout' { Test-ImageLayout }
                    'Smoke' { Test-Smoke }
                }
            } catch { Check "$name execution" $false @{Message=$_.Exception.Message;Stack=$_.ScriptStackTrace} }
        }
    }
} finally { Clear-ViewerTests }

if ($script:failures) { exit 1 }
