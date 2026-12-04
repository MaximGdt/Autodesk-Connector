using System.IO.Compression;
using AutocadMcp.Core.Audit;

namespace AutocadMcp.Core.Tests;

/// <summary>
/// The journal must tell the developer what happened (errors with stack traces, failed requests in full),
/// stay within its size, and pack itself for sending without changing or deleting anything.
/// </summary>
public class JournalTests
{
    private static string Today(string source) => $"{source}-{DateTimeOffset.Now:yyyyMMdd}.log";

    private static void Fail() => throw new InvalidOperationException("сломалось");

    [Fact]
    public void Error_WritesReadableLine_WithExceptionTypeAndStackTrace()
    {
        var dir = Directory.CreateTempSubdirectory();
        var log = new AuditLog(dir.FullName, "plugin");
        try
        {
            Fail();
        }
        catch (InvalidOperationException ex)
        {
            log.Error("Канал не открылся", ex);
        }

        var text = File.ReadAllText(Path.Combine(dir.FullName, Today("plugin")));
        Assert.Contains("ERROR", text);
        Assert.Contains("Канал не открылся", text);
        Assert.Contains("System.InvalidOperationException: сломалось", text);
        Assert.Contains(nameof(Fail), text);
    }

    [Fact]
    public void PluginAndServer_WriteSeparateFiles()
    {
        var dir = Directory.CreateTempSubdirectory();
        new AuditLog(dir.FullName, "plugin").Info("из AutoCAD");
        new AuditLog(dir.FullName, "server").Info("из Claude");

        Assert.Contains("из AutoCAD", File.ReadAllText(Path.Combine(dir.FullName, Today("plugin"))));
        Assert.Contains("из Claude", File.ReadAllText(Path.Combine(dir.FullName, Today("server"))));
        Assert.DoesNotContain("из Claude", File.ReadAllText(Path.Combine(dir.FullName, Today("plugin"))));
    }

    [Fact]
    public void FailedRequest_IsWrittenInFull_AndCutOnlyAboveTheLimit()
    {
        var dir = Directory.CreateTempSubdirectory();
        var log = new AuditLog(dir.FullName, "plugin");
        var request = "{\"tool\":\"build_drawing\",\"text\":\"" + new string('a', 10_000) + "Конец\"}";
        log.FailedRequest("r1", "build_drawing", "validation_failed", "плохие точки", request);
        log.FailedRequest("r2", "build_drawing", "internal", "сбой", new string('Q', AuditLog.MaxFullRequestChars + 10));

        // Ordinal search only: culture-aware search over megabytes is far too slow.
        var text = File.ReadAllText(Path.Combine(dir.FullName, Today("plugin")));
        Assert.True(text.Contains(request, StringComparison.Ordinal), "короткий запрос должен быть целиком");
        Assert.True(text.Contains("validation_failed — плохие точки", StringComparison.Ordinal));
        Assert.True(text.Contains("обрезано", StringComparison.Ordinal));

        var first = text.IndexOf('Q', StringComparison.Ordinal);
        var run = 0;
        while (first + run < text.Length && text[first + run] == 'Q')
        {
            run++;
        }

        Assert.Equal(AuditLog.MaxFullRequestChars, run);
    }

    [Fact]
    public void DayFile_StopsGrowingAtTheCap_WithOneNotice()
    {
        var dir = Directory.CreateTempSubdirectory();
        var log = new AuditLog(dir.FullName, "server", maxFileBytes: 2_000);
        for (var i = 0; i < 100; i++)
        {
            log.Info(new string('x', 100) + i);
        }

        var path = Path.Combine(dir.FullName, Today("server"));
        var text = File.ReadAllText(path);
        Assert.InRange(new FileInfo(path).Length, 2_000, 2_600);
        Assert.Single(text.Split('\n'), l => l.Contains("дальше записи за этот день не пишутся"));
    }

    [Fact]
    public void Archive_HasSummaryRecentLogsAndSettings_AndChangesNothing()
    {
        var root = Directory.CreateTempSubdirectory();
        var logs = Path.Combine(root.FullName, "logs");
        var log = new AuditLog(logs, "plugin");
        log.Info("сегодня");
        var old = Path.Combine(logs, "plugin-20200101.log");
        File.WriteAllText(old, "старое");
        File.SetLastWriteTime(old, DateTime.Now.AddDays(-30));
        File.WriteAllText(Path.Combine(root.FullName, "settings.json"), "{\"maxEntities\": 100}");
        var before = Snapshot(logs);

        var path = log.CreateArchive(Path.Combine(root.FullName, "desktop"), "Сводка: коннектор работает", out var error);

        Assert.Null(error);
        Assert.NotNull(path);
        using (var zip = ZipFile.OpenRead(path!))
        {
            var names = zip.Entries.Select(e => e.FullName).ToList();
            Assert.Contains("summary.txt", names);
            Assert.Contains(Today("plugin"), names);
            Assert.Contains("settings.json", names);
            Assert.DoesNotContain("plugin-20200101.log", names);
            using var reader = new StreamReader(zip.GetEntry("summary.txt")!.Open());
            Assert.Contains("Сводка: коннектор работает", reader.ReadToEnd());
        }

        Assert.Equal(before, Snapshot(logs));
    }

    [Fact]
    public void Archive_TwiceInARow_MakesTwoFiles()
    {
        var root = Directory.CreateTempSubdirectory();
        var log = new AuditLog(Path.Combine(root.FullName, "logs"), "plugin");
        log.Info("строка");
        var desktop = Path.Combine(root.FullName, "desktop");

        var first = log.CreateArchive(desktop, "1", out _);
        var second = log.CreateArchive(desktop, "2", out _);

        Assert.NotNull(first);
        Assert.NotNull(second);
        Assert.NotEqual(first, second);
        Assert.Equal(2, Directory.GetFiles(desktop, "*.zip").Length);
    }

    [Fact]
    public void Archive_ReportsWhyItFailed_AndDoesNotThrow()
    {
        var file = Path.GetTempFileName(); // a FILE where the desktop folder is expected
        var log = new AuditLog(Directory.CreateTempSubdirectory().FullName, "plugin");

        var path = log.CreateArchive(file, "сводка", out var error);

        Assert.Null(path);
        Assert.False(string.IsNullOrEmpty(error));
    }

    [Fact]
    public void EnvironmentInfo_NamesVersionUserAndAdminRights()
    {
        var text = EnvironmentInfo.Describe("Тест", new Version(1, 2, 3, 4));

        Assert.Contains("Тест: версия 1.2.3.4", text);
        Assert.Contains(Environment.UserName, text);
        Assert.Contains("Запущен от имени администратора: ", text);
        Assert.Contains("Канал связи: AutocadMcp.", text);
    }

    private static List<(string Name, string Text)> Snapshot(string folder) =>
        Directory.GetFiles(folder).OrderBy(f => f).Select(f => (Path.GetFileName(f), File.ReadAllText(f))).ToList();
}
