using System.Text.RegularExpressions;

namespace AutocadMcp.Core.Tests;

/// <summary>
/// The Claude skill in skill/autocad-drafting must stay uploadable to Claude and consistent:
/// folder name = skill name, short description, every reference file linked and present.
/// Limits follow Anthropic's skill rules (name: lowercase, digits, hyphens, max 64, no
/// "claude"/"anthropic"; description: the stricter 200-character limit of the claude.ai page).
/// </summary>
public class SkillPackageTests
{
    private const string SkillName = "autocad-drafting";

    private static readonly string Root = FindRoot();

    private static string SkillDir => Path.Combine(Root, "skill", SkillName);

    private static string FindRoot()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "AutocadMcp.sln")))
        {
            dir = dir.Parent;
        }

        return dir?.FullName ?? throw new InvalidOperationException("AutocadMcp.sln not found above the test binaries.");
    }

    private static (Dictionary<string, string> Front, string Body) ReadSkill()
    {
        var text = File.ReadAllText(Path.Combine(SkillDir, "SKILL.md")).Replace("\r\n", "\n");
        var match = Regex.Match(text, "^---\n(.*?)\n---\n(.*)$", RegexOptions.Singleline);
        Assert.True(match.Success, "SKILL.md должен начинаться с блока --- name/description ---");
        var front = match.Groups[1].Value.Split('\n')
            .Select(l => l.Split(':', 2))
            .Where(p => p.Length == 2)
            .ToDictionary(p => p[0].Trim(), p => p[1].Trim());
        return (front, match.Groups[2].Value);
    }

    [Fact]
    public void Name_MatchesFolder_AndFollowsTheRules()
    {
        var (front, _) = ReadSkill();
        Assert.True(front.TryGetValue("name", out var name), "нет поля name");
        Assert.Equal(SkillName, name);
        Assert.Matches("^[a-z0-9-]{1,64}$", name);
        Assert.DoesNotContain("claude", name);
        Assert.DoesNotContain("anthropic", name);
    }

    [Fact]
    public void Description_IsPresent_AndShort()
    {
        var (front, _) = ReadSkill();
        Assert.True(front.TryGetValue("description", out var description) && description.Length > 0, "нет поля description");
        Assert.True(description!.Length <= 200, $"description {description.Length} символов, максимум 200");
    }

    [Fact]
    public void Body_StaysSmall()
    {
        // The body loads into Claude's context every time the skill triggers; details belong in reference/.
        var (_, body) = ReadSkill();
        Assert.True(body.Length <= 10_000, $"тело SKILL.md {body.Length} символов, держим не больше 10 000");
    }

    [Fact]
    public void EveryReferenceFile_IsLinked_AndEveryLinkExists()
    {
        var (_, body) = ReadSkill();
        var linked = Regex.Matches(body, @"`(reference/[^`]+\.md)`").Select(m => m.Groups[1].Value).ToHashSet();
        var present = Directory.EnumerateFiles(Path.Combine(SkillDir, "reference"), "*.md")
            .Select(f => "reference/" + Path.GetFileName(f))
            .ToHashSet();

        Assert.True(linked.Count > 0, "SKILL.md не ссылается ни на один справочник");
        Assert.True(linked.SetEquals(present),
            $"Ссылки без файла: {string.Join(", ", linked.Except(present))}; файлы без ссылки: {string.Join(", ", present.Except(linked))}");
    }

    [Fact]
    public void WorkedExamples_PassTheConnectorsValidation()
    {
        // Every ```json block in reference/primery.md is a build_drawing spec: it must pass the same
        // validator the plugin uses, and its layers must exist in the layer scheme (reference/sloi.md).
        var examples = File.ReadAllText(Path.Combine(SkillDir, "reference", "primery.md")).Replace("\r\n", "\n");
        var layerScheme = File.ReadAllText(Path.Combine(SkillDir, "reference", "sloi.md"));
        var blocks = Regex.Matches(examples, "```json\n(.*?)\n```", RegexOptions.Singleline).Select(m => m.Groups[1].Value).ToList();
        Assert.NotEmpty(blocks);

        foreach (var json in blocks)
        {
            var spec = JsonWire.Deserialize<Model.DrawingSpec>(json);
            var errors = Model.SpecValidator.Validate(spec, Model.Limits.Default);
            Assert.True(errors.Count == 0, "Пример не проходит проверку коннектора:\n" + string.Join("\n", errors));

            var layers = (spec!.Layers ?? []).Select(l => l.Name).Concat(spec.Entities.Select(e => e.Layer).OfType<string>()).Distinct();
            var missing = layers.Where(l => !layerScheme.Contains($"| {l} |", StringComparison.Ordinal)).ToList();
            Assert.True(missing.Count == 0, "Слоёв из примера нет в reference/sloi.md: " + string.Join(", ", missing));
        }
    }

    [Fact]
    public void ToolsNamedInTheSkill_ExistInTheConnector()
    {
        // The skill must not teach Claude to call a tool the connector does not have.
        // Every `snake_case` name in the skill must be a real tool, a tool planned in docs/TOOLS.md,
        // or an error code the connector really returns (Protocol/Messages.cs).
        var text = string.Join("\n", Directory.EnumerateFiles(SkillDir, "*.md", SearchOption.AllDirectories).Select(File.ReadAllText));
        var errorCodes = typeof(Protocol.ErrorCodes).GetFields()
            .Where(f => f.IsLiteral)
            .Select(f => (string)f.GetRawConstantValue()!);
        var planned = new[] { "drawing_summary", "query_entities", "list_blocks", "modify_entities", "new_drawing", "create_layout" };
        var allowed = ToolNames.All.Concat(planned).Concat(errorCodes).ToHashSet(StringComparer.Ordinal);
        var unknown = Regex.Matches(text, "`([a-z]+(?:_[a-z]+)+)`")
            .Select(m => m.Groups[1].Value)
            .Where(n => !allowed.Contains(n))
            .Distinct()
            .ToList();
        Assert.True(unknown.Count == 0, "В навыке упомянуты инструменты или коды, которых нет в коннекторе: " + string.Join(", ", unknown));
    }
}
