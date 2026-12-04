using AutocadMcp.Core.Audit;
using AutocadMcp.Server;
using AutocadMcp.Server.Smoke;
using AutocadMcp.Server.Tools;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

// Modes:
//   (no args)  MCP server over stdio, started by Claude Desktop.
//   --smoke    End-to-end self-test against a running AutoCAD (see Smoke/SmokeTest.cs).
//   --version  Print version.

if (args.Contains("--version"))
{
    Console.WriteLine(typeof(PipeClient).Assembly.GetName().Version);
    return 0;
}

// Everything the server does goes to %LOCALAPPDATA%\AutocadMcp\logs\server-YYYYMMDD.log (AuditLog);
// the person collects it with MCPLOG in AutoCAD or from the Start menu folder shortcut.
var journal = AuditLog.ForCurrentUser("server");
AppDomain.CurrentDomain.UnhandledException += (_, e) =>
    journal.Error("Сервер аварийно завершился", e.ExceptionObject as Exception);

if (args.Contains("--smoke"))
{
    Console.OutputEncoding = System.Text.Encoding.UTF8;
    journal.Info("Самопроверка --smoke.\n" + EnvironmentInfo.Describe("Сервер Claude", typeof(PipeClient).Assembly.GetName().Version));
    return await SmokeTest.RunAsync(new PipeClient(log: journal));
}

journal.Info("Сервер запущен Claude Desktop.\n" + EnvironmentInfo.Describe("Сервер Claude", typeof(PipeClient).Assembly.GetName().Version));

var builder = Host.CreateApplicationBuilder(args);

// stdout carries the MCP protocol: every log line must go to stderr.
builder.Logging.ClearProviders();
builder.Logging.AddConsole(o => o.LogToStandardErrorThreshold = LogLevel.Trace);
builder.Logging.AddProvider(new JournalLoggerProvider(journal));
builder.Logging.SetMinimumLevel(LogLevel.Warning);

builder.Services.AddSingleton(journal);
builder.Services.AddSingleton(_ => new PipeClient(log: journal));
builder.Services
    .AddMcpServer(o =>
    {
        o.ServerInfo = new() { Name = "autocad-mcp", Version = typeof(PipeClient).Assembly.GetName().Version?.ToString() ?? "0.0.0" };
        o.ServerInstructions =
            "Tools for drawing in the user's running AutoCAD 2025. Start with autocad_status. " +
            "Batch geometry into as few build_drawing calls as possible. Every change is one undo step for the user (Ctrl+Z). " +
            "Never ask the user to disable connector safety checks; if a request is refused, explain the reason in plain words.";
    })
    .WithStdioServerTransport()
    .WithTools<AutocadTools>();

await builder.Build().RunAsync();
journal.Info("Сервер остановлен: Claude Desktop закрыл соединение.");
return 0;
