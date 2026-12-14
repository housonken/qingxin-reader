param(
    [Parameter(Mandatory=$true)][string]$AppPath,
    [ValidateSet('Geometry','Layout','Brand')][string[]]$Cases=@('Geometry','Layout','Brand'),
    [ValidateSet('','Image','Pdf','Book','Restart')][string]$Desktop='',
    [int]$ExpectedDpi
)

$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'ViewerTestSupport.ps1')
$exe=(Resolve-Path -LiteralPath $AppPath).Path
$fixtures=Join-Path $PSScriptRoot 'test-fixtures'
$folder=Join-Path $fixtures '日本語测试'
$pdf=Join-Path $fixtures 'reader\轻阅测试文档.pdf'
$txt=Join-Path $fixtures 'reader\轻阅测试文本.txt'
$modules=@{
    Image=@{Path=$folder;Button='fullscreenTop';Ready='document.getElementById("count").textContent==="3 张"'}
    Pdf=@{Path=$pdf;Button='pdfFullscreen';Ready='document.getElementById("pdfPageTotal").textContent==="/ 3"'}
    Book=@{Path=$txt;Button='bookFullscreen';Ready='document.querySelector("#bookScroll iframe")?.contentDocument?.body?.innerText.includes("晨风")'}
}

if (!('QingYueWindowProbe' -as [type])) {
    # The probe reads the test process's native window state. UI input is a separate desktop test.
    Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class QingYueWindowProbe {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo { public int Size; public Rect Monitor, Work; public int Flags; }
    public sealed class Snapshot {
        public Rect Window, Monitor, Work;
        public string Title;
        public bool Caption, Maximized;
        public uint Dpi;
        public int MonitorCount;
    }

    private delegate bool EnumWindowsCallback(IntPtr hwnd, IntPtr state);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsCallback callback, IntPtr state);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint process);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd, StringBuilder title, int size);
    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll", EntryPoint="GetWindowLongW")] private static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll")] private static extern bool IsZoomed(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
    [DllImport("user32.dll", EntryPoint="GetMonitorInfoW")]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    public static Snapshot Read(uint processId) {
        IntPtr hwnd = IntPtr.Zero;
        string title = null;
        EnumWindows(delegate(IntPtr window, IntPtr state) {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != processId) return true;
            StringBuilder text = new StringBuilder(128);
            if (GetWindowText(window, text, text.Capacity) == 0) return true;
            hwnd = window;
            title = text.ToString();
            return false;
        }, IntPtr.Zero);
        if (hwnd == IntPtr.Zero) return null;
        IntPtr previous = SetThreadDpiAwarenessContext(new IntPtr(-4));
        try {
            Rect rect;
            if (!GetWindowRect(hwnd, out rect)) return null;
            MonitorInfo info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
            if (!GetMonitorInfo(MonitorFromWindow(hwnd, 2), ref info)) return null;
            return new Snapshot {
                Window = rect, Monitor = info.Monitor, Work = info.Work, Title = title,
                Caption = (GetWindowLong(hwnd, -16) & 0x00c00000) == 0x00c00000,
                Maximized = IsZoomed(hwnd), Dpi = GetDpiForWindow(hwnd), MonitorCount = GetSystemMetrics(80)
            };
        } finally {
            if (previous != IntPtr.Zero) SetThreadDpiAwarenessContext(previous);
        }
    }
}
'@
}

$script:failures=0
function Assert-Test([string]$Name,[bool]$OK,$Details) {
    if (!$OK) { $script:failures++ }
    [pscustomobject]@{Test=$Name;Passed=$OK;Details=$Details} | ConvertTo-Json -Depth 7 -Compress | Write-Host
}

function Get-NativeWindow($Reader) {
    $Reader.Process.Refresh()
    if ($Reader.Process.HasExited) { return $null }
    $m=[QingYueWindowProbe]::Read([uint32]$Reader.Process.Id)
    if (!$m) { return $null }
    [ordered]@{
        X=$m.Window.Left;Y=$m.Window.Top;Width=$m.Window.Right-$m.Window.Left;Height=$m.Window.Bottom-$m.Window.Top
        Title=$m.Title;Caption=$m.Caption;Maximized=$m.Maximized;Dpi=$m.Dpi;Monitors=$m.MonitorCount
        Screen="$($m.Monitor.Left),$($m.Monitor.Top),$($m.Monitor.Right),$($m.Monitor.Bottom)"
        CaptionOnDisplay=$m.Window.Left -lt $m.Work.Right -and $m.Window.Right -gt $m.Work.Left -and
            $m.Window.Top -ge $m.Work.Top -and $m.Window.Top -lt $m.Work.Bottom
    }
}

function Get-RectKey($Window) { "$($Window.X),$($Window.Y),$($Window.Width),$($Window.Height)" }
function Write-TestConfig($Profile,$Config) {
    [IO.File]::WriteAllText($Profile.Settings,($Config | ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
}
function Dispatch-PageKey($Reader, [string]$Key, [switch]$InBook) {
    $target=if ($InBook) { 'document.querySelector("#bookScroll iframe").contentDocument.body' } else { 'document.body' }
    $value=ConvertTo-Json $Key -Compress
    Read-Viewer $Reader "$target.dispatchEvent(new KeyboardEvent('keydown',{key:$value,bubbles:true,cancelable:true}))" | Out-Null
}
function Test-WindowCycles {
    foreach ($kind in @('Image','Pdf','Book')) {
        $spec=$modules[$kind]
        $profile=New-ViewerProfile ('window-'+$kind)
        $reader=Start-TestViewer $exe $profile $spec.Path
        try {
            Wait-Viewer $reader $spec.Ready
            $button="document.getElementById('$($spec.Button)')"
            $before=Get-NativeWindow $reader
            $initial=Get-RectKey $before
            $count=if ($kind -eq 'Image') { 10 } else { 3 }
            $completed=0
            $after=$null
            for ($i=0;$i -lt $count;$i++) {
                Read-Viewer $reader "$button.click()" | Out-Null
                Wait-Viewer $reader "$button.textContent==='⊠' && $button.offsetHeight===0"
                $full=Get-NativeWindow $reader
                switch ($i % 4) {
                    0 {
                        $surface=switch($kind){
                            Image { 'continuousWrap' }
                            Pdf { 'pdfContinuous' }
                            Book { 'bookScroll.querySelector("iframe").contentDocument.body' }
                        }
                        Wait-Viewer $reader $spec.Ready
                        Read-Viewer $reader "$surface.click()" | Out-Null
                        Wait-Viewer $reader "$button.offsetHeight>0"
                        Read-Viewer $reader "$button.click()" | Out-Null
                    }
                    1 {
                        if ($kind -eq 'Book') { Wait-Viewer $reader $spec.Ready }
                        Dispatch-PageKey $reader 'Escape' -InBook:($kind -eq 'Book')
                    }
                    2 { Dispatch-PageKey $reader 'F11' }
                    3 { Dispatch-PageKey $reader 'f' }
                }
                Wait-Viewer $reader "$button.textContent==='⛶' && $button.offsetHeight>0"
                $after=Get-NativeWindow $reader
                if ($full.Caption -or !$after.Caption -or $after.Maximized -or (Get-RectKey $after) -ne $initial) { break }
                $completed++
            }
            Assert-Test "$kind fullscreen geometry" ($completed -eq $count -and (!$ExpectedDpi -or $before.Dpi -eq $ExpectedDpi)) @{
                Cycles=$completed;ExpectedCycles=$count;Before=$before;After=$after
            }
        } finally { Stop-TestViewer $reader }
    }

    $profile=New-ViewerProfile 'missing-display'
    Write-TestConfig $profile @{windowWidth=1020;windowHeight=700;windowX=-50000;windowY=-50000}
    $reader=Start-TestViewer $exe $profile $folder
    try {
        Wait-Viewer $reader $modules.Image.Ready
        $m=Get-NativeWindow $reader
        Assert-Test 'Saved window on unavailable display becomes visible' ($m.CaptionOnDisplay -and $m.Width -eq 1020 -and $m.Height -eq 700) $m
    } finally { Stop-TestViewer $reader }

    $profile=New-ViewerProfile 'maximized'
    $reader=Start-TestViewer $exe $profile $txt -Maximized
    try {
        Wait-Viewer $reader $modules.Book.Ready
        $before=Get-NativeWindow $reader
        Read-Viewer $reader 'document.getElementById("bookFullscreen").click()' | Out-Null
        Wait-Viewer $reader 'bookFullscreen.textContent==="⊠"&&bookFullscreen.offsetHeight===0'
        $full=Get-NativeWindow $reader
        Read-Viewer $reader 'bookScroll.querySelector("iframe").contentDocument.body.click()' | Out-Null
        Wait-Viewer $reader 'bookFullscreen.offsetHeight>0'
        Read-Viewer $reader 'document.getElementById("bookFullscreen").click()' | Out-Null
        Wait-Viewer $reader 'document.getElementById("bookFullscreen").textContent==="⛶"'
        $after=Get-NativeWindow $reader
        Assert-Test 'Maximized launch returns to maximized after fullscreen' ($before.Maximized -and !$full.Caption -and $after.Caption -and $after.Maximized -and (Get-RectKey $before) -eq (Get-RectKey $after)) @{
            Before=$before;Fullscreen=$full;After=$after
        }
    } finally { Stop-TestViewer $reader }
}

function Test-Toolbar {
    $reader=Start-TestViewer $exe (New-ViewerProfile 'toolbar') $folder
    try {
        Wait-Viewer $reader $modules.Image.Ready
        Read-Viewer $reader 'document.getElementById("singleMode").click();document.getElementById("folderName").textContent="很长的示例图片文件夹名称用来验证省略而不是折行"' | Out-Null
        $inspect=@'
(()=>{
  const bar=document.querySelector("#imageApp .toolbar");
  const buttons=[...bar.querySelectorAll("button,select")].map(b=>({id:b.id,rect:b.getBoundingClientRect()})).filter(b=>b.rect.width>0);
  const removeLabel=!bar.querySelector(".brand")&&!bar.textContent.includes("轻阅图片浏览器");
  const choose=document.getElementById("chooseBtn").getBoundingClientRect();
  const icon=bar.querySelector(".brand-mark").getBoundingClientRect();
  return {width:innerWidth,height:bar.clientHeight,scroll:bar.scrollWidth,removeLabel,
    gap:icon.width?choose.left-icon.right:null,
    noOverlap:buttons.every((b,i)=>!i||b.rect.left>=buttons[i-1].rect.right-0.05),
    allInView:buttons.every(b=>b.rect.left>=0&&b.rect.right<=innerWidth),
    actions:buttons.map(b=>b.id)};
})()
'@
        foreach ($width in @(1264,1120,1100,900,800,580)) {
            Invoke-ViewerProtocol $reader 'Emulation.setDeviceMetricsOverride' @{width=$width;height=600;deviceScaleFactor=1;mobile=$false} | Out-Null
            Wait-Viewer $reader "innerWidth===$width"
            $view=Read-Viewer $reader $inspect
            $keys=@('imageHome','chooseBtn','closeFolder','sortBy','sortDirection','continuousMode','singleMode','fullscreenTop')
            $missing=@($keys | Where-Object { $_ -notin $view.actions })
            $reachable=$view.allInView
            if ($width -lt 720) {
                $reachable=Read-Viewer $reader '(()=>{const b=document.querySelector("#imageApp .toolbar"), f=document.getElementById("fullscreenTop");f.focus();return b.scrollWidth===b.clientWidth||f.getBoundingClientRect().right<=innerWidth})()'
            }
            Assert-Test "Image toolbar at $width CSS px" ($view.removeLabel -and $view.height -le 64 -and $view.noOverlap -and $reachable -and !$missing.Count -and ($null -eq $view.gap -or $view.gap -le 8.05)) $view
        }
    } finally { Stop-TestViewer $reader }
}

function Test-BrandAndLegacy {
    $meta=(Get-Item -LiteralPath $exe).VersionInfo
    $manifest = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $exe) '使用说明.txt') -TotalCount 1
    Assert-Test 'Windows file metadata and EXE name' ($manifest -ceq "轻心阅读器 $($meta.FileVersion)" -and $meta.FileDescription -eq '轻心阅读器' -and $meta.ProductName -eq '轻心阅读器' -and (Split-Path -Leaf $exe) -eq '轻心阅读器.exe') @{
        Product=$meta.ProductName;Description=$meta.FileDescription;Version=$meta.FileVersion
    }
    $profile=New-ViewerProfile 'legacy'
    Write-TestConfig $profile @{
        mode='single';sortBy='size';ascending=$false;legacyMarker='keep'
        documentProgress=@{
            $pdf=@{mode='single';page=2;zoom=1.2;rotation=90;legacyField='keep'}
            $txt=@{mode='paged';chapter=0;page=1;scrollTop=0}
        }
        bookPreferences=@{mode='paged';fontSize=20;lineHeight=1.8;pageWidth=760}
    }
    $reader=Start-TestViewer $exe $profile
    try {
        $native=Get-NativeWindow $reader
        $branding=Read-Viewer $reader '({title:document.title,heading:document.querySelector(".home-heading h1").textContent,module:document.querySelector("#homeImage strong").textContent})'
        Assert-Test 'Native title and homepage use the new name' ($native.Title -eq '轻心阅读器' -and $branding.title -eq '轻心阅读器' -and $branding.heading -eq '轻心阅读器' -and $branding.module -eq '图片阅读') @{TitleBar=$native.Title;Page=$branding}
        Open-TestDrop $reader @($folder)
        Wait-Viewer $reader $modules.Image.Ready
        $image=Read-Viewer $reader '({title:document.title,sort:document.getElementById("sortBy").value,descending:document.getElementById("sortDirection").textContent.includes("倒序"),single:!document.getElementById("single").classList.contains("hidden")})'
        Assert-Test 'Legacy image preferences load after rename' ($image.title -eq '图片阅读 - 轻心阅读器' -and $image.sort -eq 'size' -and $image.descending -and $image.single) $image
        Open-TestDrop $reader @($pdf)
        Wait-Viewer $reader $modules.Pdf.Ready
        Wait-Viewer $reader 'document.getElementById("pdfSingleCanvas").style.width!==""'
        $pdfState=Read-Viewer $reader '({title:document.title,page:document.getElementById("pdfPageInput").value,zoom:document.getElementById("pdfZoomReset").textContent,width:parseFloat(document.getElementById("pdfSingleCanvas").style.width),height:parseFloat(document.getElementById("pdfSingleCanvas").style.height)})'
        Assert-Test 'Legacy PDF page, zoom and rotation load after rename' ($pdfState.title -eq 'PDF 阅读 - 轻心阅读器' -and $pdfState.page -eq '2' -and $pdfState.zoom -eq '120%' -and $pdfState.width -gt $pdfState.height) $pdfState
        Open-TestDrop $reader @($txt)
        Wait-Viewer $reader 'document.getElementById("bookPageFrame").contentDocument?.body?.innerText.includes("晨风")'
        $bookState=Read-Viewer $reader '({title:document.title,status:document.getElementById("bookStatus").textContent,font:getComputedStyle(document.getElementById("bookPageFrame").contentDocument.body).fontSize})'
        Assert-Test 'Legacy TXT page and preferences load after rename' ($bookState.title -eq '电子书阅读 - 轻心阅读器' -and $bookState.status.Contains('· 2/') -and $bookState.font -eq '20px') $bookState
        Read-Viewer $reader 'document.getElementById("bookFontIn").click();document.getElementById("bookHome").click()' | Out-Null
        Start-Sleep -Milliseconds 450
        $settings=Read-TestSettings $profile
        Assert-Test 'Save preserves unrelated legacy records' ($settings.legacyMarker -eq 'keep' -and $settings.documentProgress[$pdf].legacyField -eq 'keep' -and $settings.documentProgress[$txt].fontSize -eq 22) $null
    } finally { Stop-TestViewer $reader }
}

function Test-DesktopWindow {
    $kind=if ($Desktop -eq 'Restart') {'Book'} else {$Desktop}
    $spec=$modules[$kind]
    $profile=New-ViewerProfile 'desktop'
    $reader=Start-TestViewer $exe $profile $spec.Path -Visible
    Wait-Viewer $reader $spec.Ready
    Write-Host "Desktop $Desktop PID $($reader.Process.Id), port $($reader.BaseUrl)"
    $previous=''
    $ordinary=$null
    $beforeFullscreen=$null
    while (!$reader.Process.HasExited) {
        $m=Get-NativeWindow $reader
        if ($m) {
            $key="$((Get-RectKey $m))/$($m.Caption)/$($m.Maximized)/$($m.Dpi)"
            if ($key -ne $previous) {
                if ($m.Caption -and !$m.Maximized) { $ordinary=$m }
                if (!$m.Caption -and $ordinary) { $beforeFullscreen=$ordinary }
                $m | ConvertTo-Json -Compress | Write-Host
                $previous=$key
            }
        }
        Start-Sleep -Milliseconds 170
    }
    Assert-Test 'Desktop closes normally' ($reader.Process.ExitCode -eq 0) $reader.Process.ExitCode
    if ($Desktop -eq 'Restart') {
        $stored=Read-TestSettings $profile
        $savedRect="$($stored.windowX),$($stored.windowY),$($stored.windowWidth),$($stored.windowHeight)"
        $again=Start-TestViewer $exe $profile
        Start-Sleep -Milliseconds 600
        $observed=Get-NativeWindow $again
        Assert-Test 'Closing directly from fullscreen saves only the prior normal rectangle' ($beforeFullscreen -and $savedRect -eq (Get-RectKey $beforeFullscreen) -and (Get-RectKey $observed) -eq $savedRect) @{
            BeforeFullscreen=$beforeFullscreen;Saved=$savedRect;Restart=$observed
        }
    }
}

try {
    if ($Desktop) { Test-DesktopWindow }
    else {
        foreach ($case in $Cases) {
            try {
                switch ($case) {
                    'Geometry' { Test-WindowCycles }
                    'Layout' { Test-Toolbar }
                    'Brand' { Test-BrandAndLegacy }
                }
            } catch { Assert-Test "$case execution" $false @{Message=$_.Exception.Message;Location=$_.ScriptStackTrace} }
        }
    }
} finally { Clear-ViewerTests }
if ($script:failures) { exit 1 }
