using System.Net.Http;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Dictator.Windows.Services;

internal sealed class TelegramBotService : IDisposable
{
    private static readonly Regex TokenPattern = new(@"^[0-9]+:[A-Za-z0-9_-]+$", RegexOptions.Compiled | RegexOptions.CultureInvariant);
    private readonly HttpClient _httpClient;
    private readonly OpenAiCompatibleAgentClient _agentClient = new();

    public TelegramBotService()
    {
        _httpClient = new HttpClient
        {
            Timeout = Timeout.InfiniteTimeSpan
        };
    }

    public async Task RunAsync(
        string token,
        long ownerId,
        Uri endpoint,
        string model,
        string apiKey,
        IProgress<string> progress,
        CancellationToken cancellationToken)
    {
        if (!TokenPattern.IsMatch(token))
        {
            throw new InvalidOperationException("The Telegram bot token format is invalid.");
        }

        progress.Report("Checking Telegram bot token.");
        var botInfo = await CallTelegramApiAsync(token, "getMe", new { }, 20, cancellationToken);
        var botUsername = botInfo.TryGetProperty("username", out var username) ? username.GetString() : null;
        progress.Report(botUsername is null ? "Connected to Telegram." : $"Connected to @{botUsername}.");

        var offset = await DiscardPendingUpdatesAsync(token, cancellationToken);
        progress.Report("Ignoring messages queued before this run. Listening only to your private chat.");

        while (!cancellationToken.IsCancellationRequested)
        {
            JsonElement[] updates;
            try
            {
                updates = await GetUpdatesAsync(token, offset, 25, cancellationToken);
            }
            catch (TelegramApiException exception) when (exception.IsTransient)
            {
                progress.Report(exception.Message + " Retrying in 5 seconds.");
                await Task.Delay(TimeSpan.FromSeconds(5), cancellationToken);
                continue;
            }
            catch (HttpRequestException)
            {
                progress.Report("Can't reach Telegram. Retrying in 5 seconds.");
                await Task.Delay(TimeSpan.FromSeconds(5), cancellationToken);
                continue;
            }
            catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
            {
                progress.Report("Telegram request timed out. Retrying in 5 seconds.");
                await Task.Delay(TimeSpan.FromSeconds(5), cancellationToken);
                continue;
            }

            foreach (var update in updates)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (!update.TryGetProperty("update_id", out var updateIdElement) || !updateIdElement.TryGetInt64(out var updateId))
                {
                    continue;
                }

                offset = updateId + 1;
                if (!TryReadOwnerMessage(update, ownerId, out var chatId, out var text))
                {
                    continue;
                }

                await HandleMessageAsync(token, ownerId, chatId, text, endpoint, model, apiKey, progress, cancellationToken);
            }
        }
    }

    private async Task<long> DiscardPendingUpdatesAsync(string token, CancellationToken cancellationToken)
    {
        var updates = await GetUpdatesAsync(token, null, 0, cancellationToken);
        return updates.Length == 0
            ? 0
            : updates.Max(update => update.GetProperty("update_id").GetInt64()) + 1;
    }

    private async Task<JsonElement[]> GetUpdatesAsync(
        string token,
        long? offset,
        int timeoutSeconds,
        CancellationToken cancellationToken)
    {
        var payload = new Dictionary<string, object?>
        {
            ["timeout"] = timeoutSeconds,
            ["allowed_updates"] = new[] { "message" }
        };
        if (offset.HasValue)
        {
            payload["offset"] = offset.Value;
        }

        var result = await CallTelegramApiAsync(token, "getUpdates", payload, timeoutSeconds + 15, cancellationToken);
        return result.ValueKind == JsonValueKind.Array
            ? result.EnumerateArray().Select(update => update.Clone()).ToArray()
            : Array.Empty<JsonElement>();
    }

    private async Task HandleMessageAsync(
        string token,
        long ownerId,
        long chatId,
        string text,
        Uri endpoint,
        string model,
        string apiKey,
        IProgress<string> progress,
        CancellationToken cancellationToken)
    {
        if (text.Equals("/start", StringComparison.OrdinalIgnoreCase))
        {
            await SendMessageAsync(token, chatId, "Dictator for Windows is connected. Send me a message, or /new to start a fresh conversation.", cancellationToken);
            return;
        }

        if (text.Equals("/new", StringComparison.OrdinalIgnoreCase))
        {
            _agentClient.ResetConversation(ownerId);
            await SendMessageAsync(token, chatId, "Conversation cleared.", cancellationToken);
            return;
        }

        progress.Report("Processing a message from the configured owner.");
        try
        {
            var reply = await _agentClient.SendAsync(ownerId, text, endpoint, model, apiKey, cancellationToken);
            foreach (var part in SplitTelegramMessage(reply))
            {
                await SendMessageAsync(token, chatId, part, cancellationToken);
            }

            progress.Report("Reply sent.");
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception exception) when (exception is HttpRequestException or AgentRequestException or TaskCanceledException)
        {
            progress.Report("AI request failed: " + exception.Message);
            await SendMessageAsync(token, chatId, "The AI service could not complete this request. Check the endpoint, model, and API key on the PC.", cancellationToken);
        }
    }

    private async Task SendMessageAsync(string token, long chatId, string text, CancellationToken cancellationToken)
    {
        await CallTelegramApiAsync(
            token,
            "sendMessage",
            new { chat_id = chatId, text },
            30,
            cancellationToken);
    }

    private async Task<JsonElement> CallTelegramApiAsync(
        string token,
        string method,
        object payload,
        int timeoutSeconds,
        CancellationToken cancellationToken)
    {
        using var requestTimeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        requestTimeout.CancelAfter(TimeSpan.FromSeconds(Math.Max(10, timeoutSeconds)));

        using var request = new HttpRequestMessage(HttpMethod.Post, $"https://api.telegram.org/bot{token}/{method}")
        {
            Content = JsonContent.Create(payload)
        };

        using var response = await _httpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, requestTimeout.Token);
        await using var bodyStream = await response.Content.ReadAsStreamAsync(requestTimeout.Token);
        using var document = await JsonDocument.ParseAsync(bodyStream, cancellationToken: requestTimeout.Token);
        var root = document.RootElement;
        var ok = root.TryGetProperty("ok", out var okElement) && okElement.ValueKind == JsonValueKind.True;
        if (!response.IsSuccessStatusCode || !ok)
        {
            var code = root.TryGetProperty("error_code", out var codeElement) && codeElement.TryGetInt32(out var parsedCode)
                ? parsedCode
                : (int)response.StatusCode;
            throw new TelegramApiException(code);
        }

        return root.TryGetProperty("result", out var result) ? result.Clone() : default;
    }

    private static bool TryReadOwnerMessage(JsonElement update, long ownerId, out long chatId, out string text)
    {
        chatId = 0;
        text = string.Empty;
        if (!update.TryGetProperty("message", out var message) ||
            !message.TryGetProperty("from", out var sender) ||
            !sender.TryGetProperty("id", out var senderId) ||
            !senderId.TryGetInt64(out var parsedSenderId) ||
            parsedSenderId != ownerId ||
            !message.TryGetProperty("chat", out var chat) ||
            !chat.TryGetProperty("type", out var chatType) ||
            chatType.GetString() != "private" ||
            !chat.TryGetProperty("id", out var chatIdElement) ||
            !chatIdElement.TryGetInt64(out chatId) ||
            chatId != ownerId ||
            !message.TryGetProperty("text", out var textElement))
        {
            return false;
        }

        text = textElement.GetString() ?? string.Empty;
        return !string.IsNullOrWhiteSpace(text);
    }

    private static IEnumerable<string> SplitTelegramMessage(string text)
    {
        const int maxLength = 4000;
        var part = new StringBuilder(maxLength);
        foreach (var rune in text.EnumerateRunes())
        {
            var value = rune.ToString();
            if (part.Length + value.Length > maxLength && part.Length > 0)
            {
                yield return part.ToString();
                part.Clear();
            }

            part.Append(value);
        }

        if (part.Length > 0)
        {
            yield return part.ToString();
        }
    }

    public void Dispose()
    {
        _httpClient.Dispose();
        _agentClient.Dispose();
    }

    private sealed class TelegramApiException(int errorCode) : Exception(FormatMessage(errorCode))
    {
        public bool IsTransient => errorCode == 429 || errorCode >= 500;

        private static string FormatMessage(int code) => code switch
        {
            401 => "Telegram rejected the bot token.",
            409 => "Telegram polling conflict. Stop the other bot process or remove its webhook.",
            429 => "Telegram rate limit reached.",
            >= 500 => "Telegram is temporarily unavailable.",
            _ => $"Telegram API request failed (error {code})."
        };
    }
}
