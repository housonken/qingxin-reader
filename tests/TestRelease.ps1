#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Archive,
    [int]$ExpectedDpi
)

$ErrorActionPreference = 'Stop'
$archivePath = (Resolve-Path -LiteralPath $Archive).Path
$archiveName = Split-Path -Leaf $archivePath
$sumPath = Join-Path (Split-Path -Parent $archivePath) 'SHA256SUMS.txt'
$hash = (Get-FileHash -LiteralPath $archivePath).Hash.ToLowerInvariant()
if ((Get-Content -LiteralPath $sumPath -Raw).Trim() -cne "$hash  $archiveName") {
    throw '便携包与 SHA256SUMS.txt 不一致。'
}
if ($archiveName -notmatch '^qingxin-reader-v([0-9.]+)-windows-x64\.zip$') {
    throw '便携包名称未包含版本与架构。'
}
$version = $Matches[1]

$root = Split-Path -Parent $PSScriptRoot
$stage = Join-Path $root ('.cache\独立解压 ' + [guid]::NewGuid().ToString('N'))
[IO.Compression.ZipFile]::ExtractToDirectory($archivePath, $stage)
$required = @(
    '轻心阅读器.exe', '使用说明.txt', 'LICENSE', 'THIRD-PARTY-NOTICES.md',
    'Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.WinForms.dll', 'WebView2Loader.dll',
    'licenses\webview2\LICENSE.txt', 'licenses\webview2\NOTICE.txt',
    'pdfjs\pdf.mjs', 'pdfjs\pdf.worker.mjs', 'pdfjs\PDFJS-LICENSE.txt',
    'pdfjs\cmaps\LICENSE', 'pdfjs\iccs\LICENSE', 'pdfjs\standard_fonts\LICENSE_FOXIT',
    'pdfjs\standard_fonts\LICENSE_LIBERATION', 'pdfjs\wasm\LICENSE_OPENJPEG',
    'pdfjs\wasm\LICENSE_JBIG2', 'pdfjs\wasm\LICENSE_QCMS'
)
foreach ($path in $required) {
    if (!(Test-Path -LiteralPath (Join-Path $stage $path) -PathType Leaf)) {
        throw "便携包缺少 $path。"
    }
}

$exe = Join-Path $stage '轻心阅读器.exe'
$info = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
if ($info.FileVersion -ne $version -or $info.ProductVersion -ne $version -or
    $info.ProductName -ne '轻心阅读器' -or $info.FileDescription -ne '轻心阅读器') {
    throw '便携包版本或 Windows 文件属性不一致。'
}
foreach ($path in @($exe, (Join-Path $stage 'WebView2Loader.dll'))) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($path))
    try {
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadInt32()
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) {
            throw "PE 架构不是 x64：$([IO.Path]::GetFileName($path))"
        }
    } finally {
        $reader.Dispose()
    }
}
Write-Host "ZIP、SHA-256、x64、版本 $version 及许可文件验证通过。"

& (Join-Path $PSScriptRoot 'BuildTestFixtures.ps1')
$pwsh = Join-Path $PSHOME 'pwsh.exe'
$failed = @()
foreach ($name in @('TestWindowAndBrand.ps1', 'TestBugRegression.ps1', 'TestImageClarity.ps1', 'TestReadingFlow.ps1', 'TestExitBehavior.ps1')) {
    $testArgs = @('-NoProfile', '-File', (Join-Path $PSScriptRoot $name), '-AppPath', $exe)
    if ($name -eq 'TestWindowAndBrand.ps1' -and $ExpectedDpi) { $testArgs += @('-ExpectedDpi', $ExpectedDpi) }
    & $pwsh @testArgs
    if ($LASTEXITCODE -ne 0) { $failed += $name }
}
if ($failed.Count) { throw "回归测试未通过：$($failed -join ', ')" }
Write-Host '便携包已从独立解压目录通过 Windows 回归测试。'
