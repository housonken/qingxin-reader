#Requires -Version 7.2
param([Parameter(Mandatory)][string]$AppPath)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ViewerTestSupport.ps1')
Add-Type -AssemblyName System.Drawing

function New-ResolutionTarget([string]$Path) {
    $bitmap = [Drawing.Bitmap]::new(1600,1200)
    $g = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $g.Clear([Drawing.Color]::White)
        $black = [Drawing.Brushes]::Black
        # One-pixel horizontal and vertical lines, plus two-pixel lines for the 50% fit check.
        for ($n=0; $n -lt 160; $n+=2) {
            $g.FillRectangle($black,(600+$n),520,1,160)
            $g.FillRectangle($black,840,(520+$n),160,1)
            $g.FillRectangle($black,(640+2*$n),700,2,80)
        }
        $bitmap.Save($Path,[Drawing.Imaging.ImageFormat]::Png)
    } finally { $g.Dispose(); $bitmap.Dispose() }
}

function Set-ImageWindow([int]$Width,[int]$Height,[double]$Ratio) {
    Invoke-ViewerProtocol $viewer 'Emulation.setDeviceMetricsOverride' @{
        width=$Width; height=$Height; deviceScaleFactor=$Ratio; mobile=$false
    } | Out-Null
    Wait-Viewer $viewer "innerWidth===$Width && innerHeight===$Height && Math.abs(devicePixelRatio-$Ratio)<0.001"
}

function Assert-LinePairs($Bitmap,[int]$X,[int]$Y,[int]$DX,[int]$DY) {
    $previous = $Bitmap.GetPixel($X,$Y).R
    for ($n=1; $n -lt 64; $n++) {
        $current = $Bitmap.GetPixel(($X+$DX*$n),($Y+$DY*$n)).R
        if ([Math]::Abs([int]$current-[int]$previous) -lt 240) {
            throw "相邻黑白细线出现混色或丢失，位置 ($X, $Y) + $n，实际亮度为 $previous 和 $current"
        }
        $previous = $current
    }
}

function Assert-ImagePixels([string]$Image,[switch]$Half) {
    $scale = if ($Half) { 0.5 } else { 1 }
    Wait-Viewer $viewer "(()=>{const r=$Image.getBoundingClientRect();return Math.abs(r.width*devicePixelRatio-1600*$scale)<0.1&&Math.abs(r.height*devicePixelRatio-1200*$scale)<0.1})()"
    if ($Image -eq 'singleImage' -and !(Read-Viewer $viewer "zoomReset.textContent==='$($scale*100)%'")) {
        throw '单图的缩放读数与实际像素比例不符'
    }
    $pos = Read-Viewer $viewer "(()=>{const r=$Image.getBoundingClientRect();return {x:Math.round((r.x+r.width/2)*devicePixelRatio),y:Math.round((r.y+r.height/2)*devicePixelRatio),ratio:devicePixelRatio}})()"
    $shot = Invoke-ViewerProtocol $viewer 'Page.captureScreenshot' @{format='png';fromSurface=$true}
    $stream = [IO.MemoryStream]::new([Convert]::FromBase64String($shot.data))
    $bitmap = [Drawing.Bitmap]::new($stream)
    try {
        if ($Half) {
            Assert-LinePairs $bitmap ($pos.x-32) ($pos.y+70) 1 0
        } else {
            Assert-LinePairs $bitmap ($pos.x-152) $pos.y 1 0
            Assert-LinePairs $bitmap ($pos.x+120) ($pos.y-32) 0 1
        }
    } finally { $bitmap.Dispose(); $stream.Dispose() }
    Write-Host "通过 $Image 窗口缩放 $($pos.ratio*100)% 图片比例 $($scale*100)% 的像素检查"
}

try {
    $profile = New-ViewerProfile 'clarity'
    $target = Join-Path $profile.Home '窗口清晰度.png'
    New-ResolutionTarget $target
    $viewer = Start-TestViewer $AppPath $profile $target
    Wait-Viewer $viewer 'singleImage.naturalWidth===1600&&singleImage.complete'
    Set-ImageWindow 1199 740 1
    Assert-ImagePixels 'singleImage' -Half
    Read-Viewer $viewer @'
(()=>{
  const r=singleImage.getBoundingClientRect();
  const x=r.left+r.width/2+32,y=r.top+r.height/2;
  singleImage.dispatchEvent(new MouseEvent('dblclick',{clientX:x,clientY:y,bubbles:true}));
  const after=singleImage.getBoundingClientRect();
  if(Math.abs(after.left+after.width/2+64-x)>1)throw Error('放大后鼠标指向的细节发生偏移');
})()
'@ | Out-Null
    Assert-ImagePixels 'singleImage'
    Read-Viewer $viewer 'singleActual.click()' | Out-Null
    Assert-ImagePixels 'singleImage' -Half
    Read-Viewer $viewer 'singleActual.click()' | Out-Null
    foreach ($ratio in @(1.25,1.5,1.75,2,1)) {
        Set-ImageWindow 913 631 $ratio
        Assert-ImagePixels 'singleImage'
    }
    Read-Viewer $viewer 'continuousMode.click();continuousActual.click()' | Out-Null
    Wait-Viewer $viewer 'continuous.firstElementChild?.naturalWidth===1600'
    foreach ($ratio in @(1,1.25,1.5,1.75,2,1)) {
        Set-ImageWindow 913 631 $ratio
        Wait-Viewer $viewer 'Math.abs(continuous.firstElementChild.getBoundingClientRect().width*devicePixelRatio-1600)<0.1'
        Read-Viewer $viewer 'continuousWrap.scrollTop=(continuousWrap.scrollHeight-continuousWrap.clientHeight)/2;continuousWrap.scrollLeft=(continuousWrap.scrollWidth-continuousWrap.clientWidth)/2' | Out-Null
        Assert-ImagePixels 'continuous.firstElementChild'
    }
    Read-Viewer $viewer 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"0"}))' | Out-Null
    Wait-Viewer $viewer 'continuous.firstElementChild.offsetWidth===continuousWrap.clientWidth&&!continuousActual.classList.contains("active")'
    Read-Viewer $viewer 'singleMode.click();document.dispatchEvent(new KeyboardEvent("keydown",{key:"1"}))' | Out-Null
    Assert-ImagePixels 'singleImage'
} finally { Clear-ViewerTests }
