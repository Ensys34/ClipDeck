using System;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Drawing;
using System.Windows.Forms;
using System.Threading.Tasks;
namespace ClipDeck.Link {
 public sealed class LinkWindow:Form {
  [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
  readonly TextBox code=new TextBox();
  readonly FlowLayoutPanel peers=new FlowLayoutPanel();
  readonly Label peerEmpty=new Label();
  NearbyMac selected;
  bool scanning;
  readonly Label status=new Label();
  readonly Timer timer=new Timer();
  readonly Button start=new Button(), stop=new Button(), scan=new Button();
  readonly string helper=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"linkwire.exe");
  WireClient wire;
  EdgeControl edge;
  readonly LinkTray tray;
  bool exitRequested;
  readonly Button[] places=new Button[4];
  MacSide side=MacSide.Right;
  readonly Label codeLabel=Studio.Label("Код сопряжения",24,171,180,22,10,Studio.Muted);
  readonly DisplayDiagram layout=new DisplayDiagram();
  readonly StatusPill badge=new StatusPill();
  readonly Label connectedPeer=Studio.Label("",24,173,252,32,11,Studio.Paper,true);
  const string SetupHint="Открой сопряжение на втором компьютере.";
  ClipboardPacket awaiting;
  uint baseline;
  bool armed;
  public LinkWindow(bool searchOnShow=true) {
   Text="ClipDeck Link";Font=new Font("Segoe UI",10.5f);AutoScaleDimensions=new SizeF(96,96);
   AutoScaleMode=AutoScaleMode.Dpi;ClientSize=new Size(454,466);
   FormBorderStyle=FormBorderStyle.FixedDialog;MaximizeBox=false;StartPosition=FormStartPosition.CenterScreen;
   BackColor=Studio.Canvas;ForeColor=Studio.Paper;DoubleBuffered=true;
   tray=new LinkTray(RestoreWindow,()=>Stop("Отключено."),()=>{exitRequested=true;Close();});
   Icon=tray.Artwork;
   var mark=new PictureBox{Bounds=new Rectangle(24,22,36,36),SizeMode=PictureBoxSizeMode.Zoom,Image=tray.Artwork.ToBitmap()};
   mark.AccessibleName="Значок ClipDeck Link";Controls.Add(mark);
   mark.Disposed+=(s,e)=>mark.Image.Dispose();
   Controls.Add(Studio.Label("ClipDeck Link",70,13,228,37,19,Studio.Paper,true));
   Controls.Add(Studio.Label("Мышь, клавиатура и буфер обмена",71,49,359,23,10,Studio.Muted));
   badge.Bounds=new Rectangle(309,24,121,28);Controls.Add(badge);StateBadge(false);

   Controls.Add(Studio.Label("Подключение",24,90,286,28,13,Studio.Paper,true));
   peers.Bounds=new Rectangle(24,124,298,48);peers.BackColor=Studio.Canvas;
   peers.WrapContents=false;peers.AutoScroll=true;peers.AccessibleName="Устройства рядом";Controls.Add(peers);
   peerEmpty.Bounds=new Rectangle(24,124,298,38);peerEmpty.BackColor=Studio.Canvas;peerEmpty.ForeColor=Studio.Muted;
   peerEmpty.TextAlign=ContentAlignment.MiddleLeft;peerEmpty.UseMnemonic=false;Controls.Add(peerEmpty);peerEmpty.BringToFront();
   Studio.Button(scan,"Обновить",new Rectangle(334,124,96,36));scan.Click+=async(s,e)=>await Scan();Controls.Add(scan);
   Controls.Add(codeLabel);
   Studio.FieldStyle(code,"Шестизначный код сопряжения",new Rectangle(24,196,116,32));
   code.AutoSize=false;code.MaxLength=6;code.UseSystemPasswordChar=true;code.TextAlign=HorizontalAlignment.Center;
   code.Font=new Font("Consolas",13);Controls.Add(code);
   code.TextChanged+=(s,e)=>UpdatePairAction();
   Studio.Button(start,"Подключить",new Rectangle(152,194,137,35),true);start.Click+=(s,e)=>Start();Controls.Add(start);
   Studio.Button(stop,"Отключить",new Rectangle(302,194,128,35));stop.Enabled=false;stop.Visible=false;stop.Click+=(s,e)=>Stop("Отключено.");Controls.Add(stop);
   connectedPeer.AutoEllipsis=true;connectedPeer.Visible=false;Controls.Add(connectedPeer);
   Empty("Устройства появятся здесь.");
   SetSelected(null);

   Controls.Add(Studio.Label("Второй экран",24,249,406,26,13,Studio.Paper,true));
   Controls.Add(Studio.Label("Выбери, с какой стороны он расположен.",24,278,406,20,10,Studio.Muted));
   string[] directions={"Справа","Слева","Сверху","Снизу"};
   for (int i=0;i<directions.Length;i++){
    int index=i;
    var place=new Button();
    Studio.Button(place,directions[i],new Rectangle(24+i*104,307,94,34));
    place.AccessibleName="Второй экран: "+directions[i];
    place.Click+=(s,e)=>{side=(MacSide)index;SaveLayout();};
    places[i]=place;Controls.Add(place);
   }
   layout.Bounds=new Rectangle(24,348,406,78);Controls.Add(layout);
   LoadLayout();DrawLayout();
   status.Text=SetupHint;status.Bounds=new Rectangle(24,173,406,54);status.ForeColor=Studio.Muted;
   status.TextAlign=ContentAlignment.MiddleLeft;status.UseMnemonic=false;Controls.Add(status);status.BringToFront();
   Controls.Add(Studio.Label("F12    Вернуть управление",24,434,406,22,9,Studio.Muted));
   timer.Interval=120;timer.Tick+=(s,e)=>Tick();
   FormClosing+=(s,e)=>{
    if(!exitRequested&&e.CloseReason==CloseReason.UserClosing&&armed&&wire!=null&&wire.Connected) {
     e.Cancel=true;HideForConnection();return;
    }
    Stop("");
   };
   Resize+=(s,e)=>{if(armed&&WindowState==FormWindowState.Minimized)HideForConnection();};
   FormClosed+=(s,e)=>tray.Dispose();
   AcceptButton=start;
   if(searchOnShow)Shown+=async(s,e)=>await Scan();
  }
  protected override void OnPaint(PaintEventArgs e){
   base.OnPaint(e);
   float sx=ClientSize.Width/454f,sy=ClientSize.Height/466f;
   using(var stroke=new Pen(Studio.Line)){
    e.Graphics.DrawLine(stroke,24*sx,81*sy,430*sx,81*sy);
    e.Graphics.DrawLine(stroke,24*sx,239*sy,430*sx,239*sy);
    e.Graphics.DrawLine(stroke,24*sx,432*sy,430*sx,432*sy);
   }
  }
  internal bool TrayVisible{get{return tray.Visible;}}
  internal void HideForConnection(){
   tray.Show();Hide();ShowInTaskbar=false;
  }
  internal void RestoreWindow(){
   if(IsDisposed)return;
   ShowInTaskbar=true;WindowState=FormWindowState.Normal;Show();Activate();
  }
  void StateBadge(bool connected){
   badge.Connected=connected;layout.Online=connected;tray.Update(connected);
  }
  void UpdatePairAction(){
   bool digits=code.TextLength==6;
   foreach(char c in code.Text)digits=digits&&c>='0'&&c<='9';
   start.Enabled=digits&&selected!=null&&wire==null&&!scanning;
  }
  void SetSelected(NearbyMac device) {
   selected=device;
   foreach(Control c in peers.Controls){
    var button=c as Button;
    if(button!=null)Studio.Active(button,ReferenceEquals(button.Tag,device));
   }
   RefreshPairing();
  }
  void RefreshPairing(){
   bool pairing=selected!=null&&wire==null;
   bool busy=wire!=null&&!armed;
   code.Visible=codeLabel.Visible=start.Visible=pairing;
   status.Visible=!armed;
   float x=ClientSize.Width/454f,y=ClientSize.Height/466f;
   status.Bounds=pairing ? new Rectangle((int)(301*x),(int)(169*y),(int)(129*x),(int)(60*y))
       : new Rectangle((int)(24*x),(int)(173*y),(int)((busy?264:406)*x),(int)(54*y));
   connectedPeer.Visible=armed;
   scan.Visible=!armed;
   UpdatePairAction();
  }
  void Empty(string text){
   peerEmpty.Text=text;peerEmpty.Visible=true;
  }
  async Task Scan() {
   if(scanning||wire!=null)return;
   scanning=true;scan.Enabled=false;SetSelected(null);
   while(peers.Controls.Count>0)peers.Controls[0].Dispose();
   code.Clear();Empty("Ищу устройства в локальной сети…");
   try {
    var found=await Task.Run(()=>DeviceFinder.Find());
    if(IsDisposed)return;
    foreach(var item in found){
     var device=item;
     var card=new Button{Tag=device,AutoEllipsis=true,Margin=new Padding(0,0,8,0)};
     Studio.Button(card,device.Name,new Rectangle(0,0,found.Count==1?285:138,36));

     float x=ClientSize.Width/454f,y=ClientSize.Height/466f;
     card.Size=new Size((int)((found.Count==1?285:138)*x),(int)((found.Count>2?30:36)*y));
     card.AccessibleName="Подключиться: "+device.Name;
     card.Click+=(s,e)=>{code.Clear();SetSelected(device);code.Focus();status.Text="Шесть цифр с экрана второго компьютера.";};
     peers.Controls.Add(card);
    }
    if(found.Count>0){peerEmpty.Visible=false;status.Text="Нажми на карточку своего компьютера.";}
    else{Empty("Пока нет доступных устройств.");status.Text="Начни сопряжение на втором компьютере и нажми «Обновить».";}
   }catch(System.Net.Sockets.SocketException){Empty("Поиск недоступен.");status.Text="Проверь, что оба компьютера в одной сети.";}
   finally{scanning=false;if(!IsDisposed&&wire==null)scan.Enabled=true;}
  }
  void Start() {
   if(wire!=null||scanning)return;
   var peer=selected;
   if(peer==null){status.Text="Сначала выбери свой компьютер.";return;}
   Stop("");
   try {
    wire=new WireClient(helper,peer.Address,code.Text);
    code.Clear();start.Enabled=false;scan.Enabled=false;peers.Enabled=false;stop.Enabled=true;stop.Visible=true;
    status.Text="Проверяю код…";RefreshPairing();timer.Start();
   }catch(FormatException){status.Text="Нужно ровно 6 цифр.";}
    catch(System.ComponentModel.Win32Exception){status.Text="Не найден модуль соединения.";}
  }
  const string LayoutKey=@"Software\ClipDeck Link";
  void LoadLayout(){
   try{
    using(var key=Microsoft.Win32.Registry.CurrentUser.OpenSubKey(LayoutKey)){
     if(key==null)return;
     var value=key.GetValue("MacSide");
     if(value is int && (int)value>=0 && (int)value<4)side=(MacSide)(int)value;
    }
   }catch(System.Security.SecurityException){}catch(UnauthorizedAccessException){}
  }
  void SaveLayout(){
   DrawLayout();
   if(edge!=null){EndControl();BeginControl();}
   try{
    using(var key=Microsoft.Win32.Registry.CurrentUser.CreateSubKey(LayoutKey)){
     if(key!=null)key.SetValue("MacSide",(int)side);
    }
   }catch(System.Security.SecurityException){}catch(UnauthorizedAccessException){}
  }
  void DrawLayout(){
   layout.Side=side;
   for(int i=0;i<places.Length;i++){
    bool picked=i==(int)side;
    Studio.Active(places[i],picked);
    places[i].AccessibleDescription=picked?"Выбрано":null;
   }
  }
  void BeginControl() {
   if(wire==null||!wire.Connected||edge!=null)return;
   var display=Screen.PrimaryScreen;
   // If Windows has multiple physical displays, use the outer one in the chosen direction.
   foreach(var screen in Screen.AllScreens) {
    var b=screen.Bounds;var d=display.Bounds;
    if((side==MacSide.Left&&b.Left<d.Left)||(side==MacSide.Right&&b.Right>d.Right)||
       (side==MacSide.Above&&b.Top<d.Top)||(side==MacSide.Below&&b.Bottom>d.Bottom))display=screen;
   }
   var others=new System.Collections.Generic.List<Rectangle>();
   foreach(var s in Screen.AllScreens) if(s.DeviceName!=display.DeviceName)others.Add(s.Bounds);
   var setup=new EdgeLayout(display.Bounds,side,others.ToArray());
   edge=new EdgeControl(wire,setup,message=>status.Text=message,EndControl);
   status.Text="Переход включён. Подведи курсор к краю экрана.";
  }
  void EndControl(){
   if(edge!=null){var prior=edge;edge=null;prior.Dispose();}
  }
  void Stop(string text) {
   timer.Stop();armed=false;awaiting=null;StateBadge(false);
   if(edge!=null)EndControl();
   if(wire!=null){wire.Dispose();wire=null;}
   start.Enabled=true;scan.Enabled=true;peers.Enabled=true;stop.Enabled=false;stop.Visible=false;status.Text=text;SetSelected(selected);
  }
  void Tick() {
   if(wire==null)return;
   if(wire.Closed){Stop(armed?"Связь закрыта. Начни сопряжение на втором компьютере.":"Нет связи. Создай новый код.");return;}
   if(!wire.Connected)return;
   uint current=GetClipboardSequenceNumber();
   if(!armed){armed=true;baseline=current;StateBadge(true);connectedPeer.Text="Связь с "+(selected==null?"устройством":selected.Name);RefreshPairing();BeginControl();HideForConnection();}
   if(current!=baseline) {
    try{
     var packet=ClipboardPacket.Read(Clipboard.GetDataObject());
     if(GetClipboardSequenceNumber()!=current)return;
     baseline=current;awaiting=null;
     if(packet!=null)wire.Send(packet);
    }catch(System.Runtime.InteropServices.ExternalException){return;}
     catch(System.IO.InvalidDataException){baseline=current;}
     catch(ArgumentException){baseline=current;}
   }
   var newPacket=wire.Receive();if(newPacket!=null)awaiting=newPacket;
   if(awaiting==null)return;
   try {
    if(GetClipboardSequenceNumber()!=baseline){awaiting=null;return;}
    Clipboard.SetDataObject(awaiting.AsDataObject(),true,1,1);
    baseline=GetClipboardSequenceNumber();awaiting=null;
   }catch(System.Runtime.InteropServices.ExternalException){}
    catch(ArgumentException){awaiting=null;}
  }
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  [STAThread] public static void Main() {
   SetProcessDPIAware();
   Application.EnableVisualStyles();
   Application.SetCompatibleTextRenderingDefault(false);
   Application.Run(new LinkWindow());
  }
 }
}
