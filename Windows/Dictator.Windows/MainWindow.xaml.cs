using System.Globalization;
using System.Windows;
using Dictator.Windows.Services;

namespace Dictator.Windows;

public partial class MainWindow : Window
{
    private readonly TelegramBotService _botService = new();
    private CancellationTokenSource? _runCancellation;
    private Task? _runTask;

    public MainWindow()
    {
        InitializeComponent();
    }

    private async void StartButton_Click(object sender, RoutedEventArgs e)
    {
        if (_runTask is not null)
        {
            return;
        }

        var token = BotTokenBox.Password.Trim();
        if (token.Length == 0)
        {
            ShowInputError("Enter the Telegram bot token.");
            return;
        }

        if (!long.TryParse(OwnerIdBox.Text.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out var ownerId) || ownerId <= 0)
        {
            ShowInputError("Enter your positive numeric Telegram user ID.");
            return;
        }

        if (!Uri.TryCreate(EndpointBox.Text.Trim(), UriKind.Absolute, out var endpoint) ||
            (endpoint.Scheme != Uri.UriSchemeHttp && endpoint.Scheme != Uri.UriSchemeHttps) ||
            (endpoint.Scheme == Uri.UriSchemeHttp && !endpoint.IsLoopback))
        {
            ShowInputError("Use HTTPS for remote endpoints; HTTP is allowed only for a local loopback endpoint.");
            return;
        }

        var model = ModelBox.Text.Trim();
        if (model.Length == 0)
        {
            ShowInputError("Enter the model name expected by your AI server.");
            return;
        }

        _runCancellation = new CancellationTokenSource();
        var progress = new Progress<string>(AddActivity);
        SetRunning(true, "Starting");

        _runTask = RunBotAsync(
            token,
            ownerId,
            endpoint,
            model,
            ApiKeyBox.Password,
            progress,
            _runCancellation.Token);

        try
        {
            await _runTask;
        }
        catch (OperationCanceledException)
        {
            AddActivity("Stopped.");
        }
        catch (Exception exception)
        {
            AddActivity("Error: " + exception.Message);
        }
        finally
        {
            _runTask = null;
            _runCancellation.Dispose();
            _runCancellation = null;
            SetRunning(false, "Stopped");
        }
    }

    private async Task RunBotAsync(
        string token,
        long ownerId,
        Uri endpoint,
        string model,
        string apiKey,
        IProgress<string> progress,
        CancellationToken cancellationToken)
    {
        await _botService.RunAsync(
            token,
            ownerId,
            endpoint,
            model,
            apiKey,
            progress,
            cancellationToken);
    }

    private void StopButton_Click(object sender, RoutedEventArgs e)
    {
        if (_runCancellation is null || _runTask is null)
        {
            return;
        }

        StopButton.IsEnabled = false;
        StatusText.Text = "Stopping";
        _runCancellation.Cancel();
    }

    private void ShowInputError(string message)
    {
        StatusText.Text = "Configuration needed";
        AddActivity("Error: " + message);
    }

    private void AddActivity(string message)
    {
        ActivityBox.AppendText($"[{DateTime.Now:HH:mm:ss}] {message}{Environment.NewLine}");
        ActivityBox.ScrollToEnd();
    }

    private void SetRunning(bool running, string status)
    {
        StartButton.IsEnabled = !running;
        StopButton.IsEnabled = running;
        BotTokenBox.IsEnabled = !running;
        OwnerIdBox.IsEnabled = !running;
        EndpointBox.IsEnabled = !running;
        ModelBox.IsEnabled = !running;
        ApiKeyBox.IsEnabled = !running;
        StatusText.Text = status;
    }

    protected override async void OnClosed(EventArgs e)
    {
        _runCancellation?.Cancel();
        if (_runTask is not null)
        {
            try
            {
                await _runTask;
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception exception)
            {
                AddActivity("Error while stopping: " + exception.Message);
            }
        }

        _botService.Dispose();
        _runCancellation?.Dispose();
        base.OnClosed(e);
    }
}
