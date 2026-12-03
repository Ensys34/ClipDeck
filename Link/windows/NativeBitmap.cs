using System;
using System.IO;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Windows.Forms;
namespace ClipDeck.Link {
 public static class NativeBitmap {
  [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr memory);
  [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr memory);
  [DllImport("ole32.dll")] static extern void ReleaseStgMedium(ref STGMEDIUM medium);
  public static void Check(DataObject clipboard, int width, int height) {
    var native = (System.Runtime.InteropServices.ComTypes.IDataObject)clipboard;
    var format = new FORMATETC { cfFormat=8, dwAspect=DVASPECT.DVASPECT_CONTENT, lindex=-1, tymed=TYMED.TYMED_HGLOBAL };
    if (native.QueryGetData(ref format)!=0) throw new Exception("CF_DIB unavailable");
    STGMEDIUM medium;
    native.GetData(ref format, out medium);
    try {
      IntPtr ptr=GlobalLock(medium.unionmember);
      if (ptr==IntPtr.Zero) throw new Exception("Cannot read CF_DIB");
      try {
        if (Marshal.ReadInt32(ptr)!=40 || Marshal.ReadInt32(ptr,4)!=width ||
            Marshal.ReadInt32(ptr,8)!=height || Marshal.ReadInt16(ptr,14)!=24)
          throw new Exception("Invalid CF_DIB header");
        if (Marshal.ReadByte(ptr, 40)!=255 || Marshal.ReadByte(ptr, 41)!=0 || Marshal.ReadByte(ptr, 42)!=0)
          throw new Exception("Expected blue first pixel in CF_DIB");
      } finally { GlobalUnlock(medium.unionmember); }
    } finally { ReleaseStgMedium(ref medium); }
    Console.WriteLine("PASS native Windows CF_DIB (OLE): dimensions and blue pixel");
  }
  [STAThread] public static void Main() {
    using(var image = new Bitmap(13,9)) {
      image.SetPixel(0,8,Color.Blue);
      Check(ClipboardPacket.FromImage(image).AsDataObject(),13,9);
    }
    Console.WriteLine(Smoke.Run());
  }
 }
}
