using System;
using System.Drawing;
using ClipDeck.Link;
static class EdgeSmoke {
 static void Check(bool ok,string msg){if(!ok)throw new Exception(msg);}
 public static void Main(){
  var local=new Rectangle(-1920,-50,1920,1080);
  var edges=new[]{new Point(-1,455),new Point(-1920,455),new Point(-930,-50),new Point(-930,1029)};
  var insets=new[]{new Point(-5,455),new Point(-1916,455),new Point(-930,-46),new Point(-930,1025)};
  for(int i=0;i<edges.Length;i++){
   var l=new EdgeLayout(local,(MacSide)i,new Rectangle[0]);
   Check(l.AtEdge(edges[i]),"Configured edge not detected "+i);
   Check(!l.AtEdge(new Point(-960,490)),"Middle must never switch");
   Check(!l.AtEdge(edges[(i+1)%edges.Length]),"Wrong edge must never switch");
   double x,y;l.Enter(edges[i],out x,out y);
   Check(!l.Returning(x,y),"Must not bounce on entry");
   Check(Math.Abs(l.Return(x,y).X-insets[i].X)<=1&&Math.Abs(l.Return(x,y).Y-insets[i].Y)<=1,"Return location "+i);
   Check(i==0?x<0.01:i==1?x>0.99:i==2?y>0.99:y<0.01,"Wrong Mac entry side "+i);
   switch(i){case 0:x=-0.04;break;case 1:x=1.04;break;case 2:y=1.04;break;case 3:y=-0.04;break;}
   Check(l.Returning(x,y),"Return crossing failed "+i);
  }
  var neighbor=new Rectangle(0,-50,1920,1080);
  var occupied=new EdgeLayout(local,MacSide.Right,new[]{neighbor});
  Check(!occupied.AtEdge(edges[0]),"Must not take over a real adjacent Windows screen");
  Check(MacKeys.Map(65,0)==0&&MacKeys.Map(37,0)==123,"Key mapping regression");
  int header=IntPtr.Size==8?24:16;
  var raw=System.Runtime.InteropServices.Marshal.AllocHGlobal(header+24);
  try{
   var m=new byte[header+24];m[header+4]=1;
   Buffer.BlockCopy(BitConverter.GetBytes(-21),0,m,header+12,4);
   Buffer.BlockCopy(BitConverter.GetBytes(43),0,m,header+16,4);
   System.Runtime.InteropServices.Marshal.Copy(m,0,raw,m.Length);
   RawMouse.Report parsed;
   Check(RawMouse.Decode(raw,(uint)m.Length,out parsed)&&parsed.X==-21&&parsed.Y==43&&parsed.Buttons==1,"Raw relative input layout");
  }finally{System.Runtime.InteropServices.Marshal.FreeHGlobal(raw);}
  Console.WriteLine("PASS four edge directions, return positions, adjacent monitor, keyboard mapping.");
 }
}
