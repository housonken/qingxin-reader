#Requires -Version 7.2
[CmdletBinding()]
param([switch]$SystemFontsOnly)

$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw '请在 Windows x64 上构建。'
}

$root = $PSScriptRoot
$source = Join-Path $root 'src'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler -PathType Leaf)) { throw '缺少 .NET Framework 4.x 的 64 位 C# 编译器。' }

$program = Join-Path $source 'Program.cs'
$version = [regex]::Match((Get-Content -LiteralPath $program -Raw), 'AssemblyFileVersion\("([0-9.]+)"\)').Groups[1].Value
if (!$version) { throw '未找到程序版本号。' }

$cache = Join-Path $root '.cache'
$downloads = Join-Path $cache 'deps'
$stage = Join-Path $cache ('build-' + [guid]::NewGuid().ToString('N'))
$package = Join-Path $stage 'package'
$output = Join-Path $root 'artifacts'
if ($SystemFontsOnly) {
    # Keep the system-font archive separate from builds with an embedded font.
    $output = Join-Path $cache 'test-artifacts'
} else {
    $fontFiles = @('FZNewKai.ttf','FZNewKai.otf') |
        ForEach-Object { Join-Path $root ".release-deps\$_" } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
    if (@($fontFiles).Count -ne 1) {
        throw '构建公开版请使用 ./build.ps1 -SystemFontsOnly。内置字体的版本需要一份获准随阅读器分发的 .release-deps\FZNewKai.ttf 或 FZNewKai.otf。'
    }
    $fontFile = Get-Item -LiteralPath $fontFiles
    Add-Type -AssemblyName System.Drawing
    $collection = [System.Drawing.Text.PrivateFontCollection]::new()
    try {
        $collection.AddFontFile($fontFile.FullName)
        $families = $collection.Families
        $names = foreach ($family in $families) { $family.GetName(2052); $family.GetName(1033) }
        if ($families.Count -ne 1 -or !($names -match '^(方正新楷|FZ(XinKai|NewKai|XKT))')) {
            throw '字体内部名称与方正新楷体不符，未生成正式包。'
        }
    } finally {
        foreach ($family in $families) { $family.Dispose() }
        $collection.Dispose()
    }
}
New-Item -ItemType Directory -Force -Path $downloads, $package, $output | Out-Null

function Get-PinnedArchive([string]$Url, [string]$Sha256) {
    $name = [IO.Path]::GetFileName(([uri]$Url).AbsolutePath)
    $path = Join-Path $downloads $name
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
        $download = Join-Path $stage $name
        Invoke-WebRequest -Uri $Url -OutFile $download -TimeoutSec 180 -ErrorAction Stop
        if ((Get-FileHash -LiteralPath $download).Hash -ne $Sha256) {
            throw "$name 下载后 SHA-256 校验失败。"
        }
        Move-Item -LiteralPath $download -Destination $path -Force
    }
    if ((Get-FileHash -LiteralPath $path).Hash -ne $Sha256) {
        throw "$name 缓存的 SHA-256 校验失败。请移除此缓存文件后重试。"
    }
    return $path
}

$webArchive = Get-PinnedArchive 'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.2535.41/microsoft.web.webview2.1.0.2535.41.nupkg' 'C9C5518E4D7EFA9079AD87BAFB64F3C8E8EDCA0E95D34DF878034B880A7AF56B'
$pdfArchive = Get-PinnedArchive 'https://github.com/mozilla/pdf.js/releases/download/v6.2.108/pdfjs-6.2.108-dist.zip' '7BF642D59582B475E8C48447DA9B02B0108FAD9742D7C2A35CB4ED6DD45E95BA'
$webSdk = Join-Path $stage 'webview2'
$pdfDist = Join-Path $stage 'pdf-dist'
[IO.Compression.ZipFile]::ExtractToDirectory($webArchive, $webSdk)
[IO.Compression.ZipFile]::ExtractToDirectory($pdfArchive, $pdfDist)

$iconGenerator = Join-Path $stage 'GenerateIcon.exe'
$icon = Join-Path $stage 'app.ico'
& $compiler /nologo /target:exe /platform:x64 /optimize+ "/out:$iconGenerator" /reference:System.Drawing.dll (Join-Path $source 'GenerateIcon.cs')
if ($LASTEXITCODE -ne 0) { throw '图标生成器编译失败。' }
& $iconGenerator $icon
if ($LASTEXITCODE -ne 0) { throw '生成图标失败。' }

$appName = '轻心阅读器.exe'
$webCore = Join-Path $webSdk 'lib\net462\Microsoft.Web.WebView2.Core.dll'
$webForms = Join-Path $webSdk 'lib\net462\Microsoft.Web.WebView2.WinForms.dll'
$compileArgs = @(
    '/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/codepage:65001'
    "/out:$(Join-Path $package $appName)"
    "/win32icon:$icon"
    "/win32manifest:$(Join-Path $source 'app.manifest')"
    "/resource:$(Join-Path $source 'app.html'),QingYueViewer.app.html"
    '/reference:System.dll', '/reference:System.Core.dll', '/reference:System.Drawing.dll'
    '/reference:System.IO.Compression.dll', '/reference:System.Windows.Forms.dll'
    '/reference:System.Web.Extensions.dll', '/reference:System.Xml.dll', '/reference:System.Xml.Linq.dll'
    "/reference:$webCore", "/reference:$webForms"
    $program
)
if (!$SystemFontsOnly) {
    $compileArgs += "/resource:$($fontFile.FullName),QingYueViewer.$($fontFile.Name)"
}
& $compiler @compileArgs
if ($LASTEXITCODE -ne 0) { throw '编译轻心阅读器失败。' }

$loader = Join-Path $webSdk 'runtimes\win-x64\native\WebView2Loader.dll'
Copy-Item -LiteralPath $webCore, $webForms, $loader, (Join-Path $source '使用说明.txt'),
    (Join-Path $root 'LICENSE'), (Join-Path $root 'THIRD-PARTY-NOTICES.md') -Destination $package
$webLicenses = Join-Path $package 'licenses\webview2'
New-Item -ItemType Directory -Path $webLicenses -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $webSdk 'LICENSE.txt'), (Join-Path $webSdk 'NOTICE.txt') -Destination $webLicenses

$pdf = Join-Path $package 'pdfjs'
New-Item -ItemType Directory -Path $pdf | Out-Null
Copy-Item -LiteralPath (Join-Path $pdfDist 'build\pdf.mjs'), (Join-Path $pdfDist 'build\pdf.worker.mjs') -Destination $pdf
Copy-Item -LiteralPath (Join-Path $pdfDist 'LICENSE') -Destination (Join-Path $pdf 'PDFJS-LICENSE.txt')
foreach ($asset in @('cmaps', 'iccs', 'standard_fonts')) {
    Copy-Item -LiteralPath (Join-Path $pdfDist "web\$asset") -Destination $pdf -Recurse
}
$wasm = Join-Path $pdf 'wasm'
New-Item -ItemType Directory -Path $wasm | Out-Null
Get-ChildItem -LiteralPath (Join-Path $pdfDist 'web\wasm') -File |
    Where-Object { $_.Name -notlike 'quickjs-eval.*' } |
    Copy-Item -Destination $wasm

$zipName = "qingxin-reader-v$version-windows-x64.zip"
$tempZip = Join-Path $stage $zipName
[IO.Compression.ZipFile]::CreateFromDirectory($package, $tempZip, [IO.Compression.CompressionLevel]::Optimal, $false)
$sha256 = (Get-FileHash -LiteralPath $tempZip).Hash.ToLowerInvariant()
Move-Item -LiteralPath $tempZip -Destination (Join-Path $output $zipName) -Force
Set-Content -LiteralPath (Join-Path $output 'SHA256SUMS.txt') -Value "$sha256  $zipName" -Encoding utf8

Get-Item -LiteralPath (Join-Path $output $zipName), (Join-Path $output 'SHA256SUMS.txt') |
    Select-Object Name, Length
