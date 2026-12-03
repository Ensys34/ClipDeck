using System;
using System.IO;
using System.Collections.Generic;
using System.Net;
using System.Text;
using System.Diagnostics;
using System.Threading;
using System.Text.RegularExpressions;
using System.Windows.Forms;

namespace ClipDeck.Link {
 public sealed class WireClient : IDisposable {
  Process child;
  readonly object sendLock = new object();
  readonly object receiveLock = new object();
  byte[] pending;
  readonly LinkedList<byte[]> controls = new LinkedList<byte[]>();
  int controlResponse;
  ClipboardPacket inbound;
  int closed, active; public string Failure = "";
  public bool Connected { get {return Volatile.Read(ref active)==1 && !Closed;} }
  public bool Closed { get {return Volatile.Read(ref closed)==1;} }

  public WireClient(string helper,string code) {
   var m=Regex.Match(code.Trim(),@"\ACLD1\|([0-9.]{7,15}):([0-9]{1,5})\|([a-f0-9]{64})\|([a-f0-9]{64})\z",RegexOptions.CultureInvariant);
   IPAddress address; int port;
   if(!m.Success || !IPAddress.TryParse(m.Groups[1].Value,out address)||
      address.ToString()!=m.Groups[1].Value||!Int32.TryParse(m.Groups[2].Value,out port)||port<1||port>65535)
      throw new FormatException("Invalid pairing code");
   var psi=new ProcessStartInfo(helper,"session join "+address.ToString()+":"+port);
   psi.UseShellExecute=false;psi.CreateNoWindow=true;
   psi.RedirectStandardInput=psi.RedirectStandardOutput=psi.RedirectStandardError=true;
   psi.EnvironmentVariables["CLIPDECK_PEER_PIN"]=m.Groups[3].Value;
   psi.EnvironmentVariables["CLIPDECK_PAIR_KEY"]=m.Groups[4].Value;
   StartChild(psi);
  }
  public WireClient(string helper,IPEndPoint peer,string pin) {
   if(!Regex.IsMatch(pin,@"\A[0-9]{6}\z",RegexOptions.CultureInvariant))throw new FormatException("Invalid PIN");
   var psi=new ProcessStartInfo(helper,"session-pin join "+peer.ToString());
   psi.UseShellExecute=false;psi.CreateNoWindow=true;
   psi.RedirectStandardInput=psi.RedirectStandardOutput=psi.RedirectStandardError=true;
   psi.EnvironmentVariables["CLIPDECK_PAIR_PIN"]=pin;
   StartChild(psi);
  }
  void StartChild(ProcessStartInfo psi) {
   child=Process.Start(psi);
   Spawn(()=>{ string s; while((s=child.StandardError.ReadLine())!=null) {
     if(s=="PAIRED") Interlocked.Exchange(ref active,1); else Failure=s;
   }});
   Spawn(()=>{var input=child.StandardOutput.BaseStream;
     while(!Closed){
      var data=ReadFrame(input);
      if(IsPairing(data)) continue;
      if(data[5]==3) { if(data[10]==7||data[10]==8) Interlocked.Exchange(ref controlResponse,data[10]); continue; }
      var packet=ClipboardPacket.Decode(data);
      lock(receiveLock){inbound=packet;}
     }});
   Spawn(()=>{ var output=child.StandardInput.BaseStream;
     for(;;) {
      byte[] send;
      lock(sendLock) {
       while(pending==null&&controls.Count==0&&!Closed) Monitor.Wait(sendLock);
       if(Closed) break;
       if(controls.Count!=0){send=controls.First.Value;controls.RemoveFirst();}
       else{send=pending;pending=null;}
      }
      output.Write(send,0,send.Length);output.Flush();
     }});
  }
  void Spawn(Action action) {
   var thread=new Thread(()=>{try{action();}catch(Exception e){if(!Closed && String.IsNullOrEmpty(Failure))Failure=e.GetType().Name+": "+e.Message;} finally{Dispose();}});
   thread.IsBackground=true;thread.Start();
  }
  static bool IsPairing(byte[] p) {
   return p.Length>=15&&p[5]==1&&p[10]==67&&p[11]==76&&p[12]==68&&p[13]==49&&p[14]==124;
  }
  static void Fill(Stream s,byte[] buf,int off,int n) {
   while(n>0){int read=s.Read(buf,off,n);if(read<1)throw new EndOfStreamException();off+=read;n-=read;}
  }
  static byte[] ReadFrame(Stream s) {
   var h=new byte[10];Fill(s,h,0,10);
   uint n=((uint)h[6]<<24)|((uint)h[7]<<16)|((uint)h[8]<<8)|h[9];
   if(h[0]!=67||h[1]!=68||h[2]!=76||h[3]!=75||h[4]!=1||n==0||
      (h[5]==3 ? n!=5 : (h[5]!=1&&h[5]!=2||n>(h[5]==1?ClipboardPacket.MaxText:ClipboardPacket.MaxPng)))) throw new InvalidDataException("Invalid CDLK wire header");
   byte[] p=new byte[n+10];Buffer.BlockCopy(h,0,p,0,10);Fill(s,p,10,(int)n);return p;
  }
  public bool Send(ClipboardPacket p) {
   if(!Connected||p==null)return false;
   byte[] data=p.Encode(); if(IsPairing(data))return false;
   lock(sendLock){if(Closed)return false;pending=data;Monitor.Pulse(sendLock);}
   return true;
  }
  public int ReadControlResponse(){return Interlocked.Exchange(ref controlResponse,0);}
  public bool SendControl(byte op, int a=0, int b=0) {
   if(!Connected||op<1||op>6)return false;
   byte[] message={67,68,76,75,1,3,0,0,0,5,op,(byte)(a>>8),(byte)a,(byte)(b>>8),(byte)b};
   lock(sendLock){
    if(Closed)return false;
    if(op==2)controls.Clear();
    if(op==3&&controls.Last!=null&&controls.Last.Value[10]==3)
     controls.Last.Value=message;
    else {
     if(controls.Count>=96)return false;
     controls.AddLast(message);
    }
    Monitor.Pulse(sendLock);
   }
   return true;
  }
  public ClipboardPacket Receive() {
   lock(receiveLock){var value=inbound;inbound=null;return value;}
  }
  public void Dispose() {
   if(Interlocked.Exchange(ref closed,1)!=0)return;
   lock(sendLock){pending=null;controls.Clear();Monitor.PulseAll(sendLock);}
   try{if(!child.HasExited)child.Kill();}catch(InvalidOperationException){}catch(System.ComponentModel.Win32Exception){}
  }
 }
}
