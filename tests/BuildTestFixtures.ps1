#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$cache = Join-Path $root '.cache'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
New-Item -ItemType Directory -Path $cache -Force | Out-Null
$generator = Join-Path $cache 'GenerateReaderFixtures.exe'
& $compiler /nologo /target:exe /platform:x64 /codepage:65001 "/out:$generator" /reference:System.Drawing.dll /reference:System.IO.Compression.dll (Join-Path $PSScriptRoot 'GenerateReaderFixtures.cs')
if ($LASTEXITCODE -ne 0) { throw '测试文件生成器编译失败。' }
& $generator (Join-Path $PSScriptRoot 'test-fixtures')
if ($LASTEXITCODE -ne 0) { throw '生成测试文件失败。' }
