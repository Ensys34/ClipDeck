using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Net.NetworkInformation;
using System.Text;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

namespace ClipDeck.Link {
 public sealed class NearbyMac {
  public readonly IPEndPoint Address;
  public readonly string Name;
  public NearbyMac(IPEndPoint address,string name){Address=address;Name=name;}
  public override string ToString(){return Name+"  ("+Address.Address+")";}
 }
 public static class DeviceFinder {
  static bool Local(IPAddress a){
   var b=a.GetAddressBytes();return b.Length==4&&(b[0]==10||b[0]==192&&b[1]==168||b[0]==172&&b[1]>=16&&b[1]<=31);
  }
  public static List<NearbyMac> Find() {
   byte[] nonceBytes=new byte[16];
   using(var rng=new RNGCryptoServiceProvider())rng.GetBytes(nonceBytes);
   string nonce=BitConverter.ToString(nonceBytes).Replace("-","").ToLowerInvariant();
   byte[] query=Encoding.ASCII.GetBytes("CDLK-FIND "+nonce);
   var discovered=new Dictionary<string,NearbyMac>();
   using(var udp=new UdpClient(AddressFamily.InterNetwork)){
    udp.EnableBroadcast=true;udp.Client.ReceiveTimeout=260;
    udp.Client.Bind(new IPEndPoint(IPAddress.Any,0));
    var candidates=new HashSet<IPAddress>();candidates.Add(IPAddress.Broadcast);
    foreach(var ni in NetworkInterface.GetAllNetworkInterfaces()){
     if(ni.OperationalStatus!=OperationalStatus.Up)continue;
     foreach(var u in ni.GetIPProperties().UnicastAddresses){
      if(!Local(u.Address)||u.IPv4Mask==null)continue;
      byte[] p=u.Address.GetAddressBytes(),m=u.IPv4Mask.GetAddressBytes();
      for(int i=0;i<4;i++)p[i]=(byte)(p[i]|~m[i]);
      candidates.Add(new IPAddress(p));
     }
    }
    for(int round=0;round<2;round++){
     foreach(var ip in candidates){try{udp.Send(query,query.Length,new IPEndPoint(ip,47342));}catch(SocketException){}}
     var until=DateTime.UtcNow.AddMilliseconds(450);
     while(DateTime.UtcNow<until&&discovered.Count<20){
      var remote=new IPEndPoint(IPAddress.Any,0);
      byte[] bytes;
      try{bytes=udp.Receive(ref remote);}catch(SocketException){break;}
      if(bytes.Length>120||remote.Port!=47342||!Local(remote.Address))continue;
      var m=Regex.Match(Encoding.ASCII.GetString(bytes),@"\ACDLK-MAC ([a-f0-9]{32}) ([0-9]{1,5}) ([A-Za-z0-9_-]{1,32})\z");
      int port;
      if(!m.Success||m.Groups[1].Value!=nonce||!Int32.TryParse(m.Groups[2].Value,out port)||port<1||port>65535)continue;
      var p=new IPEndPoint(remote.Address,port);discovered[p.ToString()]=new NearbyMac(p,m.Groups[3].Value);
     }
    }
   }
   return new List<NearbyMac>(discovered.Values);
  }
 }
}
