using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;
namespace ClipDeck.Link {
 static class Studio {
  internal static readonly Color Canvas=Color.FromArgb(15,21,28), Panel=Color.FromArgb(26,34,45), Line=Color.FromArgb(43,56,71);
  internal static readonly Color Paper=Color.FromArgb(245,249,253), Muted=Color.FromArgb(163,184,201), Gold=Color.FromArgb(107,227,194);
  internal static readonly Color Jade=Color.FromArgb(107,227,194), Field=Color.FromArgb(34,45,59), Ink=Color.FromArgb(15,26,34);
  internal static GraphicsPath Rounded(Rectangle b,int r){
   var p=new GraphicsPath();int d=r*2;
   p.AddArc(b.X,b.Y,d,d,180,90);p.AddArc(b.Right-d,b.Y,d,d,270,90);
   p.AddArc(b.Right-d,b.Bottom-d,d,d,0,90);p.AddArc(b.X,b.Bottom-d,d,d,90,90);p.CloseFigure();return p;
  }
  internal static void Card(Graphics g,Rectangle bounds,Color fill,Color stroke,int radius=14){
   using(var p=Rounded(bounds,radius))using(var b=new SolidBrush(fill))using(var l=new Pen(stroke)){
    g.FillPath(b,p);g.DrawPath(l,p);
   }
  }
  internal static Label Label(string t,int x,int y,int width,int height,float size,Color color,bool headline=false){
   return new Label{Text=t,Bounds=new Rectangle(x,y,width,height),Font=new Font(headline?"Segoe UI Semibold":"Segoe UI",size),ForeColor=color,BackColor=Color.Transparent,TextAlign=ContentAlignment.MiddleLeft,UseMnemonic=false};
  }
  internal static void Button(Button b,string t,Rectangle r,bool primary=false){
   b.Text=t;b.Bounds=r;b.FlatStyle=FlatStyle.Flat;b.FlatAppearance.BorderSize=1;
   b.FlatAppearance.BorderColor=primary?Gold:Line;
   b.FlatAppearance.MouseOverBackColor=primary?Color.FromArgb(138,239,210):Color.FromArgb(49,62,78);
   b.FlatAppearance.MouseDownBackColor=primary?Color.FromArgb(83,202,170):Panel;
   b.ForeColor=primary?Ink:Paper;b.BackColor=primary?Gold:Field;b.UseVisualStyleBackColor=false;
   b.Font=new Font("Segoe UI Semibold",10);
  }
  internal static void Active(Button button,bool picked){
   button.BackColor=picked?Color.FromArgb(32,64,68):Field;
   button.ForeColor=picked?Gold:Paper;
   button.FlatAppearance.BorderColor=picked?Gold:Line;
  }
  internal static void FieldStyle(Control control,string label,Rectangle r){
   control.AccessibleName=label;control.Bounds=r;control.ForeColor=Paper;control.BackColor=Field;
  }
 }
 sealed class StatusPill : Control {
  bool connected;
  public StatusPill(){
   DoubleBuffered=true;TabStop=false;AccessibleRole=AccessibleRole.StaticText;
   Font=new Font("Segoe UI Semibold",9.5f);
  }
  public bool Connected {
   set {
    connected=value;AccessibleName=value?"На связи":"Нет связи";
    Invalidate();
   }
  }
  protected override void OnPaint(PaintEventArgs e){
   base.OnPaint(e);
   var g=e.Graphics;g.SmoothingMode=SmoothingMode.AntiAlias;
   var r=new Rectangle(0,0,Width-1,Height-1);
   if(r.Width<22||r.Height<12)return;
   Color text=connected?Studio.Jade:Studio.Muted;
   Studio.Card(g,r,connected?Color.FromArgb(29,55,51):Studio.Panel,connected?Color.FromArgb(53,99,87):Studio.Line,Math.Min(13,r.Height/2));
   int dot=Math.Max(6,r.Height/4),x=Math.Max(10,r.Height/2);
   var circle=new Rectangle(x,(r.Height-dot)/2,dot,dot);
   if(connected){using(var fill=new SolidBrush(text))g.FillEllipse(fill,circle);}
   else{using(var border=new Pen(text,1.3f))g.DrawEllipse(border,circle);}
   TextRenderer.DrawText(g,AccessibleName,Font,new Rectangle(circle.Right+5,0,r.Right-circle.Right-7,r.Height),text,
      TextFormatFlags.HorizontalCenter|TextFormatFlags.VerticalCenter|TextFormatFlags.NoPadding|TextFormatFlags.SingleLine);
  }
 }
 sealed class DisplayDiagram : Control {
  MacSide side; bool online;
  public DisplayDiagram(){DoubleBuffered=true;SetStyle(ControlStyles.SupportsTransparentBackColor,true);AccessibleName="Схема расположения экранов";AccessibleRole=AccessibleRole.Graphic;BackColor=Studio.Canvas;TabStop=false;}
  public MacSide Side { set {side=value;Invalidate();} }
  public bool Online { set {if(online!=value){online=value;Invalidate();}} }
  protected override void OnPaint(PaintEventArgs e){
   base.OnPaint(e);var g=e.Graphics;g.SmoothingMode=SmoothingMode.AntiAlias;
   int w=ClientSize.Width,h=ClientSize.Height;
   if(w<240||h<71)return;
   bool stacked=side==MacSide.Above||side==MacSide.Below;
   int bw=stacked?w*37/100:w*36/100,bh=stacked?h*41/100:h*62/100;
   var win=new Rectangle((w-bw)/2,(h-bh)/2,bw,bh);var mac=win;
   if(stacked){
    win.Y=side==MacSide.Above?h/2+4:h/2-bh-4;mac.Y=side==MacSide.Above?h/2-bh-4:h/2+4;
   } else {
    win.X=side==MacSide.Left?w/2+17:w/2-bw-17;mac.X=side==MacSide.Left?w/2-bw-17:w/2+17;
   }
   Color signal=online?Studio.Jade:Color.FromArgb(74,126,126);
   using(var l=new Pen(signal,1.8f)){l.DashStyle=DashStyle.Dot;
    if(stacked)g.DrawLine(l,w/2,h/2-7,w/2,h/2+7);
    else g.DrawLine(l,w/2-17,h/2,w/2+17,h/2);
   }
   DrawScreen(g,win,"Этот экран",false,signal);DrawScreen(g,mac,"Второй экран",true,signal);
  }
  static void DrawScreen(Graphics g,Rectangle r,string name,bool mac,Color signal){
   Studio.Card(g,r,mac?Color.FromArgb(30,53,58):Studio.Field,mac?signal:Studio.Line,8);
   using(var f=new Font("Segoe UI Semibold",9.5f))
   using(var brush=new SolidBrush(Studio.Paper))
   using(var centered=new StringFormat{Alignment=StringAlignment.Center,LineAlignment=StringAlignment.Center})
    g.DrawString(name,f,brush,r,centered);
  }
 }
}
