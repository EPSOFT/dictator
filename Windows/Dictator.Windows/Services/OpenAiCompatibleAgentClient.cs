using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

namespace Dictator.Windows.Services;

internal sealed class OpenAiCompatibleAgentClient : IDisposable
{
    private const int MaxHistoryMessages = 20;
    private readonly HttpClient _httpClient = new()
    {
        Timeout = TimeSpan.FromMinutes(2)
    };
    private readonly Dictionary<long, List<ChatMessage>> _conversations = [];

    public async Task<string> SendAsync(
        long conversationId,
        string text,
        Uri endpoint,
        string model,
        string apiKey,
        CancellationToken cancellationToken)
    {
        if (!_conversations.TryGetValue(conversationId, out var history))
        {
            history = [];
            _conversations[conversationId] = history;
        }

        var messages = history
            .Select(message => new { role = message.Role, content = message.Content })
            .Append(new { role = "user", content = text })
            .ToArray();

        using var request = new HttpRequestMessage(HttpMethod.Post, endpoint)
        {
            Content = JsonContent.Create(new
            {
                model,
                messages,
                stream = false
            })
        };

        if (!string.IsNullOrWhiteSpace(apiKey))
        {
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey.Trim());
        }

        using var response = await _httpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
        if (!response.IsSuccessStatusCode)
        {
            throw new AgentRequestException($"AI endpoint returned HTTP {(int)response.StatusCode}.");
        }

        await using var responseStream = await response.Content.ReadAsStreamAsync(cancellationToken);
        using var document = await JsonDocument.ParseAsync(responseStream, cancellationToken: cancellationToken);
        if (!document.RootElement.TryGetProperty("choices", out var choices) ||
            choices.ValueKind != JsonValueKind.Array ||
            choices.GetArrayLength() == 0 ||
            !choices[0].TryGetProperty("message", out var message) ||
            !message.TryGetProperty("content", out var content) ||
            content.ValueKind != JsonValueKind.String)
        {
            throw new AgentRequestException("AI endpoint returned an unsupported response format.");
        }

        var reply = content.GetString()?.Trim();
        if (string.IsNullOrEmpty(reply))
        {
            throw new AgentRequestException("AI endpoint returned an empty reply.");
        }

        history.Add(new ChatMessage("user", text));
        history.Add(new ChatMessage("assistant", reply));
        if (history.Count > MaxHistoryMessages)
        {
            history.RemoveRange(0, history.Count - MaxHistoryMessages);
        }

        return reply;
    }

    public void ResetConversation(long conversationId)
    {
        _conversations.Remove(conversationId);
    }

    public void Dispose()
    {
        _httpClient.Dispose();
    }

    private sealed record ChatMessage(string Role, string Content);
}

internal sealed class AgentRequestException(string message) : Exception(message);
