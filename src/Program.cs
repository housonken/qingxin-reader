using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Web.Script.Serialization;
using System.Xml;
using System.Xml.Linq;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

[assembly: AssemblyTitle(QingYueViewer.Program.DisplayName)]
[assembly: AssemblyProduct(QingYueViewer.Program.DisplayName)]
[assembly: AssemblyDescription("简洁轻量的本地图片、PDF 与电子书阅读器")]
[assembly: AssemblyVersion("2.0.3.2")]
[assembly: AssemblyFileVersion("2.0.3.2")]

namespace QingYueViewer
{
    internal static class Program
    {
        internal const string DisplayName = "轻心阅读器";

        [STAThread]
        private static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.ThreadException += delegate(object sender, System.Threading.ThreadExceptionEventArgs e)
            {
                MessageBox.Show(e.Exception.Message, DisplayName, MessageBoxButtons.OK, MessageBoxIcon.Error);
            };
            string initialPath = args != null && args.Length > 0 ? args[0] : null;
            Application.Run(new ViewerForm(initialPath));
        }
    }

    internal sealed class ViewerForm : Form
    {
        private const string InterfaceUrl = "https://qingyue-app.example/index.html";
        private const string NewKaiUrl = "https://qingyue-app.example/fonts/new-kai";
        private static readonly string NewKaiResource = Assembly.GetExecutingAssembly().GetManifestResourceNames()
            .FirstOrDefault(name => name == "QingYueViewer.FZNewKai.ttf" || name == "QingYueViewer.FZNewKai.otf");
        // Keep the existing profile when the executable and its display name change.
        private const string AppDataFolderName = "QingYueImageViewer";
        private readonly WebView2 browser;
        private readonly JavaScriptSerializer json;
        private readonly string settingsPath;
        private readonly string userNewKaiPath;
        private readonly string settingsMutexName;
        private readonly HashSet<string> allowedImagePaths;
        private readonly Dictionary<string, string> imageRequestPaths;
        private readonly object imageRequestLock;
        private readonly string initialPath;
        private Dictionary<string, object> settings;
        private string selectedFolder;
        private string activeDocumentPath;
        private string activeDocumentKind;
        private string activeDocumentToken;
        private long documentBatchId;
        private long imageBatchId;
        private bool flushingOnClose;
        private bool progressFlushedOnClose;
        private CoreWebView2Environment webEnvironment;
        private bool isFullscreen;
        private FormBorderStyle savedBorderStyle;
        private FormWindowState savedWindowState;
        private Rectangle savedWindowBounds;
        private string savedWindowScreen;
        private bool savedTopMost;

        public ViewerForm(string initialPath)
        {
            this.initialPath = string.IsNullOrWhiteSpace(initialPath) ? null : initialPath;
            Text = Program.DisplayName;
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = new Size(900, 600);
            Width = 1280;
            Height = 820;
            BackColor = Color.FromArgb(246, 247, 249);
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            AutoScaleMode = AutoScaleMode.Dpi;
            AllowDrop = true;

            json = new JavaScriptSerializer();
            json.MaxJsonLength = int.MaxValue;
            allowedImagePaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            imageRequestPaths = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            imageRequestLock = new object();
            settingsPath = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                AppDataFolderName,
                "settings.json");
            userNewKaiPath = Path.Combine(Path.GetDirectoryName(settingsPath), "Fonts", "FZXKTJW.TTF");
            using (SHA256 hash = SHA256.Create())
            {
                byte[] key = hash.ComputeHash(Encoding.UTF8.GetBytes(settingsPath.ToUpperInvariant()));
                settingsMutexName = @"Local\QingYueViewer.Settings." + BitConverter.ToString(key).Replace("-", "");
            }
            settings = LoadSettings();

            browser = new WebView2();
            browser.Dock = DockStyle.Fill;
            Controls.Add(browser);

            Shown += async delegate { await InitializeBrowserAsync(); };
            FormClosing += OnViewerClosing;
            DragEnter += ViewerDragEnter;
            DragDrop += ViewerDragDrop;
            KeyPreview = true;
            KeyDown += ViewerFormKeyDown;
        }

        private async Task InitializeBrowserAsync()
        {
            try
            {
                string dataFolder = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    AppDataFolderName,
                    "WebView2");
                Directory.CreateDirectory(dataFolder);

                CoreWebView2EnvironmentOptions options = new CoreWebView2EnvironmentOptions(
                    "--disk-cache-size=67108864");
                webEnvironment = await CoreWebView2Environment.CreateAsync(null, dataFolder, options);
                await browser.EnsureCoreWebView2Async(webEnvironment);

                browser.CoreWebView2.Settings.AreDefaultContextMenusEnabled = false;
                browser.CoreWebView2.Settings.AreDevToolsEnabled = false;
                browser.CoreWebView2.Settings.IsStatusBarEnabled = false;
                browser.CoreWebView2.Settings.IsZoomControlEnabled = false;
                browser.CoreWebView2.Settings.IsPasswordAutosaveEnabled = false;
                browser.CoreWebView2.Settings.IsGeneralAutofillEnabled = false;
                browser.AllowExternalDrop = true;
                browser.CoreWebView2.NavigationStarting += delegate(object sender, CoreWebView2NavigationStartingEventArgs e)
                {
                    e.Cancel = !string.Equals(e.Uri, InterfaceUrl, StringComparison.Ordinal);
                };
                browser.CoreWebView2.FrameNavigationStarting += delegate(object sender, CoreWebView2NavigationStartingEventArgs e)
                {
                    if (e.Uri == "about:blank" || e.Uri == "about:srcdoc") return;
                    Uri uri;
                    e.Cancel = !Uri.TryCreate(e.Uri, UriKind.Absolute, out uri)
                        || !IsLocalHost(uri, "qingyue-app.example")
                        || activeDocumentKind != "epub"
                        || !uri.AbsolutePath.StartsWith("/book/" + activeDocumentToken + "/", StringComparison.Ordinal);
                };
                browser.CoreWebView2.WebMessageReceived += WebMessageReceived;
                browser.CoreWebView2.AddWebResourceRequestedFilter(
                    "*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
                browser.CoreWebView2.WebResourceRequested += LocalWebResourceRequested;
                browser.CoreWebView2.NewWindowRequested += delegate(object sender, CoreWebView2NewWindowRequestedEventArgs e)
                {
                    e.Handled = true;
                };
                browser.CoreWebView2.Navigate(InterfaceUrl);
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "程序无法启动界面。请确认系统已安装 Microsoft Edge WebView2 Runtime。\n\n" + ex.Message,
                    Program.DisplayName,
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error);
                Close();
            }
        }

        private static string ReadEmbeddedHtml()
        {
            Assembly assembly = Assembly.GetExecutingAssembly();
            using (Stream stream = assembly.GetManifestResourceStream("QingYueViewer.app.html"))
            {
                if (stream == null) throw new InvalidOperationException("找不到内置界面资源。");
                using (StreamReader reader = new StreamReader(stream, Encoding.UTF8))
                {
                    return reader.ReadToEnd();
                }
            }
        }

        private static string[] InstalledReadingFonts()
        {
            HashSet<string> names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            using (var installed = new System.Drawing.Text.InstalledFontCollection())
            {
                foreach (FontFamily family in installed.Families)
                {
                    using (family)
                    {
                        try
                        {
                            names.Add(family.GetName(1033));
                            names.Add(family.GetName(2052));
                        }
                        catch (ArgumentException) { } // Some fonts have no localized family name.
                    }
                }
            }
            return names.ToArray();
        }

        private async void WebMessageReceived(object sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            if (!string.Equals(e.Source, InterfaceUrl, StringComparison.Ordinal)) return;
            try
            {
                string raw = e.TryGetWebMessageAsString();
                Dictionary<string, object> message = json.Deserialize<Dictionary<string, object>>(raw);
                string action = GetString(message, "action");

                if (action == "ready")
                {
                    RestoreWindowSettings();
                    Send(new { type = "ready", settings = settings, fonts = InstalledReadingFonts(),
                        newKaiUrl = NewKaiResource != null || File.Exists(userNewKaiPath) ? NewKaiUrl : null });
                    if (!string.IsNullOrWhiteSpace(initialPath) && (File.Exists(initialPath) || Directory.Exists(initialPath)))
                        await OpenPathsAsync(new[] { initialPath });
                }
                else if (action == "chooseFolder")
                {
                    ChooseFolder();
                }
                else if (action == "closeFolder")
                {
                    CloseFolder();
                }
                else if (action == "saveSettings")
                {
                    SaveSettingsFromMessage(message);
                }
                else if (action == "toggleFullscreen")
                {
                    SetFullscreen(!isFullscreen);
                }
                else if (action == "exitFullscreen")
                {
                    SetFullscreen(false);
                }
                else if (action == "webDrop")
                {
                    await ResolveWebDroppedPathsAsync(GetInt(message, "count", 0));
                }
                else if (action == "choosePdf")
                {
                    ChooseDocument("pdf");
                }
                else if (action == "chooseBook")
                {
                    ChooseDocument("book");
                }
                else if (action == "saveDocumentProgress")
                {
                    SaveDocumentProgress(message);
                }
                else if (action == "returnHome")
                {
                    CloseActiveContent();
                }
            }
            catch (Exception ex)
            {
                Send(new { type = "error", message = ex.Message });
            }
        }

        private async void ChooseFolder()
        {
            using (FolderBrowserDialog dialog = new FolderBrowserDialog())
            {
                dialog.Description = "选择包含图片的文件夹（不会读取子文件夹）";
                dialog.ShowNewFolderButton = false;
                if (!string.IsNullOrWhiteSpace(selectedFolder) && Directory.Exists(selectedFolder))
                    dialog.SelectedPath = selectedFolder;

                if (dialog.ShowDialog(this) == DialogResult.OK)
                    await LoadFolderAsync(dialog.SelectedPath, false);
            }
        }

        private void CloseFolder()
        {
            imageBatchId++;
            selectedFolder = null;
            lock (imageRequestLock)
            {
                imageRequestPaths.Clear();
                allowedImagePaths.Clear();
            }
            UpdateSettings(ClearFolderSession);
            Send(new { type = "folderClosed" });
        }

        private static void ClearFolderSession(Dictionary<string, object> values)
        {
            values.Remove("lastFolder");
            values.Remove("currentName");
            values["scrollY"] = 0;
        }

        private async Task LoadFolderAsync(string folder, bool restorePosition)
        {
            string fullFolder = new DirectoryInfo(folder).FullName;
            if (!Directory.Exists(fullFolder)) return;

            try
            {
                List<string> paths = Directory
                    .EnumerateFiles(fullFolder, "*", System.IO.SearchOption.TopDirectoryOnly)
                    .Where(IsSupportedImage)
                    .ToList();
                await LoadImagePathsAsync(paths, fullFolder, GetFolderDisplayName(fullFolder), null, false, restorePosition);
            }
            catch (Exception ex) { Send(new { type = "error", message = "无法打开文件夹：" + ex.Message }); }
        }

        private async void ViewerDragDrop(object sender, DragEventArgs e)
        {
            if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
            string[] dropped = e.Data.GetData(DataFormats.FileDrop) as string[];
            if (dropped == null || dropped.Length == 0) return;

            try
            {
                await OpenPathsAsync(dropped);
            }
            catch (Exception ex)
            {
                Send(new { type = "error", message = "无法打开拖入的内容：" + ex.Message });
            }
        }

        private void ViewerDragEnter(object sender, DragEventArgs e)
        {
            if (!e.Data.GetDataPresent(DataFormats.FileDrop))
            {
                e.Effect = DragDropEffects.None;
                return;
            }
            string[] paths = e.Data.GetData(DataFormats.FileDrop) as string[];
            bool acceptable = paths != null && paths.Any(path => Directory.Exists(path) || (File.Exists(path) && IsSupportedOpenPath(path)));
            e.Effect = acceptable ? DragDropEffects.Copy : DragDropEffects.None;
        }

        private async void ChooseDocument(string kind)
        {
            using (OpenFileDialog dialog = new OpenFileDialog())
            {
                dialog.Multiselect = false;
                dialog.Title = kind == "pdf" ? "选择 PDF 文件" : "选择 EPUB 或 TXT 电子书";
                dialog.Filter = kind == "pdf"
                    ? "PDF 文档 (*.pdf)|*.pdf"
                    : "电子书 (*.epub;*.txt)|*.epub;*.txt|EPUB 电子书 (*.epub)|*.epub|文本文件 (*.txt)|*.txt";
                if (dialog.ShowDialog(this) == DialogResult.OK)
                    await OpenDocumentAsync(dialog.FileName);
            }
        }

        private async Task OpenPathsAsync(IEnumerable<string> paths)
        {
            List<string> input = paths.Where(path => !string.IsNullOrWhiteSpace(path)).ToList();
            if (input.Count == 1 && File.Exists(input[0]) && IsSupportedDocument(input[0]))
            {
                await OpenDocumentAsync(input[0]);
                return;
            }
            await LoadDroppedPathsAsync(input);
        }

        private async Task OpenDocumentAsync(string path)
        {
            if (flushingOnClose) return;
            string fullPath = Path.GetFullPath(path);
            if (!File.Exists(fullPath) || !IsSupportedDocument(fullPath))
            {
                Send(new { type = "error", message = "不支持这个文件格式。" });
                return;
            }

            long documentBatch = ++documentBatchId;
            string token = Guid.NewGuid().ToString("N");
            string kind = Path.GetExtension(fullPath).Substring(1).ToLowerInvariant();
            List<object> chapters = null;
            // Keep the previous book and its progress token valid until the new book is readable.
            if (kind != "pdf")
            {
                try
                {
                    chapters = await Task.Run(delegate
                    {
                        return kind == "txt" ? ReadTextBook(fullPath) : ReadEpubBook(fullPath, token);
                    });
                }
                catch (Exception ex)
                {
                    if (documentBatch == documentBatchId && !flushingOnClose)
                        Send(new { type = "error", message = "无法打开电子书：" + ex.Message });
                    return;
                }
                if (documentBatch != documentBatchId || flushingOnClose) return;
            }
            await FlushDocumentProgressAsync();
            if (documentBatch != documentBatchId || flushingOnClose) return;
            settings = LoadSettings();
            CloseFolderSilently();
            activeDocumentPath = fullPath;
            activeDocumentToken = token;
            activeDocumentKind = kind;
            object progress = GetDocumentProgress(fullPath);
            if (kind == "pdf")
            {
                Send(new
                {
                    type = "pdfLoaded",
                    name = Path.GetFileName(fullPath),
                    path = fullPath,
                    token = token,
                    url = "https://qingyue-app.example/document/" + token + "/file.pdf",
                    progress = progress
                });
            }
            else
            {
                Send(new
                {
                    type = "bookLoaded",
                    kind = kind,
                    name = Path.GetFileNameWithoutExtension(fullPath),
                    path = fullPath,
                    token = token,
                    chapters = chapters,
                    progress = progress,
                    preferences = GetBookPreferences()
                });
            }
        }

        private void CloseFolderSilently()
        {
            imageBatchId++;
            selectedFolder = null;
            lock (imageRequestLock)
            {
                imageRequestPaths.Clear();
                allowedImagePaths.Clear();
            }
            ClearFolderSession(settings);
        }

        private void CloseActiveContent()
        {
            documentBatchId++;
            CloseFolderSilently();
            activeDocumentPath = null;
            activeDocumentKind = null;
            activeDocumentToken = null;
            UpdateSettings(ClearFolderSession);
        }

        private void SaveDocumentProgress(Dictionary<string, object> message)
        {
            object value;
            string path = activeDocumentPath;
            if (path == null || GetString(message, "token") != activeDocumentToken
                || !GetString(message, "path").Equals(path, StringComparison.OrdinalIgnoreCase)
                || !message.TryGetValue("progress", out value)) return;
            Dictionary<string, object> change = value as Dictionary<string, object>;
            long timestamp = GetProgressTimestamp(change);
            if (timestamp <= 0) return;
            Dictionary<string, object> preferences = GetMap(message, "preferences");

            UpdateSettings(values =>
            {
                Dictionary<string, object> map = GetMap(values, "documentProgress");
                if (map == null) values["documentProgress"] = map = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
                string key = FindDocumentKey(map, path);
                Dictionary<string, object> record = GetMap(map, key);
                if (GetProgressTimestamp(record) >= timestamp) return;
                if (record == null) map[key] = record = new Dictionary<string, object>();
                foreach (KeyValuePair<string, object> item in change) record[item.Key] = item.Value;
                if (preferences != null)
                {
                    Dictionary<string, object> globalPreferences = GetMap(values, "bookPreferences");
                    if (globalPreferences == null) values["bookPreferences"] = globalPreferences = new Dictionary<string, object>();
                    bool updateDefaults = GetProgressTimestamp(globalPreferences) < timestamp;
                    foreach (KeyValuePair<string, object> item in preferences)
                    {
                        record[item.Key] = item.Value;
                        if (updateDefaults) globalPreferences[item.Key] = item.Value;
                    }
                    if (updateDefaults) globalPreferences["updatedAt"] = timestamp;
                }
            });
        }

        private async Task FlushDocumentProgressAsync()
        {
            if (activeDocumentPath == null || browser.CoreWebView2 == null) return;
            try
            {
                // Use the same JSON representation as normal WebView messages. A snapshot
                // can have optional JavaScript fields that ExecuteScriptAsync cannot export.
                Task<string> capture = browser.ExecuteScriptAsync("JSON.stringify(window.readPendingDocumentProgress?.() ?? null)");
                if (await Task.WhenAny(capture, Task.Delay(1500)) != capture) return;
                string payload = json.Deserialize<string>(await capture);
                if (!string.IsNullOrEmpty(payload) && payload != "null")
                {
                    Dictionary<string, object> progress = json.Deserialize<Dictionary<string, object>>(payload);
                    if (progress != null) SaveDocumentProgress(progress);
                }
            }
            catch (Exception ex) { System.Diagnostics.Trace.WriteLine(ex.Message); }
        }

        private object GetDocumentProgress(string path)
        {
            Dictionary<string, object> map = GetMap(settings, "documentProgress");
            object progress;
            return map != null && map.TryGetValue(FindDocumentKey(map, path), out progress) ? progress : null;
        }

        private object GetBookPreferences()
        {
            object value;
            return settings.TryGetValue("bookPreferences", out value) ? value : null;
        }

        private static string FindDocumentKey(Dictionary<string, object> map, string path)
        {
            if (map.ContainsKey(path)) return path;
            return map.Keys.FirstOrDefault(key => key.Equals(path, StringComparison.OrdinalIgnoreCase)) ?? path;
        }

        private static Dictionary<string, object> GetMap(Dictionary<string, object> values, string key)
        {
            object value;
            return values.TryGetValue(key, out value) ? value as Dictionary<string, object> : null;
        }

        private static long GetProgressTimestamp(Dictionary<string, object> record)
        {
            long timestamp;
            return record != null && long.TryParse(GetString(record, "updatedAt"), out timestamp) ? timestamp : 0;
        }

        private async Task LoadDroppedPathsAsync(IEnumerable<string> droppedPaths)
        {
            List<string> input = droppedPaths.Where(path => !string.IsNullOrWhiteSpace(path)).ToList();
            List<string> imagePaths = new List<string>();
            List<string> folders = new List<string>();
            string firstImage = null;

            foreach (string inputPath in input)
            {
                string fullPath = Path.GetFullPath(inputPath);
                if (Directory.Exists(fullPath))
                {
                    folders.Add(fullPath);
                    imagePaths.AddRange(Directory
                        .EnumerateFiles(fullPath, "*", System.IO.SearchOption.TopDirectoryOnly)
                        .Where(IsSupportedImage));
                }
                else if (File.Exists(fullPath) && IsSupportedImage(fullPath))
                {
                    if (firstImage == null) firstImage = fullPath;
                    imagePaths.Add(fullPath);
                }
            }

            imagePaths = imagePaths
                .Select(Path.GetFullPath)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();

            if (imagePaths.Count == 0)
            {
                Send(new { type = "error", message = "拖入的内容中没有 JPG、PNG 或 WebP 图片。" });
                return;
            }

            bool oneFolder = folders.Count == 1 && input.Count == 1;
            string folder = oneFolder ? folders[0] : Path.GetDirectoryName(imagePaths[0]);
            string label = oneFolder ? GetFolderDisplayName(folder) : "已拖入 " + imagePaths.Count + " 张图片";
            await LoadImagePathsAsync(imagePaths, folder, label, firstImage, firstImage != null, false);
        }

        private async Task ResolveWebDroppedPathsAsync(int count)
        {
            if (count <= 0 || browser.CoreWebView2 == null) return;
            List<string> paths = new List<string>();
            Exception resolutionError = null;

            try
            {
                for (int i = 0; i < count; i++)
                {
                    string evaluateParameters = json.Serialize(new
                    {
                        expression = "window.__qingYueDroppedFiles[" + i + "]",
                        objectGroup = "qingYueDrop",
                        returnByValue = false
                    });
                    string evaluatedJson = await browser.CoreWebView2.CallDevToolsProtocolMethodAsync(
                        "Runtime.evaluate",
                        evaluateParameters);
                    Dictionary<string, object> evaluated = json.Deserialize<Dictionary<string, object>>(evaluatedJson);
                    object resultValue;
                    Dictionary<string, object> result = evaluated.TryGetValue("result", out resultValue)
                        ? resultValue as Dictionary<string, object>
                        : null;
                    string objectId = result == null ? string.Empty : GetString(result, "objectId");
                    if (string.IsNullOrWhiteSpace(objectId)) continue;

                    string fileInfoJson = await browser.CoreWebView2.CallDevToolsProtocolMethodAsync(
                        "DOM.getFileInfo",
                        json.Serialize(new { objectId = objectId }));
                    Dictionary<string, object> fileInfo = json.Deserialize<Dictionary<string, object>>(fileInfoJson);
                    string path = GetString(fileInfo, "path");
                    if (!string.IsNullOrWhiteSpace(path)) paths.Add(path);
                }
            }
            catch (Exception ex)
            {
                resolutionError = ex;
            }

            try
            {
                await browser.CoreWebView2.CallDevToolsProtocolMethodAsync(
                    "Runtime.releaseObjectGroup",
                    json.Serialize(new { objectGroup = "qingYueDrop" }));
                await browser.ExecuteScriptAsync("window.__qingYueDroppedFiles=[];");
            }
            catch { }

            if (resolutionError != null) throw resolutionError;

            if (paths.Count == 0)
            {
                Send(new { type = "error", message = "无法读取拖入项目的本地路径。" });
                return;
            }
            await OpenPathsAsync(paths);
        }

        private async Task LoadImagePathsAsync(
            IEnumerable<string> sourcePaths,
            string folder,
            string label,
            string initialPath,
            bool openSingle,
            bool restorePosition)
        {
            long documentBatch = ++documentBatchId;
            long batchId = ++imageBatchId;
            List<FileInfo> imageFiles = sourcePaths
                .Where(path => File.Exists(path) && IsSupportedImage(path))
                .Select(path => new FileInfo(Path.GetFullPath(path)))
                .GroupBy(info => info.FullName, StringComparer.OrdinalIgnoreCase)
                .Select(group => group.First())
                .ToList();

            Dictionary<string, Size> dimensions = await Task.Run(delegate
            {
                Dictionary<string, Size> result = new Dictionary<string, Size>(StringComparer.OrdinalIgnoreCase);
                foreach (FileInfo imageFile in imageFiles)
                {
                    int width;
                    int height;
                    if (TryGetImageDimensions(imageFile.FullName, out width, out height))
                        result[imageFile.FullName] = new Size(width, height);
                }
                return result;
            });

            if (batchId != imageBatchId || documentBatch != documentBatchId || flushingOnClose) return;
            await FlushDocumentProgressAsync();
            if (batchId != imageBatchId || documentBatch != documentBatchId || flushingOnClose) return;
            activeDocumentPath = null;
            activeDocumentKind = null;
            activeDocumentToken = null;
            selectedFolder = folder;
            UpdateSettings(values => values["lastFolder"] = folder);
            lock (imageRequestLock)
            {
                imageRequestPaths.Clear();
                allowedImagePaths.Clear();
            }

            List<object> files = new List<object>();
            for (int i = 0; i < imageFiles.Count; i++)
            {
                FileInfo info = imageFiles[i];
                Size dimensionsForFile;
                dimensions.TryGetValue(info.FullName, out dimensionsForFile);
                string token = batchId.ToString("x") + "-" + i.ToString("x");
                lock (imageRequestLock)
                {
                    imageRequestPaths[token] = info.FullName;
                    allowedImagePaths.Add(info.FullName);
                }
                files.Add((object)new
                {
                    name = info.Name,
                    path = info.FullName,
                    url = "https://qingyue-image.example/" + token + "/" + Uri.EscapeDataString(info.Name),
                    modified = ToUnixMilliseconds(info.LastWriteTimeUtc),
                    created = ToUnixMilliseconds(info.CreationTimeUtc),
                    size = info.Length,
                    width = dimensionsForFile.Width,
                    height = dimensionsForFile.Height
                });
            }

            Send(new
            {
                type = "folderLoaded",
                folder = label,
                files = files,
                settings = settings,
                initialPath = initialPath,
                openSingle = openSingle,
                restorePosition = restorePosition
            });
            await Task.Yield();
        }

        private async void LocalWebResourceRequested(object sender, CoreWebView2WebResourceRequestedEventArgs e)
        {
            CoreWebView2Deferral deferral = e.GetDeferral();
            try
            {
                Uri uri = new Uri(e.Request.Uri);
                if (uri.Scheme == "data" || uri.Scheme == "blob" || uri.Scheme == "about") return;
                if (IsLocalHost(uri, "qingyue-image.example"))
                {
                    string filePath = null;
                    string[] parts = uri.AbsolutePath.Trim('/').Split('/');
                    string token = parts.Length > 0 ? parts[0] : string.Empty;
                    lock (imageRequestLock) imageRequestPaths.TryGetValue(token, out filePath);
                    bool allowed;
                    lock (imageRequestLock) allowed = !string.IsNullOrWhiteSpace(filePath) && allowedImagePaths.Contains(filePath);
                    if (!allowed || !File.Exists(filePath))
                        e.Response = CreateLocalResponse(new byte[0], 404, "Not Found", "text/plain", null);
                    else
                    {
                        byte[] content = await Task.Run(delegate { return File.ReadAllBytes(filePath); });
                        e.Response = CreateLocalResponse(content, 200, "OK", GetContentType(filePath), null);
                    }
                }
                else if (IsLocalHost(uri, "qingyue-app.example"))
                {
                    string requestPath = Uri.UnescapeDataString(uri.AbsolutePath);
                    if (requestPath == "/" || requestPath.Equals("/index.html", StringComparison.OrdinalIgnoreCase))
                    {
                        e.Response = CreateLocalResponse(Encoding.UTF8.GetBytes(ReadEmbeddedHtml()), 200, "OK", "text/html; charset=utf-8", null);
                    }
                    else if (e.ResourceContext == CoreWebView2WebResourceContext.Font && e.Request.Uri == NewKaiUrl
                        && (NewKaiResource != null || File.Exists(userNewKaiPath)))
                    {
                        // A private font in the user's profile stays outside the executable and ZIP.
                        Stream font = NewKaiResource != null
                            ? Assembly.GetExecutingAssembly().GetManifestResourceStream(NewKaiResource)
                            : File.OpenRead(userNewKaiPath);
                        e.Response = webEnvironment.CreateWebResourceResponse(font, 200, "OK",
                            "Content-Type: " + GetContentType(NewKaiResource ?? userNewKaiPath) + "\r\nCache-Control: no-store\r\n");
                    }
                    else if (requestPath.StartsWith("/pdfjs/", StringComparison.OrdinalIgnoreCase))
                    {
                        string assetRoot = Path.GetFullPath(Path.Combine(Application.StartupPath, "pdfjs"));
                        string relative = requestPath.Substring("/pdfjs/".Length).Replace('/', Path.DirectorySeparatorChar);
                        string assetPath = Path.GetFullPath(Path.Combine(assetRoot, relative));
                        if (!assetPath.StartsWith(assetRoot + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) || !File.Exists(assetPath))
                            e.Response = CreateLocalResponse(new byte[0], 404, "Not Found", "text/plain", null);
                        else
                        {
                            byte[] content = await Task.Run(delegate { return File.ReadAllBytes(assetPath); });
                            e.Response = CreateLocalResponse(content, 200, "OK", GetContentType(assetPath), null);
                        }
                    }
                    else if (requestPath.StartsWith("/document/", StringComparison.OrdinalIgnoreCase))
                    {
                        string[] parts = requestPath.Trim('/').Split('/');
                        string documentPath = activeDocumentPath;
                        bool allowed = parts.Length >= 2 && parts[1] == activeDocumentToken
                            && activeDocumentKind == "pdf" && File.Exists(documentPath);
                        if (!allowed) e.Response = CreateLocalResponse(new byte[0], 404, "Not Found", "text/plain", null);
                        else
                        {
                            byte[] content = await Task.Run(delegate { return File.ReadAllBytes(documentPath); });
                            e.Response = CreateLocalResponse(content, 200, "OK", "application/pdf", "Accept-Ranges: none\r\n");
                        }
                    }
                    else if (requestPath.StartsWith("/book/", StringComparison.OrdinalIgnoreCase))
                    {
                        string[] parts = requestPath.Trim('/').Split(new[] { '/' }, 3);
                        bool allowed = parts.Length == 3 && parts[1] == activeDocumentToken
                            && activeDocumentKind == "epub" && File.Exists(activeDocumentPath);
                        byte[] content = allowed ? await ReadEpubEntryAsync(activeDocumentPath, parts[2]) : null;
                        if (content == null) e.Response = CreateLocalResponse(new byte[0], 404, "Not Found", "text/plain", null);
                        else
                        {
                            string security = "Content-Security-Policy: default-src 'self' data:; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; media-src 'self' data:\r\n";
                            e.Response = CreateLocalResponse(content, 200, "OK", GetContentType(parts[2]), security);
                        }
                    }
                    else e.Response = CreateLocalResponse(new byte[0], 404, "Not Found", "text/plain", null);
                }
                else e.Response = CreateLocalResponse(new byte[0], 403, "Local reader only", "text/plain", null);
            }
            catch
            {
                e.Response = CreateLocalResponse(new byte[0], 500, "Read Error", "text/plain", null);
            }
            finally { deferral.Complete(); }
        }

        private static bool IsLocalHost(Uri uri, string host)
        {
            return uri.Scheme == Uri.UriSchemeHttps && uri.IsDefaultPort
                && uri.Host.Equals(host, StringComparison.OrdinalIgnoreCase);
        }

        private CoreWebView2WebResourceResponse CreateLocalResponse(byte[] content, int status, string reason, string mimeType, string extraHeaders)
        {
            MemoryStream stream = new MemoryStream(content, false);
            string headers = "Content-Type: " + mimeType + "\r\n"
                + "Content-Length: " + content.Length + "\r\n"
                + "Cache-Control: private, max-age=3600\r\n"
                + (extraHeaders ?? string.Empty);
            return webEnvironment.CreateWebResourceResponse(stream, status, reason, headers);
        }

        private static string GetContentType(string path)
        {
            string extension = Path.GetExtension(path).ToLowerInvariant();
            if (extension == ".png") return "image/png";
            if (extension == ".webp") return "image/webp";
            if (extension == ".jpg" || extension == ".jpeg") return "image/jpeg";
            if (extension == ".css") return "text/css; charset=utf-8";
            if (extension == ".js" || extension == ".mjs") return "text/javascript; charset=utf-8";
            if (extension == ".xhtml" || extension == ".html" || extension == ".htm") return "text/html; charset=utf-8";
            if (extension == ".svg") return "image/svg+xml";
            if (extension == ".woff") return "font/woff";
            if (extension == ".woff2") return "font/woff2";
            if (extension == ".ttf") return "font/ttf";
            if (extension == ".otf") return "font/otf";
            if (extension == ".wasm") return "application/wasm";
            if (extension == ".bcmap") return "application/octet-stream";
            if (extension == ".xml" || extension == ".opf" || extension == ".ncx") return "application/xml; charset=utf-8";
            return "application/octet-stream";
        }

        private static Task<byte[]> ReadEpubEntryAsync(string epubPath, string entryPath)
        {
            return Task.Run(delegate
            {
                string normalized = entryPath.Replace('\\', '/').TrimStart('/');
                using (FileStream stream = new FileStream(epubPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (ZipArchive archive = new ZipArchive(stream, ZipArchiveMode.Read, false))
                {
                    ZipArchiveEntry entry = FindEpubEntry(archive, normalized);
                    if (entry == null) return null;
                    using (Stream entryStream = entry.Open())
                    using (MemoryStream memory = new MemoryStream())
                    {
                        entryStream.CopyTo(memory);
                        return memory.ToArray();
                    }
                }
            });
        }

        private static bool TryGetImageDimensions(string path, out int width, out int height)
        {
            width = 0;
            height = 0;
            try
            {
                string extension = Path.GetExtension(path).ToLowerInvariant();
                using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (BinaryReader reader = new BinaryReader(stream))
                {
                    if (extension == ".png")
                    {
                        byte[] header = reader.ReadBytes(24);
                        if (header.Length < 24 || header[0] != 0x89 || header[1] != 0x50 || header[2] != 0x4e || header[3] != 0x47) return false;
                        width = ReadInt32BigEndian(header, 16);
                        height = ReadInt32BigEndian(header, 20);
                    }
                    else if (extension == ".jpg" || extension == ".jpeg")
                    {
                        if (reader.ReadByte() != 0xff || reader.ReadByte() != 0xd8) return false;
                        while (stream.Position < stream.Length)
                        {
                            int prefix = reader.ReadByte();
                            if (prefix != 0xff) continue;
                            int marker;
                            do { marker = reader.ReadByte(); } while (marker == 0xff && stream.Position < stream.Length);
                            if (marker == 0xd9 || marker == 0xda) break;
                            if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8)) continue;
                            int segmentLength = ReadUInt16BigEndian(reader);
                            if (segmentLength < 2) return false;
                            bool isStartOfFrame = (marker >= 0xc0 && marker <= 0xc3)
                                || (marker >= 0xc5 && marker <= 0xc7)
                                || (marker >= 0xc9 && marker <= 0xcb)
                                || (marker >= 0xcd && marker <= 0xcf);
                            if (isStartOfFrame)
                            {
                                if (segmentLength < 7) return false;
                                reader.ReadByte();
                                height = ReadUInt16BigEndian(reader);
                                width = ReadUInt16BigEndian(reader);
                                break;
                            }
                            stream.Seek(segmentLength - 2, SeekOrigin.Current);
                        }
                    }
                    else if (extension == ".webp")
                    {
                        byte[] riff = reader.ReadBytes(12);
                        if (riff.Length < 12 || Encoding.ASCII.GetString(riff, 0, 4) != "RIFF" || Encoding.ASCII.GetString(riff, 8, 4) != "WEBP") return false;
                        while (stream.Position + 8 <= stream.Length)
                        {
                            string chunk = Encoding.ASCII.GetString(reader.ReadBytes(4));
                            byte[] sizeBytes = reader.ReadBytes(4);
                            if (sizeBytes.Length < 4) return false;
                            uint chunkSize = ReadUInt32LittleEndian(sizeBytes, 0);
                            long dataStart = stream.Position;
                            int required = chunk == "VP8X" ? 10 : chunk == "VP8 " ? 10 : chunk == "VP8L" ? 5 : 0;
                            if (required > 0 && chunkSize >= required)
                            {
                                byte[] data = reader.ReadBytes(required);
                                if (data.Length < required) return false;
                                if (chunk == "VP8X")
                                {
                                    width = 1 + ReadUInt24LittleEndian(data, 4);
                                    height = 1 + ReadUInt24LittleEndian(data, 7);
                                }
                                else if (chunk == "VP8 " && data[3] == 0x9d && data[4] == 0x01 && data[5] == 0x2a)
                                {
                                    width = (data[6] | (data[7] << 8)) & 0x3fff;
                                    height = (data[8] | (data[9] << 8)) & 0x3fff;
                                }
                                else if (chunk == "VP8L" && data[0] == 0x2f)
                                {
                                    width = 1 + data[1] + ((data[2] & 0x3f) << 8);
                                    height = 1 + (data[2] >> 6) + (data[3] << 2) + ((data[4] & 0x0f) << 10);
                                }
                                if (width > 0 && height > 0) break;
                            }
                            stream.Position = dataStart + chunkSize + (chunkSize & 1);
                        }
                    }
                }
            }
            catch { return false; }
            return width > 0 && height > 0 && width <= 1000000 && height <= 1000000;
        }

        private static int ReadUInt16BigEndian(BinaryReader reader)
        {
            return (reader.ReadByte() << 8) | reader.ReadByte();
        }

        private static int ReadInt32BigEndian(byte[] value, int offset)
        {
            return (value[offset] << 24) | (value[offset + 1] << 16) | (value[offset + 2] << 8) | value[offset + 3];
        }

        private static uint ReadUInt32LittleEndian(byte[] value, int offset)
        {
            return (uint)(value[offset] | (value[offset + 1] << 8) | (value[offset + 2] << 16) | (value[offset + 3] << 24));
        }

        private static int ReadUInt24LittleEndian(byte[] value, int offset)
        {
            return value[offset] | (value[offset + 1] << 8) | (value[offset + 2] << 16);
        }

        private static bool IsSupportedImage(string path)
        {
            string extension = Path.GetExtension(path);
            return extension.Equals(".jpg", StringComparison.OrdinalIgnoreCase)
                || extension.Equals(".jpeg", StringComparison.OrdinalIgnoreCase)
                || extension.Equals(".png", StringComparison.OrdinalIgnoreCase)
                || extension.Equals(".webp", StringComparison.OrdinalIgnoreCase);
        }

        private static bool IsSupportedDocument(string path)
        {
            string extension = Path.GetExtension(path);
            return extension.Equals(".pdf", StringComparison.OrdinalIgnoreCase)
                || extension.Equals(".epub", StringComparison.OrdinalIgnoreCase)
                || extension.Equals(".txt", StringComparison.OrdinalIgnoreCase);
        }

        private static bool IsSupportedOpenPath(string path)
        {
            return IsSupportedImage(path) || IsSupportedDocument(path);
        }

        private static List<object> ReadTextBook(string path)
        {
            string text = DecodeTextFile(File.ReadAllBytes(path)).Replace("\r\n", "\n").Replace('\r', '\n');
            Regex headingPattern = new Regex(
                @"(?m)^[ \t]*(?:第[0-9零一二三四五六七八九十百千万两〇]+[章节卷部篇回]|Chapter[ \t]+[0-9]+|序章|楔子|前言|后记)[^\n]{0,50}$",
                RegexOptions.IgnoreCase);
            MatchCollection matches = headingPattern.Matches(text);
            List<object> chapters = new List<object>();
            if (matches.Count == 0)
            {
                chapters.Add(new { title = Path.GetFileNameWithoutExtension(path), text = text });
                return chapters;
            }
            if (matches[0].Index > 0 && !string.IsNullOrWhiteSpace(text.Substring(0, matches[0].Index)))
                chapters.Add(new { title = "开始", text = text.Substring(0, matches[0].Index).Trim() });
            for (int i = 0; i < matches.Count; i++)
            {
                int start = matches[i].Index;
                int end = i + 1 < matches.Count ? matches[i + 1].Index : text.Length;
                chapters.Add(new
                {
                    title = matches[i].Value.Trim(),
                    text = text.Substring(start, end - start).Trim()
                });
            }
            return chapters;
        }

        private static string DecodeTextFile(byte[] bytes)
        {
            if (bytes.Length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf)
                return Encoding.UTF8.GetString(bytes, 3, bytes.Length - 3);
            if (bytes.Length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe)
                return Encoding.Unicode.GetString(bytes, 2, bytes.Length - 2);
            if (bytes.Length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff)
                return Encoding.BigEndianUnicode.GetString(bytes, 2, bytes.Length - 2);
            try { return new UTF8Encoding(false, true).GetString(bytes); }
            catch { return Encoding.GetEncoding(54936).GetString(bytes); }
        }

        private sealed class EpubManifestItem
        {
            public string Id;
            public string EntryPath;
            public string MediaType;
            public string Properties;
        }

        private static List<object> ReadEpubBook(string path, string token)
        {
            using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (ZipArchive archive = new ZipArchive(stream, ZipArchiveMode.Read, false))
            {
                string containerXml = ReadZipText(archive, "META-INF/container.xml");
                XDocument container = ParseEpubXml(containerXml);
                XElement rootFile = container.Descendants().FirstOrDefault(node => node.Name.LocalName == "rootfile");
                if (rootFile == null) throw new InvalidDataException("EPUB 中缺少 container.xml 根文件信息。");
                XAttribute fullPathAttribute = rootFile.Attributes().FirstOrDefault(attribute => attribute.Name.LocalName == "full-path");
                if (fullPathAttribute == null) throw new InvalidDataException("EPUB 中缺少 OPF 路径。");
                string opfPath = NormalizeArchivePath(fullPathAttribute.Value);
                string opfDirectory = GetArchiveDirectory(opfPath);
                XDocument package = ParseEpubXml(ReadZipText(archive, opfPath));

                Dictionary<string, EpubManifestItem> manifest = new Dictionary<string, EpubManifestItem>(StringComparer.OrdinalIgnoreCase);
                foreach (XElement item in package.Descendants().Where(node => node.Name.LocalName == "item"))
                {
                    string id = GetAttribute(item, "id");
                    string href = GetAttribute(item, "href");
                    if (string.IsNullOrWhiteSpace(id) || string.IsNullOrWhiteSpace(href)) continue;
                    manifest[id] = new EpubManifestItem
                    {
                        Id = id,
                        EntryPath = CombineArchivePath(opfDirectory, href),
                        MediaType = GetAttribute(item, "media-type"),
                        Properties = GetAttribute(item, "properties")
                    };
                }

                Dictionary<string, string> titles = ReadEpubTitles(archive, manifest);
                List<object> chapters = new List<object>();
                foreach (XElement itemRef in package.Descendants().Where(node => node.Name.LocalName == "itemref"))
                {
                    string idRef = GetAttribute(itemRef, "idref");
                    EpubManifestItem item;
                    if (!manifest.TryGetValue(idRef, out item) || !IsXhtmlMediaType(item.MediaType)) continue;
                    string html = ReadZipText(archive, item.EntryPath);
                    string title;
                    if (!titles.TryGetValue(item.EntryPath, out title) || string.IsNullOrWhiteSpace(title))
                        title = ExtractHtmlTitle(html, chapters.Count + 1);
                    chapters.Add(new
                    {
                        title = title,
                        url = "https://qingyue-app.example/book/" + token + "/" + EscapeArchivePath(item.EntryPath),
                        text = ExtractPlainText(html)
                    });
                }
                if (chapters.Count == 0) throw new InvalidDataException("EPUB 中没有可阅读的正文内容。");
                return chapters;
            }
        }

        private static Dictionary<string, string> ReadEpubTitles(ZipArchive archive, Dictionary<string, EpubManifestItem> manifest)
        {
            Dictionary<string, string> titles = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            EpubManifestItem navigation = manifest.Values.FirstOrDefault(item => (item.Properties ?? string.Empty).Split(' ').Contains("nav"));
            if (navigation != null)
            {
                try
                {
                    string markup = ReadZipText(archive, navigation.EntryPath);
                    XDocument nav = ParseEpubXml(Regex.Replace(markup, @"<!doctype\s+html\s*>", "", RegexOptions.IgnoreCase));
                    string navDirectory = GetArchiveDirectory(navigation.EntryPath);
                    XElement toc = nav.Descendants().FirstOrDefault(node => node.Name.LocalName == "nav"
                        && GetAttribute(node, "type").Split(' ').Contains("toc"));
                    foreach (XElement anchor in (toc ?? nav.Root).Descendants().Where(node => node.Name.LocalName == "a"))
                    {
                        string href = GetAttribute(anchor, "href");
                        string title = NormalizeWhitespace(anchor.Value);
                        string path = CombineArchivePath(navDirectory, href);
                        if (!string.IsNullOrWhiteSpace(href) && !string.IsNullOrWhiteSpace(title) && !titles.ContainsKey(path))
                            titles[path] = title;
                    }
                }
                catch { }
            }
            EpubManifestItem ncx = manifest.Values.FirstOrDefault(item => item.MediaType == "application/x-dtbncx+xml");
            if (ncx != null)
            {
                try
                {
                    XDocument document = ParseEpubXml(ReadZipText(archive, ncx.EntryPath));
                    string directory = GetArchiveDirectory(ncx.EntryPath);
                    foreach (XElement point in document.Descendants().Where(node => node.Name.LocalName == "navPoint"))
                    {
                        XElement content = point.Descendants().FirstOrDefault(node => node.Name.LocalName == "content");
                        XElement label = point.Descendants().FirstOrDefault(node => node.Name.LocalName == "text");
                        if (content == null || label == null) continue;
                        string source = GetAttribute(content, "src");
                        string path = CombineArchivePath(directory, source);
                        if (!string.IsNullOrWhiteSpace(source) && !titles.ContainsKey(path)) titles[path] = NormalizeWhitespace(label.Value);
                    }
                }
                catch { }
            }
            return titles;
        }

        private static ZipArchiveEntry FindEpubEntry(ZipArchive archive, string name)
        {
            return archive.GetEntry(name) ?? archive.Entries.FirstOrDefault(item => item.FullName.Equals(name, StringComparison.OrdinalIgnoreCase));
        }

        private static string ReadZipText(ZipArchive archive, string entryPath)
        {
            string normalized = NormalizeArchivePath(entryPath);
            ZipArchiveEntry entry = FindEpubEntry(archive, normalized);
            if (entry == null) throw new InvalidDataException("EPUB 缺少资源：" + normalized);
            using (Stream stream = entry.Open())
            using (StreamReader reader = new StreamReader(stream, Encoding.UTF8, true)) return reader.ReadToEnd();
        }

        private static XDocument ParseEpubXml(string content)
        {
            XmlReaderSettings options = new XmlReaderSettings { DtdProcessing = DtdProcessing.Ignore, XmlResolver = null };
            using (StringReader text = new StringReader(content))
            using (XmlReader reader = XmlReader.Create(text, options))
                return XDocument.Load(reader);
        }

        private static string GetAttribute(XElement element, string localName)
        {
            XAttribute attribute = element.Attributes().FirstOrDefault(item => item.Name.LocalName == localName);
            return attribute == null ? string.Empty : attribute.Value;
        }

        private static bool IsXhtmlMediaType(string mediaType)
        {
            return mediaType == "application/xhtml+xml" || mediaType == "text/html";
        }

        private static string GetArchiveDirectory(string path)
        {
            int slash = path.LastIndexOf('/');
            return slash < 0 ? string.Empty : path.Substring(0, slash + 1);
        }

        private static string CombineArchivePath(string directory, string relative)
        {
            string cleanRelative = Uri.UnescapeDataString((relative ?? string.Empty).Split('#')[0].Split('?')[0]).Replace('\\', '/');
            return NormalizeArchivePath(directory + cleanRelative);
        }

        private static string NormalizeArchivePath(string path)
        {
            Stack<string> parts = new Stack<string>();
            foreach (string part in (path ?? string.Empty).Replace('\\', '/').Split('/'))
            {
                if (string.IsNullOrWhiteSpace(part) || part == ".") continue;
                if (part == "..") { if (parts.Count > 0) parts.Pop(); }
                else parts.Push(part);
            }
            return string.Join("/", parts.Reverse().ToArray());
        }

        private static string EscapeArchivePath(string path)
        {
            return string.Join("/", NormalizeArchivePath(path).Split('/').Select(Uri.EscapeDataString).ToArray());
        }

        private static string ExtractHtmlTitle(string html, int index)
        {
            Match match = Regex.Match(html, @"<(?:h1|h2|title)[^>]*>(.*?)</(?:h1|h2|title)>", RegexOptions.IgnoreCase | RegexOptions.Singleline);
            string title = match.Success ? ExtractPlainText(match.Groups[1].Value) : string.Empty;
            return string.IsNullOrWhiteSpace(title) ? "第 " + index + " 章" : title;
        }

        private static string ExtractPlainText(string html)
        {
            string value = Regex.Replace(html ?? string.Empty, @"<(head|script|style|svg)\b[^>]*>.*?</\1>", " ", RegexOptions.IgnoreCase | RegexOptions.Singleline);
            value = Regex.Replace(value, @"</?(?:p|br|div|li|td|th|h[1-6]|section|blockquote)\b[^>]*>", " ", RegexOptions.IgnoreCase);
            value = Regex.Replace(value, @"<[^>]+>", string.Empty);
            return NormalizeWhitespace(WebUtility.HtmlDecode(value));
        }

        private static string NormalizeWhitespace(string value)
        {
            return Regex.Replace(value ?? string.Empty, @"\s+", " ").Trim();
        }

        private static string GetFolderDisplayName(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return string.Empty;
            string trimmed = path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string name = Path.GetFileName(trimmed);
            return string.IsNullOrWhiteSpace(name) ? trimmed : name;
        }

        private Rectangle NormalWindowBounds()
        {
            if (isFullscreen) return savedWindowBounds;
            return WindowState == FormWindowState.Normal ? Bounds : RestoreBounds;
        }

        private void SetFullscreen(bool enabled)
        {
            if (isFullscreen == enabled) return;
            if (enabled)
            {
                Screen screen = Screen.FromControl(this);
                savedBorderStyle = FormBorderStyle;
                savedWindowState = WindowState;
                savedWindowBounds = NormalWindowBounds();
                savedWindowScreen = Screen.FromRectangle(savedWindowBounds).DeviceName;
                savedTopMost = TopMost;
                isFullscreen = true;
                WindowState = FormWindowState.Normal;
                FormBorderStyle = FormBorderStyle.None;
                Bounds = screen.Bounds;
                TopMost = true;
            }
            else
            {
                WindowState = FormWindowState.Normal;
                FormBorderStyle = savedBorderStyle;
                Bounds = KeepWindowReachable(savedWindowBounds, savedWindowScreen);
                if (savedWindowState == FormWindowState.Maximized) WindowState = FormWindowState.Maximized;
                TopMost = savedTopMost;
                isFullscreen = false;
            }
            Send(new { type = "fullscreenChanged", value = isFullscreen });
        }

        private static Rectangle KeepWindowReachable(Rectangle bounds, string previousScreen = null)
        {
            // RestoreBounds and Screen.WorkingArea use screen coordinates in the same DPI context.
            Screen[] screens = Screen.AllScreens;
            if (previousScreen == null || screens.Any(screen => screen.DeviceName == previousScreen))
            {
                Rectangle title = new Rectangle(bounds.X, bounds.Y, bounds.Width, SystemInformation.CaptionHeight);
                int requiredWidth = Math.Min(bounds.Width, 3 * SystemInformation.CaptionButtonSize.Width);
                foreach (Screen screen in screens)
                {
                    Rectangle visible = Rectangle.Intersect(title, screen.WorkingArea);
                    if (visible.Width >= requiredWidth && visible.Height == title.Height) return bounds;
                }
            }
            Rectangle work = Screen.FromRectangle(bounds).WorkingArea;
            int width = Math.Min(bounds.Width, work.Width);
            int height = Math.Min(bounds.Height, work.Height);
            return new Rectangle(
                Math.Max(work.Left, Math.Min(bounds.Left, work.Right - width)),
                Math.Max(work.Top, Math.Min(bounds.Top, work.Bottom - height)),
                width, height);
        }

        private void ViewerFormKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyData == Keys.F11)
            {
                SetFullscreen(!isFullscreen);
                e.SuppressKeyPress = true;
            }
            else if (e.KeyCode == Keys.Escape && isFullscreen)
            {
                Send(new { type = "escapePressed" });
                e.SuppressKeyPress = true;
            }
        }

        private void SaveSettingsFromMessage(Dictionary<string, object> message)
        {
            Dictionary<string, object> incoming = GetMap(message, "settings");
            if (incoming == null) return;
            UpdateSettings(values =>
            {
                object value;
                foreach (string key in new[] { "mode", "sortBy", "ascending" })
                    if (incoming.TryGetValue(key, out value)) values[key] = value;
                if (!string.IsNullOrWhiteSpace(selectedFolder))
                {
                    values["lastFolder"] = selectedFolder;
                    if (incoming.TryGetValue("scrollY", out value)) values["scrollY"] = value;
                    if (incoming.TryGetValue("currentName", out value)) values["currentName"] = value;
                }
            });
        }

        private Dictionary<string, object> LoadSettings()
        {
            try { return ReadSettings(); }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.WriteLine(ex.Message);
                return new Dictionary<string, object>();
            }
        }

        private Dictionary<string, object> ReadSettings()
        {
            try
            {
                using (FileStream stream = new FileStream(settingsPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (StreamReader reader = new StreamReader(stream, Encoding.UTF8, true))
                {
                    Dictionary<string, object> values = json.Deserialize<Dictionary<string, object>>(reader.ReadToEnd());
                    if (values == null) throw new InvalidDataException("配置文件没有有效的配置对象。");
                    return values;
                }
            }
            catch (FileNotFoundException) { return new Dictionary<string, object>(); }
            catch (DirectoryNotFoundException) { return new Dictionary<string, object>(); }
        }

        private void UpdateSettings(Action<Dictionary<string, object>> update)
        {
            try
            {
                using (Mutex mutex = new Mutex(false, settingsMutexName))
                {
                    bool acquired;
                    try { acquired = mutex.WaitOne(2000); }
                    catch (AbandonedMutexException) { acquired = true; }
                    if (!acquired) throw new TimeoutException("另一个窗口正在保存配置。");
                    try
                    {
                        // A different process may have committed new records since this window opened.
                        Dictionary<string, object> latest = ReadSettings();
                        update(latest);
                        WriteSettingsAtomically(latest);
                        settings = latest;
                    }
                    finally { mutex.ReleaseMutex(); }
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.WriteLine(ex.Message);
                if (!flushingOnClose) Send(new { type = "error", message = "无法保存配置：" + ex.Message });
            }
        }

        private void WriteSettingsAtomically(Dictionary<string, object> values)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(settingsPath));
            string temporaryPath = settingsPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                byte[] contents = new UTF8Encoding(false).GetBytes(json.Serialize(values));
                using (FileStream stream = new FileStream(temporaryPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    stream.Write(contents, 0, contents.Length);
                    stream.Flush(true);
                }
                if (File.Exists(settingsPath)) File.Replace(temporaryPath, settingsPath, null);
                else File.Move(temporaryPath, settingsPath);
            }
            finally
            {
                if (File.Exists(temporaryPath)) File.Delete(temporaryPath);
            }
        }

        private async void OnViewerClosing(object sender, FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing && activeDocumentPath != null && !progressFlushedOnClose)
            {
                e.Cancel = true;
                if (flushingOnClose) return;
                flushingOnClose = true;
                await Task.Yield();
                await FlushDocumentProgressAsync();
                progressFlushedOnClose = true;
                if (!IsDisposed) Close();
                return;
            }
            Rectangle normalBounds = NormalWindowBounds();
            UpdateSettings(values =>
            {
                ClearFolderSession(values);
                if (normalBounds.Width > 0 && normalBounds.Height > 0)
                {
                    values["windowWidth"] = normalBounds.Width;
                    values["windowHeight"] = normalBounds.Height;
                    values["windowX"] = normalBounds.Left;
                    values["windowY"] = normalBounds.Top;
                }
            });
        }

        private void RestoreWindowSettings()
        {
            int width = GetSettingInt("windowWidth", Width);
            int height = GetSettingInt("windowHeight", Height);
            int x = GetSettingInt("windowX", Left);
            int y = GetSettingInt("windowY", Top);
            Rectangle desired = new Rectangle(x, y, Math.Max(MinimumSize.Width, width), Math.Max(MinimumSize.Height, height));
            StartPosition = FormStartPosition.Manual;
            Bounds = KeepWindowReachable(desired);
        }

        private void Send(object payload)
        {
            if (browser.CoreWebView2 == null) return;
            string script = "window.appReceive(" + json.Serialize(payload) + ");";
            browser.ExecuteScriptAsync(script);
        }

        private static long ToUnixMilliseconds(DateTime utc)
        {
            return (long)(utc - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalMilliseconds;
        }

        private static string GetString(Dictionary<string, object> source, string key)
        {
            object value;
            return source.TryGetValue(key, out value) && value != null ? Convert.ToString(value) : string.Empty;
        }

        private string GetSettingString(string key)
        {
            object value;
            return settings.TryGetValue(key, out value) && value != null ? Convert.ToString(value) : string.Empty;
        }

        private int GetSettingInt(string key, int fallback)
        {
            object value;
            int parsed;
            return settings.TryGetValue(key, out value) && value != null && int.TryParse(Convert.ToString(value), out parsed)
                ? parsed
                : fallback;
        }

        private static int GetInt(Dictionary<string, object> source, string key, int fallback)
        {
            object value;
            int parsed;
            return source.TryGetValue(key, out value) && value != null && int.TryParse(Convert.ToString(value), out parsed)
                ? parsed
                : fallback;
        }
    }
}
