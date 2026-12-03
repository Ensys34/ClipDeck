using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;
namespace ClipDeck.Link {
 sealed class LinkTray : IDisposable {
  [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr icon);
  readonly NotifyIcon icon;
  readonly Icon artwork;
  readonly ContextMenuStrip menu;
  readonly ToolStripMenuItem disconnectMenu;
  internal LinkTray(Action open,Action disconnect,Action exit){
   artwork=CreateIcon();
   menu=new ContextMenuStrip();
   menu.Items.Add("Открыть ClipDeck Link",null,(s,e)=>open());
   disconnectMenu=(ToolStripMenuItem)menu.Items.Add("Отключить",null,(s,e)=>disconnect());
   menu.Items.Add(new ToolStripSeparator());
   menu.Items.Add("Выход",null,(s,e)=>exit());
   icon=new NotifyIcon{Icon=artwork,ContextMenuStrip=menu,Text="ClipDeck Link"};
   icon.MouseDoubleClick+=(s,e)=>{if(e.Button==MouseButtons.Left)open();};
   Update(false);
  }
  internal Icon Artwork {get{return artwork;}}
  internal bool Visible {get{return icon.Visible;}}
  internal void Update(bool paired) {
   disconnectMenu.Enabled=paired;
   icon.Text=paired?"ClipDeck Link · Подключено":"ClipDeck Link · Не подключено";
  }
  internal void Show(){icon.Visible=true;}
  static Icon CreateIcon(){
   using(var bitmap=new Bitmap(32,32,System.Drawing.Imaging.PixelFormat.Format32bppArgb)){
    using(var g=Graphics.FromImage(bitmap)){
     g.SmoothingMode=SmoothingMode.AntiAlias;g.Clear(Color.Transparent);
     Studio.Card(g,new Rectangle(1,1,29,29),Studio.Canvas,Studio.Gold,7);
     using(var p=new Pen(Studio.Gold,2.25f)){
      g.DrawRectangle(p,6,9,12,8);g.DrawRectangle(p,14,15,12,8);
     }
    }
    IntPtr h=bitmap.GetHicon();
    try {return (Icon)Icon.FromHandle(h).Clone();}
    finally {DestroyIcon(h);}
   }
  }
  public void Dispose(){icon.Visible=false;icon.Dispose();menu.Dispose();artwork.Dispose();}
 }
}
