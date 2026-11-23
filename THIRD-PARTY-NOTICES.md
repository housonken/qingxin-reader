# 第三方组件声明

项目自有源码、图标生成器和测试样例使用 [MIT License](LICENSE)。从上游下载并纳入 Windows 便携包的组件遵循各自的许可证。下列文件路径相对于 ZIP 解压后的根目录。

| 组件 | 上游和许可 | 随包文件 |
| --- | --- | --- |
| Microsoft Edge WebView2 SDK 1.0.2535.41 | Copyright (c) Microsoft Corporation。BSD 3-Clause。SDK 自带其他第三方声明。 [NuGet 包](https://www.nuget.org/packages/Microsoft.Web.WebView2/1.0.2535.41) | 两个 Microsoft.Web.WebView2 托管 DLL、x64 WebView2Loader.dll、`licenses/webview2/LICENSE.txt`、`licenses/webview2/NOTICE.txt` |
| Mozilla PDF.js 6.2.108 | PDF.js 主库和 Worker 使用 Apache License 2.0。 [上游发行版](https://github.com/mozilla/pdf.js/releases/tag/v6.2.108) | `pdfjs/pdf.mjs`、`pdfjs/pdf.worker.mjs`、`pdfjs/PDFJS-LICENSE.txt` |
| PDF.js CMaps 和 ICC 色彩配置 | CMaps 使用 Adobe 的 BSD 条款，ICC 配置采用 CC0。 | `pdfjs/cmaps/LICENSE`、`pdfjs/iccs/LICENSE` |
| PDF.js 标准字体 | Foxit 字体使用 PDF.js 随附的 BSD 条款，Liberation 字体使用 SIL Open Font License 1.1。 | `pdfjs/standard_fonts/LICENSE_FOXIT`、`pdfjs/standard_fonts/LICENSE_LIBERATION` |
| PDF.js 图像解码和色彩处理 | JBIG2、OpenJPEG 和 QCMS 等组件按 PDF.js 分发包随附的 BSD、Apache 2.0 或 MIT 条款分发。 | `pdfjs/wasm/LICENSE_*` |

.NET Framework、Microsoft Edge WebView2 Evergreen Runtime 和 Windows 系统字体由用户的系统提供。其中 WebView2 Runtime 可从 Microsoft 获取。 [WebView2 Runtime 下载](https://developer.microsoft.com/microsoft-edge/webview2/)
