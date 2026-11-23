param(
  [Parameter(Mandatory=$true)][string]$AppPath,
  [switch]$Interactive
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ViewerTestSupport.ps1')
$folder = Join-Path $PSScriptRoot 'test-fixtures\日本語测试'
$profile = New-ViewerProfile 'exit'

try {
  $first = Start-TestViewer $AppPath $profile $folder -Visible:$Interactive
  Wait-Viewer $first 'document.getElementById("count").textContent==="3 张"'
  $beforeClose = Read-TestSettings $profile
  if ($Interactive) {
    Write-Host "请关闭测试窗口以继续测试（PID $($first.Process.Id)）。"
  } else {
    # Process.CloseMainWindow cannot find a top-level window started hidden.
    Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class TestWindowClose {
    private delegate bool WindowCallback(IntPtr window, IntPtr state);
    [DllImport("user32.dll")] private static extern bool EnumWindows(WindowCallback callback, IntPtr state);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint owner);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);

    public static bool Request(uint processId, string title) {
        bool sent = false;
        EnumWindows(delegate(IntPtr window, IntPtr state) {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != processId) return true;
            StringBuilder caption = new StringBuilder(128);
            GetWindowText(window, caption, caption.Capacity);
            if (!String.Equals(caption.ToString(), title, StringComparison.Ordinal)) return true;
            sent = PostMessage(window, 0x0010, IntPtr.Zero, IntPtr.Zero); // WM_CLOSE
            return false;
        }, IntPtr.Zero);
        return sent;
    }
}
'@
    if (![TestWindowClose]::Request([uint32]$first.Process.Id, '轻心阅读器')) {
      throw '无法向独立测试窗口发送正常关闭请求。'
    }
  }
  $exitTimeout = if ($Interactive) { 240000 } else { 12000 }
  if (!$first.Process.WaitForExit($exitTimeout) -or $first.Process.ExitCode -ne 0) { throw '测试窗口未正常退出。' }
  $afterClose = Read-TestSettings $profile

  $second = Start-TestViewer $AppPath $profile
  Wait-Viewer $second '!document.getElementById("home").classList.contains("hidden")'
  $homepageShown = Read-Viewer $second '!document.getElementById("home").classList.contains("hidden")'
  Read-Viewer $second 'document.getElementById("homeImage").click()' | Out-Null
  $restart = Read-Viewer $second '({count:document.getElementById("count").textContent,label:document.getElementById("folderName").textContent,empty:!document.getElementById("empty").classList.contains("hidden")})'
  $passed = $beforeClose.lastFolder -eq $folder -and !$afterClose.Contains('lastFolder') -and !$afterClose.Contains('currentName') -and
    $homepageShown -and $restart.count -eq '0 张' -and $restart.label -eq '尚未选择文件夹' -and $restart.empty
  [pscustomobject]@{HadFolderBeforeExit=$beforeClose.lastFolder -eq $folder;FolderCleared=!$afterClose.Contains('lastFolder');Homepage=$homepageShown;Restart=$restart;Passed=$passed} |
    ConvertTo-Json -Depth 5 -Compress
  if (!$passed) { exit 1 }
} finally { Clear-ViewerTests }
