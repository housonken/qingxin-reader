using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;

internal static class GenerateReaderFixtures
{
    private static void Main(string[] args)
    {
        string root = args[0];
        string reader = Path.Combine(root, "reader");
        string images = Path.Combine(root, "日本語测试");
        Directory.CreateDirectory(reader);
        Directory.CreateDirectory(images);
        WritePdf(Path.Combine(reader, "轻阅测试文档.pdf"));
        WriteEpub(Path.Combine(reader, "轻阅测试电子书.epub"));
        WriteEpub(Path.Combine(reader, "多页章节.epub"), true);
        WriteImage(Path.Combine(images, "测试 图片 #1.jpg"), 640, 820, Color.SteelBlue, ImageFormat.Jpeg);
        WriteImage(Path.Combine(images, "图标 (PNG).png"), 144, 200, Color.DarkSlateGray, ImageFormat.Png);

        // Original 320x460 WebP of a blue rectangle, pale panel and orange circle.
        const string webp = "UklGRlgBAABXRUJQVlA4TEsBAAAvP8FyABcgEEj8TZKZYyWBbLL75S+QiJAgOcYf/wf7/MefFIAc227dBligBPSDErAAmkybsk0gjwP574j+T8Dfz//fhBL0z39fEGVm7sTzomzD86pswvJG3kPcolvwvFl2kIsb8BXBy2U4W2O0WFO0LATzCsGKCsXKUiivEaSoUaQsBrIqxvEqwYkqxclyGKvjKXidoESdomTjEKyDMbxDZhAdipGtI7AenoD3yASiR89INg/Auvh8eJfcP6JLHz/Z/v4muvTx411y/7AuPh/URQOIHj0j3iMTsB6eAPXQCKJDMbxDZmAdjEEdNISoUxSvExSr4ylQHcFEleJ4leBYFeNQFQFFjSJ5jSBRDUFFhWJ5hWBRBYHFmqLZGqPRGsH5iuDRCm3Ab5MdUNyitAW7hfdAfk1oE+SXhLZBdKDW/9f/89+XaD//f+0JAA==";
        File.WriteAllBytes(Path.Combine(images, "日本語 画像 100%.webp"), Convert.FromBase64String(webp));
    }

    private static void WriteImage(string path, int width, int height, Color background, ImageFormat format)
    {
        using (Bitmap bitmap = new Bitmap(width, height))
        using (Graphics graphics = Graphics.FromImage(bitmap))
        {
            graphics.Clear(background);
            graphics.FillRectangle(Brushes.AliceBlue, width / 8, height / 8, width * 3 / 4, height * 3 / 4);
            graphics.FillEllipse(Brushes.Coral, width / 4, height / 4, width / 2, width / 2);
            bitmap.Save(path, format);
        }
    }

    private static void WritePdf(string path)
    {
        List<string> objects = new List<string>();
        objects.Add("<< /Type /Catalog /Pages 2 0 R >>");
        objects.Add("<< /Type /Pages /Count 3 /Kids [3 0 R 5 0 R 7 0 R] >>");
        for (int page = 1; page <= 3; page++)
        {
            int contentObject = page * 2 + 2;
            objects.Add("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> /Contents " + contentObject + " 0 R >>");
            string content = "BT /F1 24 Tf 72 720 Td (Page " + page + " - QingYue PDF test) Tj ET";
            objects.Add("<< /Length " + Encoding.ASCII.GetByteCount(content) + " >>\nstream\n" + content + "\nendstream");
        }
        objects.Add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>");

        using (MemoryStream stream = new MemoryStream())
        using (StreamWriter writer = new StreamWriter(stream, Encoding.ASCII, 1024, true))
        {
            writer.NewLine = "\n";
            writer.Write("%PDF-1.4\n");
            writer.Flush();
            List<long> offsets = new List<long> { 0 };
            for (int i = 0; i < objects.Count; i++)
            {
                offsets.Add(stream.Position);
                writer.Write((i + 1) + " 0 obj\n" + objects[i] + "\nendobj\n");
                writer.Flush();
            }
            long xref = stream.Position;
            writer.Write("xref\n0 " + (objects.Count + 1) + "\n0000000000 65535 f \n");
            foreach (long offset in offsets.Skip(1)) writer.Write(offset.ToString("0000000000") + " 00000 n \n");
            writer.Write("trailer\n<< /Size " + (objects.Count + 1) + " /Root 1 0 R >>\nstartxref\n" + xref + "\n%%EOF\n");
            writer.Flush();
            File.WriteAllBytes(path, stream.ToArray());
        }
    }

    private static void WriteEpub(string path, bool multiPage = false)
    {
        if (File.Exists(path)) File.Delete(path);
        using (FileStream stream = File.Create(path))
        using (ZipArchive archive = new ZipArchive(stream, ZipArchiveMode.Create))
        {
            Add(archive, "mimetype", "application/epub+zip", CompressionLevel.NoCompression);
            Add(archive, "META-INF/container.xml", "<?xml version=\"1.0\"?><container xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\" version=\"1.0\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>");
            Add(archive, "OEBPS/content.opf", "<?xml version=\"1.0\" encoding=\"utf-8\"?><package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"id\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"id\">qingyue-test</dc:identifier><dc:title>轻阅测试电子书</dc:title><dc:language>zh-CN</dc:language></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"c1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"c2\" href=\"ch2.xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"css\" href=\"style.css\" media-type=\"text/css\"/></manifest><spine><itemref idref=\"c1\"/><itemref idref=\"c2\"/></spine></package>");
            Add(archive, "OEBPS/nav.xhtml", "<!doctype html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>目录</title></head><body><nav><ol><li><a href=\"ch1.xhtml\">第一章 开始</a></li><li><a href=\"ch2.xhtml\">第二章 继续</a></li></ol></nav></body></html>");
            Add(archive, "OEBPS/style.css", "body{font-family:sans-serif} h1{color:#284b8f} #mixed em{font-family:Arial!important}");
            if (multiPage)
            {
                for (int chapter = 1; chapter <= 2; chapter++)
                {
                    StringBuilder html = new StringBuilder(chapter == 1 ? "<!doctype html>" : "<?xml version=\"1.0\" encoding=\"UTF-8\"?>");
                    html.Append("<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>章节</title><link rel=\"stylesheet\" href=\"style.css\"/></head><body>");
                    html.Append("<h1>第" + chapter + "章</h1>");
                    html.Append("<div id=\"mixed\"><span style=\"font-family:sans-serif!important\">中英文混排</span> <em>Reading 2026</em></div>");
                    for (int i = 1; i <= 72; i++)
                        html.Append("<p id=\"line" + i + "\">段落 " + chapter + "－<span>" + i + "</span>。窗外的阳光落在书页上，风吹动树梢，远处的钟声传来。</p>");
                    html.Append("<a href=\"ch1.xhtml#line30\">返回第一章</a></body></html>");
                    Add(archive, "OEBPS/ch" + chapter + ".xhtml", html.ToString());
                }
                return;
            }
            Add(archive, "OEBPS/ch1.xhtml", "<!doctype html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>第一章 开始</title><link rel=\"stylesheet\" href=\"style.css\"/></head><body><h1>第一章 开始</h1><p>这是轻阅 EPUB 阅读测试。关键词：星海。</p><p>用于验证上下滚动、左右翻页、目录和全文搜索。</p></body></html>");
            Add(archive, "OEBPS/ch2.xhtml", "<!doctype html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>第二章 继续</title><link rel=\"stylesheet\" href=\"style.css\"/></head><body><h1>第二章 继续</h1><p>第二章正文内容。关键词：月光。</p><p>阅读进度应当能够保存。</p></body></html>");
        }
    }

    private static void Add(ZipArchive archive, string name, string text, CompressionLevel level = CompressionLevel.Optimal)
    {
        ZipArchiveEntry entry = archive.CreateEntry(name, level);
        using (Stream stream = entry.Open())
        using (StreamWriter writer = new StreamWriter(stream, new UTF8Encoding(false))) writer.Write(text);
    }
}
