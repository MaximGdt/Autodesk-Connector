using System.Globalization;
using System.IO.Compression;
using System.Text;

namespace AutocadMcp.Core.Audit;

/// <summary>
/// The connector's journal, in %LOCALAPPDATA%\AutocadMcp\logs:
///   audit-YYYYMMDD.jsonl   one JSON line per request (plugin): when, which tool, how big, result, how long,
///                          and the first <see cref="MaxPreviewChars"/> characters of the request;
///   plugin-YYYYMMDD.log    what the AutoCAD plugin did: start, environment, every request, errors with
///                          stack traces, and every FAILED request in full (up to <see cref="MaxFullRequestChars"/>);
///   server-YYYYMMDD.log    the same for the Claude side (autocad-mcp-server.exe);
///   install-*.log          the installer's own log (copied there by the installer, not by this class).
/// Each process writes only its own files (source = "plugin" or "server"), so they never fight over a file.
/// This is the ONLY class allowed to write files directly (checked by SecurityTests, docs/SECURITY.md S5):
/// it writes only into its folder, plus the archive that the person's MCPLOG command puts on the desktop.
/// It never deletes anything: a day's file stops growing at <see cref="MaxFileBytes"/> instead.
/// Logging must never break drawing, so all I/O errors are swallowed.
/// </summary>
public sealed class AuditLog
{
    public const int MaxPreviewChars = 500;
    public const int MaxFullRequestChars = 2 * 1024 * 1024;
    public const long MaxFileBytes = 20L * 1024 * 1024;
    public const int ArchiveDays = 7;

    private readonly string _folder;
    private readonly string _source;
    private readonly long _maxFileBytes;
    private readonly object _gate = new();
    private readonly HashSet<string> _capped = new(StringComparer.OrdinalIgnoreCase);

    public AuditLog(string folder, string source = "plugin", long maxFileBytes = MaxFileBytes)
    {
        _folder = folder;
        _source = source;
        _maxFileBytes = maxFileBytes;
    }

    public string Folder => _folder;

    public string Source => _source;

    public static AuditLog ForCurrentUser(string source) =>
        new(Path.Combine(Settings.ConnectorSettings.AppDataFolder(), "logs"), source);

    /// <summary>One request in audit-YYYYMMDD.jsonl.</summary>
    public void Write(AuditEntry entry)
    {
        var line = JsonWire.Serialize(entry with { ArgsPreview = Truncate(entry.ArgsPreview) });
        Append($"audit-{entry.Timestamp:yyyyMMdd}.jsonl", line);
    }

    public void Info(string message) => Event("INFO", message, null);

    public void Warn(string message, Exception? exception = null) => Event("WARN", message, exception);

    public void Error(string message, Exception? exception = null) => Event("ERROR", message, exception);

    /// <summary>A request that failed, written in full so the developer can repeat it.</summary>
    public void FailedRequest(string requestId, string tool, string? errorCode, string? errorMessage, string? requestJson)
    {
        var json = requestJson ?? "";
        var body = json.Length <= MaxFullRequestChars
            ? json
            : json[..MaxFullRequestChars] + $"\n… обрезано: запрос {json.Length} знаков, в журнале первые {MaxFullRequestChars}";
        Event("ERROR", $"Запрос {requestId} ({tool}) не выполнен: {errorCode} — {errorMessage}\nЗапрос целиком ({json.Length} знаков):\n{body}", null);
    }

    /// <summary>
    /// Packs the last <see cref="ArchiveDays"/> days of the journal (both sides and the installer),
    /// the settings file and a summary into one ZIP for the developer. Only the person runs this
    /// (command MCPLOG); nothing in the journal folder is changed or deleted.
    /// </summary>
    /// <returns>The path of the archive, or null if it could not be made (see <paramref name="error"/>).</returns>
    public string? CreateArchive(string destinationFolder, string summary, out string? error)
    {
        error = null;
        try
        {
            lock (_gate)
            {
                Directory.CreateDirectory(destinationFolder);
                var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
                var path = Path.Combine(destinationFolder, $"AutocadMcp-logs-{stamp}.zip");
                for (var i = 2; File.Exists(path); i++)
                {
                    path = Path.Combine(destinationFolder, $"AutocadMcp-logs-{stamp}-{i}.zip");
                }

                var since = DateTime.Now.Date.AddDays(-(ArchiveDays - 1));
                using var stream = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                using var zip = new ZipArchive(stream, ZipArchiveMode.Create);

                AddText(zip, "summary.txt", summary);
                if (Directory.Exists(_folder))
                {
                    var files = Directory.EnumerateFiles(_folder)
                        .Where(f => !f.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
                        .Where(f => File.GetLastWriteTime(f) >= since)
                        .OrderBy(f => f, StringComparer.OrdinalIgnoreCase);
                    foreach (var file in files)
                    {
                        AddFile(zip, Path.GetFileName(file), file);
                    }
                }

                var settings = Path.Combine(Path.GetDirectoryName(_folder) ?? _folder, "settings.json");
                if (File.Exists(settings))
                {
                    AddFile(zip, "settings.json", settings);
                }

                return path;
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            error = ex.Message;
            Warn("Не удалось собрать архив журналов", ex);
            return null;
        }
    }

    public static string Truncate(string? text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return "";
        }

        return text.Length <= MaxPreviewChars ? text : text[..MaxPreviewChars] + "…";
    }

    private void Event(string level, string message, Exception? exception)
    {
        var now = DateTimeOffset.Now;
        var text = new StringBuilder()
            .Append(now.ToString("yyyy-MM-dd HH:mm:ss.fff zzz", CultureInfo.InvariantCulture))
            .Append(' ')
            .Append(level.PadRight(5))
            .Append(' ')
            .Append(Indent(message));
        if (exception is not null)
        {
            // Type, message, inner exceptions and the stack trace: what the developer needs to find the line.
            text.Append("\n    ").Append(Indent(exception.ToString()));
        }

        Append($"{_source}-{now:yyyyMMdd}.log", text.ToString());
    }

    private static string Indent(string text) => text.Replace("\r\n", "\n").Replace("\n", "\n    ");

    private void Append(string fileName, string text)
    {
        try
        {
            lock (_gate)
            {
                Directory.CreateDirectory(_folder);
                var path = Path.Combine(_folder, fileName);
                var info = new FileInfo(path);
                if (info.Exists && info.Length >= _maxFileBytes)
                {
                    if (_capped.Add(fileName))
                    {
                        File.AppendAllText(path,
                            $"--- Журнал за день достиг {_maxFileBytes / (1024 * 1024)} МБ, дальше записи за этот день не пишутся ---" + Environment.NewLine,
                            Encoding.UTF8);
                    }

                    return;
                }

                File.AppendAllText(path, text + Environment.NewLine, Encoding.UTF8);
            }
        }
        catch (IOException)
        {
            // Logging must never stop the drawing.
        }
        catch (UnauthorizedAccessException)
        {
        }
    }

    private static void AddText(ZipArchive zip, string name, string text)
    {
        using var writer = new StreamWriter(zip.CreateEntry(name, CompressionLevel.Optimal).Open(), new UTF8Encoding(true));
        writer.Write(text);
    }

    private static void AddFile(ZipArchive zip, string name, string path)
    {
        // The other side may be writing its journal right now: read without locking it.
        using var source = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var target = zip.CreateEntry(name, CompressionLevel.Optimal).Open();
        source.CopyTo(target);
    }
}

public sealed record AuditEntry(
    DateTimeOffset Timestamp,
    string RequestId,
    string Tool,
    bool Ok,
    string? ErrorCode,
    long DurationMs,
    int ArgsBytes,
    string? ArgsPreview);
