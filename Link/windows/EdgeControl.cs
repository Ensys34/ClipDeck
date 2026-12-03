using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace ClipDeck.Link {
 public enum MacSide { Right, Left, Above, Below }

 public sealed class EdgeLayout {
  public readonly Rectangle Windows;
  public readonly MacSide Side;
  readonly Rectangle[] neighbors;
  public EdgeLayout(Rectangle monitor, MacSide side, Rectangle[] other) {
   Windows=monitor; Side=side; neighbors=other;
  }
  public bool AtEdge(Point p) {
   if(!Windows.Contains(p))return false;
   int edge = Side==MacSide.Right ? Windows.Right-1-p.X : Side==MacSide.Left ? p.X-Windows.Left :
              Side==MacSide.Above ? p.Y-Windows.Top : Windows.Bottom-1-p.Y;
   if(edge>1)return false;
   if(Side==MacSide.Left||Side==MacSide.Right) {
    if(p.Y<Windows.Top+12||p.Y>=Windows.Bottom-5)return false;
    p.X=Side==MacSide.Left?Windows.Left-1:Windows.Right;
   } else {
    if(p.X<Windows.Left+12||p.X>=Windows.Right-5)return false;
    p.Y=Side==MacSide.Above?Windows.Top-1:Windows.Bottom;
   }
   foreach(var b in neighbors) if(b.Contains(p))return false;
   return true;
  }
  public double Width { get {return Math.Max(1,Windows.Width-1);} }
  public double Height { get {return Math.Max(1,Windows.Height-1);} }
  public void Enter(Point p, out double x, out double y) {
   x=Limit((p.X-Windows.Left)/Width); y=Limit((p.Y-Windows.Top)/Height);
   if(Side==MacSide.Right)x=0.005;
   if(Side==MacSide.Left)x=0.995;
   if(Side==MacSide.Below)y=0.005;
   if(Side==MacSide.Above)y=0.995;
  }
  public bool Returning(double x,double y) {
   switch(Side) {
    case MacSide.Right:return x*Width < -10;
    case MacSide.Left:return (x-1)*Width > 10;
    case MacSide.Below:return y*Height < -10;
    default:return (y-1)*Height > 10;
   }
  }
  public Point Return(double x,double y) {
   int px=Windows.Left+(int)(Limit(x)*Width), py=Windows.Top+(int)(Limit(y)*Height);
   if(Side==MacSide.Right)px=Windows.Right-5;
   if(Side==MacSide.Left)px=Windows.Left+4;
   if(Side==MacSide.Below)py=Windows.Bottom-5;
   if(Side==MacSide.Above)py=Windows.Top+4;
   return new Point(px,py);
  }
  public static double Limit(double n){return Math.Max(0,Math.Min(1,n));}
 }

 public sealed class EdgeControl : IDisposable {
  delegate IntPtr Hook(int code,IntPtr message,IntPtr data);
  [StructLayout(LayoutKind.Sequential)] struct Mouse { public Point Point; public uint Data, Flags, Time; public UIntPtr Extra; }
  [StructLayout(LayoutKind.Sequential)] struct Key { public uint Vk, Scan, Flags, Time; public UIntPtr Extra; }
  [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetWindowsHookEx(int type,Hook action,IntPtr module,uint thread);
  [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr handle);
  [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr handle,int code,IntPtr message,IntPtr data);
  [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
  [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
  [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);

  readonly Hook mouseDelegate,keyDelegate;
  readonly Timer tick=new Timer();
  readonly WireClient wire;
  readonly EdgeLayout layout;
  readonly Action<string> status;
  readonly Action stopped;
  readonly Stopwatch time=Stopwatch.StartNew();
  IntPtr mouseHook,keyHook;
  long edgeSince=-1, requested=-1, ack=-1, ping=0, cooldown=0, lastClick=-10000;
  int lastButton=-1, clicks=1;
  double x,y;
  Point clickPoint;
  Point? absolute;
  RawMouse raw;
  readonly HashSet<int> held=new HashSet<int>();
  bool remote, needMove, needReturn, emergency, disposed;
  public EdgeControl(WireClient wire,EdgeLayout layout,Action<string> status,Action stopped) {
   this.wire=wire; this.layout=layout; this.status=status; this.stopped=stopped;
   mouseDelegate=OnMouse; keyDelegate=OnKey;
   tick.Interval=15; tick.Tick+=(s,e)=>Step();
   wire.ReadControlResponse();
   tick.Start();
  }
  bool Send(byte op,int a=0,int b=0) {
   if(wire.SendControl(op,a,b))return true;
   emergency=true;return false;
  }
  void Step() {
   if(disposed)return;
   long now=time.ElapsedMilliseconds;
   int response=wire.ReadControlResponse();
   if(!wire.Connected||emergency) {
    Dispose();stopped();status("Переход остановлен. Переподключись, чтобы включить его снова.");return;
   }
   if(response==8 && (requested>=0||remote)) {
    Back(); status("На втором компьютере разреши управление мышью и клавиатурой.");return;
   }
   if(remote) {
    if(response==7)ack=now;
    if(needReturn || now-ack>1450) { Back();status("Управление вернулось на этот экран.");return; }
    if(now>=ping) {ping=now+400;if(!Send(1))return;}
    if(needMove) Move();
    return;
   }
   Point p;
   if(!GetCursorPos(out p))return;
   bool atEdge=layout.AtEdge(p)&&NoDragOrModifier();
   if(requested>=0) {
    if(!atEdge||now-requested>1500) {Back();return;}
    if(response==7) {
     try{Enter(p,now);}
     catch(Win32Exception){Dispose();stopped();status("Не удалось включить переход мыши через край.");}
    }
    return;
   }
   if(!atEdge||now<cooldown){edgeSince=-1;return;}
   if(edgeSince<0)edgeSince=now;
   if(now-edgeSince>=120 && Send(1)) {requested=now;}
  }
  static bool NoDragOrModifier() {
   return GetAsyncKeyState(1)>=0&&GetAsyncKeyState(2)>=0&&GetAsyncKeyState(4)>=0&&
          GetAsyncKeyState(16)>=0&&GetAsyncKeyState(17)>=0&&GetAsyncKeyState(18)>=0&&
          GetAsyncKeyState(91)>=0&&GetAsyncKeyState(92)>=0;
  }
  void Enter(Point p,long now) {
   requested=-1;
   layout.Enter(p,out x,out y);
   raw=new RawMouse(Track);
   absolute=null;
   var module=GetModuleHandle(null);
   mouseHook=SetWindowsHookEx(14,mouseDelegate,module,0);
   if(mouseHook==IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
   keyHook=SetWindowsHookEx(13,keyDelegate,module,0);
   if(keyHook==IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
   remote=true;ack=now;ping=now+400;
   needReturn=false; Move();
   status("Управление на втором экране. Для возврата используй край или F12.");
  }
  void Move() {
   needMove=false;
   Send(3,(int)(EdgeLayout.Limit(x)*65535),(int)(EdgeLayout.Limit(y)*65535));
  }
  void Back() {
   bool was=remote;
   remote=false;requested=-1;edgeSince=-1;ack=-1;
   needMove=false;needReturn=false;held.Clear();lastClick=-10000;lastButton=-1;
   if(keyHook!=IntPtr.Zero){UnhookWindowsHookEx(keyHook);keyHook=IntPtr.Zero;}
   if(mouseHook!=IntPtr.Zero){UnhookWindowsHookEx(mouseHook);mouseHook=IntPtr.Zero;}
   if(raw!=null){raw.Dispose();raw=null;}
   wire.SendControl(2);
   cooldown=time.ElapsedMilliseconds+500;
   if(was){var p=layout.Return(x,y);SetCursorPos(p.X,p.Y);}
  }
  IntPtr OnMouse(int code,IntPtr message,IntPtr ptr) {
   if(code!=0||!remote||emergency)return CallNextHookEx(mouseHook,code,message,ptr);
   var data=(Mouse)Marshal.PtrToStructure(ptr,typeof(Mouse));
   // Physical movement is consumed by Raw Input; the Windows cursor stays at the join edge.
   return (data.Flags&1)!=0 ? CallNextHookEx(mouseHook,code,message,ptr) : new IntPtr(1);
  }
  void Track(RawMouse.Report report) {
   if(!remote||emergency||needReturn)return;
   int dx=report.X,dy=report.Y;
   if((report.Mode&1)!=0) {
    Rectangle b=(report.Mode&2)!=0?SystemInformation.VirtualScreen:Screen.PrimaryScreen.Bounds;
    var p=new Point(b.Left+(int)((long)report.X*b.Width/65535),b.Top+(int)((long)report.Y*b.Height/65535));
    dx=absolute.HasValue?p.X-absolute.Value.X:0;dy=absolute.HasValue?p.Y-absolute.Value.Y:0;
    absolute=p;
   }
   if(dx!=0||dy!=0) {
    x+=dx/layout.Width;y+=dy/layout.Height;
    if(held.Count==0&&layout.Returning(x,y)){needReturn=true;return;}
    x=Math.Max(-0.02,Math.Min(1.02,x));y=Math.Max(-0.02,Math.Min(1.02,y));needMove=true;
   }
   if((report.Buttons&0x400)!=0&&report.Wheel!=0) {
    if(needMove)Move();
    Send(5,Math.Sign(report.Wheel)*Math.Max(1,Math.Abs((int)report.Wheel)/120)*3);
   }
   for(int i=0;i<3;i++){
    if((report.Buttons&(1<<(2*i)))!=0)Click(i,true);
    if((report.Buttons&(2<<(2*i)))!=0)Click(i,false);
   }
  }
  void Click(int b,bool down) {
   if(down) {
    held.Add(b);
    Point point=new Point((int)(x*layout.Width),(int)(y*layout.Height));
    long now=time.ElapsedMilliseconds;
    var within=SystemInformation.DoubleClickSize;
    clicks=lastButton==b&&now-lastClick<=SystemInformation.DoubleClickTime&&
           Math.Abs(point.X-clickPoint.X)<=within.Width/2&&Math.Abs(point.Y-clickPoint.Y)<=within.Height/2?2:1;
    lastButton=b;lastClick=now;clickPoint=point;
   } else held.Remove(b);
   if(needMove)Move();
   Send(4,(b<<8)|(down?1:0),clicks<<8);
  }
  IntPtr OnKey(int code,IntPtr message,IntPtr ptr) {
   if(code!=0||!remote||emergency)return CallNextHookEx(keyHook,code,message,ptr);
   var input=(Key)Marshal.PtrToStructure(ptr,typeof(Key));
   if((input.Flags&16)!=0)return CallNextHookEx(keyHook,code,message,ptr);
   bool down=(input.Flags&128)==0;
   if(input.Vk==0x7b){if(down)emergency=true;return new IntPtr(1);}
   // Keep the Mac keyboard private to this explicitly active session. Do not retain or log events.
   int k=input.Vk==91?55:input.Vk==92?54:MacKeys.Map((int)input.Vk,((long)input.Scan<<16)|((long)(input.Flags&1)<<24));
   if(k>=0&&!needReturn)Send(6,k,down?256:0);
   return new IntPtr(1);
  }
  public void Dispose() {
   if(disposed)return;
   disposed=true;
   tick.Stop();tick.Dispose();
   Back();
  }
 }
}
