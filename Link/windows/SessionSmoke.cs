using System;
using System.Threading;
using System.Drawing;
using System.Windows.Forms;
namespace ClipDeck.Link {
 public static class SessionSmoke {
  static ClipboardPacket Next(WireClient w) {
   DateTime limit=DateTime.UtcNow.AddSeconds(12);
   while(DateTime.UtcNow<limit&&!w.Closed){
    ClipboardPacket p=w.Receive();if(p!=null)return p;
    Thread.Sleep(20);
   }
   throw new Exception("No incoming packet: "+w.Failure);
  }
  [STAThread] public static int Main(string[] args) {
   if(args.Length!=1)return 64;
   string pin=Environment.GetEnvironmentVariable("CLIPDECK_SMOKE_PIN");
   string expected=Environment.GetEnvironmentVariable("CLIPDECK_SMOKE_EXPECTED_MAC");
   NearbyMac device=null;
   foreach(var mac in DeviceFinder.Find()){if(mac.Address.Address.ToString()==expected){device=mac;break;}}
   if(device==null)throw new Exception("Mac not discovered");
   Console.WriteLine("PASS Mac discovered by LAN, without typing its address");
   using(var wire=new WireClient(args[0],device.Address,pin)){
    var to=DateTime.UtcNow.AddSeconds(12);
    while(!wire.Connected&&!wire.Closed&&DateTime.UtcNow<to)Thread.Sleep(10);
    if(!wire.Connected)throw new Exception("Not paired");
    if(!wire.SendControl(1))throw new Exception("Control start not sent");
    var controlDeadline=DateTime.UtcNow.AddSeconds(3);
    int response=0;
    while(response==0 && DateTime.UtcNow<controlDeadline){response=wire.ReadControlResponse();Thread.Sleep(10);}
    if(response!=7)throw new Exception("Mac did not acknowledge test permission");
    if(!wire.SendControl(3,32768,32768)||!wire.SendControl(4,1,256)||
       !wire.SendControl(6,56,256)||!wire.SendControl(6,0,256))
        throw new Exception("Input messages not accepted");
    Thread.Sleep(2250); // No heartbeat: Mac must release keys and mouse itself.
    Console.WriteLine("WAIT mac text"); var macText=Next(wire).AsDataObject();
    if(macText.GetText()!="input lease released"||ClipboardPacket.Read(macText)!=null)throw new Exception("Text or loop marker");
    var sample=new DataObject();sample.SetText("Windows \u2192 Mac \u2713");
    if(!wire.Send(ClipboardPacket.Read(sample)))throw new Exception("Could not send");
    Console.WriteLine("WAIT mac PNG"); var fromMac=Next(wire).AsDataObject();
    NativeBitmap.Check(fromMac, 2600, 2200);
    using(var png=fromMac.GetImage()){
     if(png==null||png.Width!=2600||png.Height!=2200||ClipboardPacket.Read(fromMac)!=null)throw new Exception("Incoming PNG or loop marker");
    }
    using(var bmp=new Bitmap(4,3)){
     bmp.SetPixel(1,1,Color.Blue);wire.Send(ClipboardPacket.FromImage(bmp));
    }
    Console.WriteLine("WAIT Mac PNG receipt"); var reply=Next(wire).AsDataObject();
    if(reply.GetText()!="Mac received PNG")throw new Exception("Mac never applied PNG");
    wire.Send(ClipboardPacket.FromText("Windows received PNG"));
    DateTime end=DateTime.UtcNow.AddSeconds(4);
    while(!wire.Closed&&DateTime.UtcNow<end)Thread.Sleep(20);
    if(!wire.Closed)throw new Exception("Mac did not confirm final roundtrip");
    Console.WriteLine("PASS Windows clipboard adapters: paired session, UTF-8/PNG sent and received, no echo.");
   }
   return 0;
  }
 }
}
