using AutocadMcp.Core.Audit;
using Autodesk.AutoCAD.Runtime;

namespace AutocadMcp.Plugin;

/// <summary>
/// Commands a person types in AutoCAD. MCPSTOP is the emergency switch:
/// Claude loses access immediately, until MCPSTART or the next AutoCAD start.
/// MCPLOG packs the journals into an archive on the desktop for the developer.
/// </summary>
public sealed class Commands
{
    [CommandMethod("MCPSTATUS")]
    public void Status()
    {
        PluginApp.Write("\n[Claude] " + StatusText().Replace("\n", "\n  ") + "\n");
    }

    [CommandMethod("MCPSTOP")]
    public void Stop()
    {
        PluginApp.Audit?.Info("Человек выключил коннектор командой MCPSTOP.");
        PluginApp.Host?.Stop();
        PluginApp.Write("\n[Claude] Коннектор ВЫКЛЮЧЕН. Claude больше не может менять чертёж. Включить снова: MCPSTART.\n");
    }

    [CommandMethod("MCPSTART")]
    public void Start()
    {
        PluginApp.Audit?.Info("Человек включил коннектор командой MCPSTART.");
        var host = PluginApp.Host;
        host?.Start();
        PluginApp.Write(host is { IsRunning: true }
            ? "\n[Claude] Коннектор включён.\n"
            : $"\n[Claude] Коннектор не включился: {host?.LastError ?? "надстройка не загружена"}\n");
    }

    /// <summary>
    /// Packs the journals of the last days into one archive on the desktop, for the developer.
    /// Only a person can run this: Claude has no tool for it.
    /// </summary>
    [CommandMethod("MCPLOG")]
    public void Log()
    {
        var audit = PluginApp.Audit;
        if (audit is null)
        {
            PluginApp.Write("\n[Claude] Журнал недоступен: надстройка не загрузилась. Открой папку журналов из меню Пуск: «AutoCAD MCP → Журналы коннектора».\n");
            return;
        }

        audit.Info("Человек собирает архив журналов командой MCPLOG.");
        var desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
        var target = string.IsNullOrEmpty(desktop) ? audit.Folder : desktop;
        var summary = StatusText() + "\n\n" + EnvironmentInfo.Describe("Надстройка AutoCAD", typeof(Commands).Assembly.GetName().Version) + "\n" + PluginApp.AutocadVersion();
        var archive = audit.CreateArchive(target, summary, out var error);

        PluginApp.Write(archive is null
            ? $"\n[Claude] Архив собрать не удалось: {error}\n  Пришли разработчику папку журналов целиком: {audit.Folder}\n"
            : $"\n[Claude] Архив с журналами готов: {archive}" +
              $"\n  Пришли этот файл разработчику. Внутри журналы за {AuditLog.ArchiveDays} дн.: запросы Claude, ошибки, версии программ." +
              "\n  В журнале есть начала запросов (тексты и имена слоёв с чертежа) и имена файлов DWG." +
              $"\n  Папка журналов: {audit.Folder}\n");
    }

    private static string StatusText()
    {
        var host = PluginApp.Host;
        var state = host is { IsRunning: true } ? "РАБОТАЕТ (Claude может подключиться)" : "ВЫКЛЮЧЕН";
        return $"Коннектор: {state}" +
            $"\nВерсия: {typeof(Commands).Assembly.GetName().Version}" +
            $"\nКанал: {host?.PipeName}" +
            $"\nЗапросов с запуска: {host?.RequestCount ?? 0}" +
            $"\nПоследняя ошибка: {host?.LastError ?? "нет"}" +
            $"\nAutoCAD запущен от имени администратора: {EnvironmentInfo.Elevation()}" +
            $"\nПапка сохранения DWG: {PluginApp.Settings.OutputFolder}" +
            $"\nЖурналы: {PluginApp.Audit?.Folder} (собрать архив: MCPLOG)" +
            (PluginApp.SettingsWarning is null ? "" : $"\nНастройки: {PluginApp.SettingsWarning}");
    }
}
