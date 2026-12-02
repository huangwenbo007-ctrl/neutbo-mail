using System.Windows;

namespace NeutboMail;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        if (MainWindow == null)
        {
            MainWindow = new MailWindow();
            MainWindow.Show();
        }
    }
}
