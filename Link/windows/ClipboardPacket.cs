using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Text;
using System.Windows.Forms;

namespace ClipDeck.Link {
    public sealed class ClipboardPacket {
        public const int MaxText = 1048576, MaxPng = 16777216;
        public const int MaxDimension = 8192, MaxPixels = 16777216;
        public const string ImportedMarker = "app.clipdeck.link.received";
        private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
        private readonly byte kind;
        private readonly byte[] content;

        private ClipboardPacket(byte kind, byte[] bytes) {
            if (kind != 1 && kind != 2 || bytes == null || bytes.Length == 0 ||
                bytes.Length > (kind == 1 ? MaxText : MaxPng)) throw new InvalidDataException("Invalid clipboard bounds");
            if (kind == 1 && Utf8.GetString(bytes).IndexOf((char)0) != -1) throw new InvalidDataException("NUL in clipboard text");
            if (kind == 2) { using (ReadPng(bytes)) {} }
            this.kind = kind;
            this.content = (byte[])bytes.Clone();
        }

        public static ClipboardPacket FromText(string text) { return new ClipboardPacket(1, Utf8.GetBytes(text)); }

        public static ClipboardPacket FromImage(Image image) {
            ValidSize((uint)image.Width, (uint)image.Height);
            using (var buffer = new MemoryStream()) {
                image.Save(buffer, ImageFormat.Png);
                return new ClipboardPacket(2, buffer.ToArray());
            }
        }

        private static uint U32(byte[] read, int offset) {
            return ((uint)read[offset] << 24) | ((uint)read[offset + 1] << 16) | ((uint)read[offset + 2] << 8) | read[offset + 3];
        }

        private static void ValidSize(uint w, uint h) {
            if (w == 0 || h == 0 || w > MaxDimension || h > MaxDimension || (ulong)w * h > MaxPixels)
                throw new InvalidDataException("Image dimensions exceed limits");
        }

        private static Bitmap ReadPng(byte[] bytes) {
            byte[] header = { 137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82 };
            if (bytes.Length < 33) throw new InvalidDataException("Truncated PNG");
            for (int i = 0; i < header.Length; i++)
                if (header[i] != bytes[i]) throw new InvalidDataException("Only PNG is supported");
            ValidSize(U32(bytes, 16), U32(bytes, 20));
            using (var stream = new MemoryStream(bytes, false))
            using (var original = Image.FromStream(stream, false, true)) {
                if (original.RawFormat.Guid != ImageFormat.Png.Guid) throw new InvalidDataException("Not a PNG");
                return new Bitmap(original);
            }
        }

        public byte[] Encode() {
            byte[] frame = new byte[10 + content.Length];
            frame[0] = 67; frame[1] = 68; frame[2] = 76; frame[3] = 75; frame[4] = 1; frame[5] = kind;
            for (int i = 0; i < 4; i++) frame[6 + i] = (byte)(content.Length >> (24 - 8 * i));
            Buffer.BlockCopy(content, 0, frame, 10, content.Length);
            return frame;
        }

        public static ClipboardPacket Decode(byte[] frame) {
            if (frame == null || frame.Length < 11 || frame.Length > MaxPng + 10 ||
                frame[0] != 67 || frame[1] != 68 || frame[2] != 76 || frame[3] != 75 || frame[4] != 1 ||
                U32(frame, 6) != frame.Length - 10) throw new InvalidDataException("Invalid ClipDeck header");
            byte[] bytes = new byte[frame.Length - 10];
            Buffer.BlockCopy(frame, 10, bytes, 0, bytes.Length);
            return new ClipboardPacket(frame[5], bytes);
        }

        // Adapters accept data objects so smoke tests never read or write the real clipboard.
        public static ClipboardPacket Read(IDataObject data) {
            if (data == null || data.GetDataPresent(ImportedMarker, false) ||
                data.GetDataPresent(DataFormats.FileDrop, false)) return null;
            foreach (string marker in new[] {"ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"}) {
                if (data.GetDataPresent(marker, false)) return null;
            }
            if (data.GetDataPresent("PNG", false)) {
                object raw = data.GetData("PNG", false);
                var stream = raw as MemoryStream;
                var bytes = raw as byte[];
                if (bytes == null && stream != null && stream.Length <= MaxPng) bytes = stream.ToArray();
                if (bytes != null) return new ClipboardPacket(2, bytes);
            }
            var image = data.GetData(DataFormats.Bitmap, false) as Image;
            if (image != null) return FromImage(image);
            var text = data.GetData(DataFormats.UnicodeText, false) as string;
            return String.IsNullOrEmpty(text) ? null : FromText(text);
        }

        public DataObject AsDataObject() {
            var result = new DataObject();
            result.SetData(ImportedMarker, false, "1");
            if (kind == 1) result.SetText(Utf8.GetString(content), TextDataFormat.UnicodeText);
            else {
                result.SetData("PNG", false, new MemoryStream(content, false));
                var bitmap = ReadPng(content);
                try {
                    // Native applications can request CF_DIB even when they do not recognize PNG.
                    using (var opaque = new Bitmap(bitmap.Width, bitmap.Height, PixelFormat.Format24bppRgb))
                    using (var bmp = new MemoryStream()) {
                        using (var g = Graphics.FromImage(opaque)) {
                            g.Clear(Color.White);
                            g.DrawImageUnscaled(bitmap, 0, 0);
                        }
                        opaque.Save(bmp, ImageFormat.Bmp);
                        byte[] bytes = bmp.ToArray();
                        result.SetData(DataFormats.Dib, false, new MemoryStream(bytes, 14, bytes.Length - 14, false));
                    }
                    result.SetImage(bitmap);
                } catch { bitmap.Dispose(); throw; }
            }
            return result;
        }
    }

    public static class Smoke {
        public static string Run() {
            var sample = ClipboardPacket.FromText("hello");
            if (BitConverter.ToString(sample.Encode()) != "43-44-4C-4B-01-01-00-00-00-05-68-65-6C-6C-6F") throw new Exception("Wire vector");
            const string original = "Привет Windows 🙂\nMac";
            var data = new DataObject();
            data.SetText(original, TextDataFormat.UnicodeText);
            var received = ClipboardPacket.Decode(ClipboardPacket.Read(data).Encode()).AsDataObject();
            if (received.GetText(TextDataFormat.UnicodeText) != original || ClipboardPacket.Read(received) != null)
                throw new Exception("Text or loop guard");
            data.SetData("ExcludeClipboardContentFromMonitorProcessing", false, "1");
            if (ClipboardPacket.Read(data) != null) throw new Exception("Private marker");
            using (var originalImage = new Bitmap(12, 9)) {
                originalImage.SetPixel(4, 4, Color.Blue);
                var png = ClipboardPacket.FromImage(originalImage);
                var restored = ClipboardPacket.Decode(png.Encode()).AsDataObject();
                using (var image = (Bitmap)restored.GetImage()) {
                    if (image.Width != 12 || image.Height != 9 || image.GetPixel(4, 4).ToArgb() != Color.Blue.ToArgb())
                        throw new Exception("PNG dimensions or pixel changed");
                }
            }
            var malformed = sample.Encode();
            malformed[9] = 50;
            try { ClipboardPacket.Decode(malformed); throw new Exception("Truncated frame accepted"); }
            catch (InvalidDataException) {}
            return "PASS: Windows UTF-8, PNG, stable wire vector, private markers, loop guard and malformed frame";
        }
    }
}
