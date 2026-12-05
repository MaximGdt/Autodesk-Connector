using System.Security.Principal;
using AutocadMcp.Core.Protocol;

namespace AutocadMcp.Core.Audit;

/// <summary>
/// Facts about this computer and process that explain most "it does not connect" cases:
/// versions, Windows user, the pipe name and whether the process runs as administrator
/// (AutoCAD and Claude Desktop must both run with the same rights, see docs/TROUBLESHOOTING.md).
/// Reads only; written to the journal at start and into the summary of the MCPLOG archive.
/// </summary>
public static class EnvironmentInfo
{
    public static string Describe(string component, Version? version) =>
        string.Join("\n",
            $"{component}: версия {version}",
            $"Windows: {Environment.OSVersion.VersionString}, {Bits(Environment.Is64BitOperatingSystem)}, процесс {Bits(Environment.Is64BitProcess)}, .NET {Environment.Version}",
            $"Пользователь Windows: {Environment.UserDomainName}\\{Environment.UserName}",
            $"Запущен от имени администратора: {Elevation()}",
            $"Канал связи: {PipeNames.ForCurrentUser()}");

    /// <summary>"да" / "нет" / why it is unknown. With UAC on, "да" means this process was started elevated.</summary>
    public static string Elevation()
    {
        if (!OperatingSystem.IsWindows())
        {
            return "неизвестно (не Windows)";
        }

        try
        {
            using var identity = WindowsIdentity.GetCurrent();
            return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator)
                ? "ДА — запускай AutoCAD и Claude Desktop обычным способом: если у них разные права, они не свяжутся"
                : "нет";
        }
        catch (SystemException ex)
        {
            return $"неизвестно ({ex.GetType().Name})";
        }
    }

    private static string Bits(bool is64) => is64 ? "64 бит" : "32 бит";
}
