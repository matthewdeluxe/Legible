using Microsoft.UI.Xaml;
using Microsoft.Windows.AppNotifications;
namespace Legible;

public partial class App : Application
{
    private MainWindow? window;

    /// <summary>True once Windows notifications are registered; they're optional and skipped if registration fails.</summary>
    public static bool NotificationsReady { get; private set; }

    public App()
    {
        UnhandledException += (_, e) => { try { File.WriteAllText(Path.Combine(AppContext.BaseDirectory, "startup-error.txt"), e.Exception.ToString()); } catch { } };
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try
        {
            var manager = AppNotificationManager.Default;
            manager.NotificationInvoked += (_, _) => window?.DispatcherQueue.TryEnqueue(() => window.BringToFront());
            manager.Register("Legible", new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "Legible.png")));
            NotificationsReady = true;
        }
        catch (Exception) { NotificationsReady = false; }

        window = new MainWindow();
        // Unregister on exit so clicking an old notification doesn't try to start the app.
        window.Closed += (_, _) => { if (NotificationsReady) try { AppNotificationManager.Default.Unregister(); } catch { } };
        window.Activate();
    }
}
