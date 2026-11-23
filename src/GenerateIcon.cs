using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;

internal static class GenerateIcon
{
    private static int Main(string[] args)
    {
        if (args.Length != 1) return 1;
        using (Bitmap bitmap = new Bitmap(256, 256, PixelFormat.Format32bppArgb))
        using (Graphics graphics = Graphics.FromImage(bitmap))
        {
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            graphics.Clear(Color.Transparent);

            using (GraphicsPath tile = RoundedRectangle(new RectangleF(8, 8, 240, 240), 50))
            using (LinearGradientBrush blue = new LinearGradientBrush(
                new PointF(20, 18), new PointF(236, 240),
                Color.FromArgb(118, 164, 255), Color.FromArgb(36, 91, 220)))
            {
                graphics.FillPath(blue, tile);
            }

            using (SolidBrush sun = new SolidBrush(Color.FromArgb(255, 218, 94)))
                graphics.FillEllipse(sun, 168, 56, 38, 38);

            using (GraphicsPath mountain = new GraphicsPath())
            using (SolidBrush white = new SolidBrush(Color.White))
            {
                mountain.AddPolygon(new[]
                {
                    new PointF(42, 194), new PointF(97, 105), new PointF(133, 158),
                    new PointF(157, 126), new PointF(218, 194)
                });
                graphics.FillPath(white, mountain);
            }

            using (MemoryStream png = new MemoryStream())
            {
                bitmap.Save(png, ImageFormat.Png);
                byte[] image = png.ToArray();
                using (FileStream file = new FileStream(args[0], FileMode.Create, FileAccess.Write))
                using (BinaryWriter writer = new BinaryWriter(file))
                {
                    writer.Write((ushort)0);
                    writer.Write((ushort)1);
                    writer.Write((ushort)1);
                    writer.Write((byte)0);
                    writer.Write((byte)0);
                    writer.Write((byte)0);
                    writer.Write((byte)0);
                    writer.Write((ushort)1);
                    writer.Write((ushort)32);
                    writer.Write(image.Length);
                    writer.Write(22);
                    writer.Write(image);
                }
            }
        }
        return 0;
    }

    private static GraphicsPath RoundedRectangle(RectangleF bounds, float radius)
    {
        float diameter = radius * 2;
        GraphicsPath path = new GraphicsPath();
        path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
        path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
        path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }
}
