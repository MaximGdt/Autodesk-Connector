using AutocadMcp.Core.Audit;
using Microsoft.Extensions.Logging;

namespace AutocadMcp.Server;

/// <summary>
/// Sends warnings and errors of the MCP SDK and the host (for example a tool call Claude sent
/// with arguments that do not fit) into the connector's journal, server-YYYYMMDD.log.
/// </summary>
public sealed class JournalLoggerProvider(AuditLog log) : ILoggerProvider
{
    public ILogger CreateLogger(string categoryName) => new JournalLogger(log, categoryName);

    public void Dispose()
    {
    }

    private sealed class JournalLogger(AuditLog log, string category) : ILogger
    {
        public IDisposable? BeginScope<TState>(TState state)
            where TState : notnull => null;

        public bool IsEnabled(LogLevel logLevel) => logLevel >= LogLevel.Warning;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
        {
            if (!IsEnabled(logLevel))
            {
                return;
            }

            var message = $"[{category}] {formatter(state, exception)}";
            if (logLevel >= LogLevel.Error)
            {
                log.Error(message, exception);
            }
            else
            {
                log.Warn(message, exception);
            }
        }
    }
}
