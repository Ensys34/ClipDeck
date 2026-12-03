using System;
using System.Windows.Forms;
namespace ClipDeck.Link {
 static class TraySmoke {
  [STAThread] public static void Main(){
   Application.EnableVisualStyles();
   using(var form=new LinkWindow(false)){
    form.Show();Application.DoEvents();
    if(!form.Visible||!form.ShowInTaskbar||form.TrayVisible)throw new Exception("Startup should show the pairing window");
    form.HideForConnection();Application.DoEvents();
    if(form.Visible||form.ShowInTaskbar||!form.TrayVisible)throw new Exception("Connection did not move to tray");
    form.RestoreWindow();Application.DoEvents();
    if(!form.Visible||!form.ShowInTaskbar||!form.TrayVisible)throw new Exception("Tray failed to reopen settings");
    form.Close();Application.DoEvents();
    if(form.TrayVisible)throw new Exception("A stale tray icon remains");
   }
   Console.WriteLine("PASS: initial window, connected tray-only state, reopen and icon cleanup.");
  }
 }
}
