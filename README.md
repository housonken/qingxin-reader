# 轻心阅读器 · Qingxin Reader

轻心阅读器是面向 Windows 的简体中文本地阅读器。打开程序后，可从首页进入图片、PDF 或电子书模块，也可直接拖入文件。

| 模块 | 功能 |
| --- | --- |
| 图片 | 浏览 JPG／JPEG、PNG、WebP。支持单图、无缝连续阅读、文件排序、缩放、拖动、沉浸模式和每 8 秒自动播放。 |
| PDF | 连续滚动或逐页阅读，支持跳页、缩放、旋转、全屏和自动保存进度。 |
| EPUB / TXT | 上下滚动或左右翻页，支持目录、正文搜索、中西文字体选择、字号、行距、页面宽度和自动保存进度。 |

## 下载与运行

1. 从 [轻心阅读器 2.0.3.2](https://github.com/housonken/qingxin-reader/releases/tag/v2.0.3.2) 下载 [Windows x64 免安装版](https://github.com/housonken/qingxin-reader/releases/download/v2.0.3.2/qingxin-reader-v2.0.3.2-windows-x64.zip) 和 [SHA256SUMS.txt](https://github.com/housonken/qingxin-reader/releases/download/v2.0.3.2/SHA256SUMS.txt)。
2. 将 ZIP 完整解压到一个新文件夹，双击 `轻心阅读器.exe`。请保留同目录内的 DLL、`pdfjs` 和许可证文件。
3. 系统需要 Windows 11 x64、.NET Framework 4.8 或更新版本，以及 Microsoft Edge WebView2 Evergreen Runtime。若缺少 WebView2，可安装 Microsoft 提供的 x64 Evergreen 运行时。 [WebView2 Runtime 下载](https://developer.microsoft.com/microsoft-edge/webview2/)

如需校验 ZIP，在下载目录运行以下命令，将输出的 `Hash` 与 `SHA256SUMS.txt` 比较。此版本的 EXE 未进行代码签名。

~~~powershell
Get-FileHash -Algorithm SHA256 .\qingxin-reader-v2.0.3.2-windows-x64.zip
~~~

## 使用

- 从资源管理器拖入 JPG、PNG、WebP 图片或图片文件夹，或在图片模块选择文件夹。文件夹读取范围为当前层级。点击“关闭文件夹”可清空图片，下次启动会回到首页。
- 点击 **1:1** 或按 **1** 以原始像素查看图片，按 **0** 恢复单图适应窗口或连续阅读适应宽度。单图底部显示原图尺寸及实际缩放比例。
- 连续阅读时按 **Ctrl + 滚轮** 缩放。单图模式支持双击大图查看原始大小、滚轮缩放、图片拖动和方向键切换。
- PDF 和电子书可通过对应模块打开，也可拖入窗口。PDF 不支持带密码文件，EPUB 不支持 DRM。
- 电子书左右翻页时，点击页边或按 **← / →**、**Page Up / Page Down** 翻页。按 **Ctrl + F** 在书中搜索。
- 在 **Aa 排版** 中分别选择中文和西文字体。默认使用宋体和 Times New Roman。窄窗口下还可以在这里调节字号、行距和页宽。
- 2.0.3.2 下载包不含方正新楷体。若已有可供本人使用的方正新楷体简体，可将字体文件放在 `%LOCALAPPDATA%\QingYueImageViewer\Fonts\FZXKTJW.TTF`。重启阅读器后，在 **Aa 排版** 的 **中文字体** 中选择 **方正新楷体**。
- 窗口模式下，三个模块的顶部工具栏和单图模式的底部工具栏始终可见。按 **F11** 或 **F** 进入全屏后，工具栏自动隐藏。单击图片、PDF 页面或电子书正文中间可显示或隐藏工具栏。
- 按 **Esc** 收起已打开的面板或退出全屏。图片单图和 PDF 单页模式可以按 **← / →** 浏览。
- 程序在本机保存 PDF、EPUB、TXT 的阅读进度与窗口设置。沿用旧版的 `%LOCALAPPDATA%\QingYueImageViewer\settings.json`，无需迁移。程序首页不展示最近阅读列表。

## 从源码构建

在 Windows x64 上使用 PowerShell 7.2 或以上版本和 .NET Framework 的 64 位 C# 编译器。WinForms 是窗口外壳，WebView2 加载内置界面，PDF.js 负责 PDF 渲染。应用的入口在 [src/Program.cs](src/Program.cs)，界面在 [src/app.html](src/app.html)。

~~~powershell
pwsh -NoProfile -File .\build.ps1 -SystemFontsOnly
~~~

构建脚本从 NuGet 和 Mozilla 官方发行页下载固定版本的依赖，校验 SHA-256 后编译。2.0.3.2 公开版使用 `-SystemFontsOnly` 构建，ZIP 和对应的 `SHA256SUMS.txt` 写入 `.cache/test-artifacts`。构建过程不会复制本机的个人字体。

不带参数的构建方式仅用于另行取得字体嵌入和分发授权的版本。该方式从 `.release-deps` 读取 `FZNewKai.ttf` 或 `FZNewKai.otf`，核对字体族名并将字体编入 EXE，输出至 `artifacts`。仓库不提供这些字体文件。

## 回归测试

构建后，使用以下命令验证生成的 ZIP。测试会从独立目录运行解压后的 EXE，并在临时配置目录使用程序生成的图片、PDF 和 EPUB，以及仓库自带的 TXT。

~~~powershell
pwsh -NoProfile -File .\tests\TestRelease.ps1 -Archive .\.cache\test-artifacts\qingxin-reader-v2.0.3.2-windows-x64.zip
~~~

## 许可证

项目自有代码采用 [MIT License](LICENSE)。第三方组件及其许可见 [第三方组件声明](THIRD-PARTY-NOTICES.md)，版本变更见 [更新记录](CHANGELOG.md)。
