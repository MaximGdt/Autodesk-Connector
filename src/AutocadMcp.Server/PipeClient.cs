using System.Diagnostics;
using System.IO.Pipes;
using System.Text.Json;
using AutocadMcp.Core;
using AutocadMcp.Core.Audit;
using AutocadMcp.Core.Protocol;
using AutocadMcp.Core.Settings;

namespace AutocadMcp.Server;

/// <summary>A failure reported by the plugin or by the connection, with a stable code.</summary>
public sealed class ConnectorException(string code, string message, Exception? inner = null) : Exception(message, inner)
{
    public string Code { get; } = code;
}

/// <summary>
/// Sends one request at a time to the AutoCAD plugin. Connects per request
/// (cheap for local pipes) so a restarted AutoCAD is picked up automatically.
/// Every call and every failure goes to the journal (server-YYYYMMDD.log) when a log is given.
/// </summary>
public sealed class PipeClient
{
    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(2);

    private readonly SemaphoreSlim _gate = new(1, 1);
    private readonly string _pipeName;
    private readonly TimeSpan _requestTimeout;
    private readonly AuditLog? _log;

    public PipeClient(string? pipeName = null, ConnectorSettings? settings = null, AuditLog? log = null)
    {
        _log = log;
        _pipeName = pipeName ?? PipeNames.ForCurrentUser();
        var s = settings ?? ConnectorSettings.Load(null, out _);
        // A little longer than the plugin's own timeout, so the plugin's answer wins.
        _requestTimeout = TimeSpan.FromSeconds(s.RequestTimeoutSeconds + 10);
    }

    public async Task<JsonElement> CallAsync(string tool, object? args, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        var sw = Stopwatch.StartNew();
        try
        {
            var result = await SendAsync(tool, args, ct).ConfigureAwait(false);
            _log?.Info($"{tool}: OK за {sw.ElapsedMilliseconds} мс");
            return result;
        }
        catch (ConnectorException ex)
        {
            _log?.Warn($"{tool}: {ex.Code} за {sw.ElapsedMilliseconds} мс — {ex.Message}", ex.InnerException);
            throw;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            _log?.Info($"{tool}: Claude отменил запрос через {sw.ElapsedMilliseconds} мс");
            throw;
        }
        catch (Exception ex)
        {
            _log?.Error($"{tool}: внутренняя ошибка на стороне Claude", ex);
            throw new ConnectorException(ErrorCodes.Internal,
                $"Внутренняя ошибка коннектора на стороне Claude ({ex.GetType().Name}). Подробности в журнале: команда MCPLOG в AutoCAD.", ex);
        }
        finally
        {
            _gate.Release();
        }
    }

    private async Task<JsonElement> SendAsync(string tool, object? args, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(_requestTimeout);

        await using var pipe = new NamedPipeClientStream(".", _pipeName, PipeDirection.InOut,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);

        try
        {
            await pipe.ConnectAsync(ConnectTimeout, timeout.Token).ConfigureAwait(false);
        }
        catch (TimeoutException ex)
        {
            throw new ConnectorException(ErrorCodes.NotConnected,
                "Нет связи с AutoCAD. Проверь: AutoCAD 2025 запущен, коннектор включён (команда MCPSTATUS в AutoCAD).", ex);
        }
        catch (UnauthorizedAccessException ex)
        {
            // CurrentUserOnly: Windows checks that the pipe's owner is this process's owner. An elevated process
            // owns its objects as "Administrators", so an elevated AutoCAD and a normal Claude Desktop (or the
            // other way round) refuse each other even under the same Windows user.
            throw new ConnectorException(ErrorCodes.NotConnected,
                "Windows не пустил к AutoCAD. Почти всегда причина — разные права: AutoCAD или Claude Desktop открыт «от имени администратора». " +
                "Закрой обе программы и запусти их обычным способом. " +
                $"Сторона Claude запущена от имени администратора: {EnvironmentInfo.Elevation()}. " +
                "В AutoCAD то же покажет команда MCPSTATUS.", ex);
        }

        var request = new PipeRequest(PipeRequest.CurrentProtocol, Guid.NewGuid().ToString("N"), tool,
            JsonWire.ToElement(args ?? new { }));

        try
        {
            await FrameCodec.WriteAsync(pipe, JsonWire.Serialize(request), timeout.Token).ConfigureAwait(false);
            var json = await FrameCodec.ReadAsync(pipe, timeout.Token).ConfigureAwait(false)
                ?? throw new ConnectorException(ErrorCodes.NotConnected, "AutoCAD закрыл соединение, не ответив.");

            var response = JsonWire.Deserialize<PipeResponse>(json)
                ?? throw new ConnectorException(ErrorCodes.BadRequest, "Пустой ответ от AutoCAD.");

            if (!response.Ok)
            {
                throw new ConnectorException(response.Error?.Code ?? ErrorCodes.Internal, response.Error?.Message ?? "Неизвестная ошибка.");
            }

            return response.Result ?? JsonWire.ToElement(new { });
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new ConnectorException(ErrorCodes.Timeout, "AutoCAD не ответил вовремя.");
        }
        catch (IOException ex)
        {
            throw new ConnectorException(ErrorCodes.NotConnected, $"Связь с AutoCAD оборвалась: {ex.Message}", ex);
        }
        catch (FrameException ex)
        {
            throw new ConnectorException(ErrorCodes.BadRequest, ex.Message, ex);
        }
    }
}
