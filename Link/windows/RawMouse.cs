using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Drawing;
namespace ClipDeck.Link {
 public sealed class RawMouse : NativeWindow, IDisposable {
  [StructLayout(LayoutKind.Sequential)] struct Registration {
   public ushort UsagePage,Usage; public uint Flags; public IntPtr Target;
  }
  [DllImport("user32.dll",SetLastError=true)] static extern bool RegisterRawInputDevices(ref Registration device,uint count,uint size);
  [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr raw,uint command,IntPtr data,ref uint size,uint header);
  public struct Report { public int X,Y; public ushort Mode,Buttons; public short Wheel; }
  public static bool Decode(IntPtr bytes,uint len,out Report report) {
   report=new Report();
   int h=IntPtr.Size==8?24:16;
   if(len<h+24||Marshal.ReadInt32(bytes)!=0)return false;
   report.Mode=(ushort)Marshal.ReadInt16(bytes,h);
   report.Buttons=(ushort)Marshal.ReadInt16(bytes,h+4);
   report.Wheel=Marshal.ReadInt16(bytes,h+6);
   report.X=Marshal.ReadInt32(bytes,h+12);
   report.Y=Marshal.ReadInt32(bytes,h+16);
   return true;
  }
  const int Capacity=64;
  IntPtr buffer;
  bool registered;
  readonly Action<Report> next;
  public RawMouse(Action<Report> receive) {
   next=receive;
   try {
    CreateHandle(new CreateParams { Caption="ClipDeck Link input", Parent=new IntPtr(-3) });
    buffer=Marshal.AllocHGlobal(Capacity);
    var device=new Registration{UsagePage=1,Usage=2,Flags=0x100,Target=Handle};
    if(!RegisterRawInputDevices(ref device,1,(uint)Marshal.SizeOf(typeof(Registration))))
      throw new Win32Exception(Marshal.GetLastWin32Error());
    registered=true;
   } catch {Dispose();throw;}
  }
  protected override void WndProc(ref Message m) {
   if(m.Msg==0xff && registered) {
    uint size=Capacity;
    uint got=GetRawInputData(m.LParam,0x10000003,buffer,ref size,(uint)(IntPtr.Size==8?24:16));
    Report report;
    if(got<=Capacity && Decode(buffer,got,out report))next(report);
   }
   base.WndProc(ref m);
  }
  public void Dispose() {
   if(registered) {
    registered=false;
    var device=new Registration{UsagePage=1,Usage=2,Flags=1};
    RegisterRawInputDevices(ref device,1,(uint)Marshal.SizeOf(typeof(Registration)));
   }
   if(Handle!=IntPtr.Zero)DestroyHandle();
   if(buffer!=IntPtr.Zero){Marshal.FreeHGlobal(buffer);buffer=IntPtr.Zero;}
  }
 }
}
