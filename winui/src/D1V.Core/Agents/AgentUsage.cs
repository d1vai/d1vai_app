using System.Globalization;
using System.Text.Json;
using D1V.Core.Agents;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

/// <summary>How much of its plan each local agent has used, as the daemon's <c>usage.list</c> reports it (AgentUsage.swift).</summary>
public sealed partial record LocalAgentUsage(JsonElement Data) : IWire<LocalAgentUsage>
{
    public sealed record Window(string Label, double Used, string? Group = null, double? Left = null, double? Total = null)
    {
        /// <summary>The share used, 0 to 1; null when the provider sent something that is not a percentage.</summary>
        public double? Fraction => double.IsFinite(Used) && Used is >= 0 and <= 100 ? Used / 100 : null;

        /// <summary>A little use does not read as none.</summary>
        public string Percent => PercentText(Fraction);

        /// <summary>Which of a gauge's two dots stands for it.</summary>
        public string Title => Group is null ? Label : $"{Group} · {Label}";
    }

    /// <summary>What the agent recorded on this PC in the last 7 days, where its provider sets no limits.</summary>
    public sealed record WeekUsage(double Tokens, double Cost);

    public sealed record Provider(string Id, string Name, string Status, string Account, string[] Accounts, Window[] Windows)
    {
        /// <summary>The services it is signed in to, by its own ids (OpenCode works with any of them).</summary>
        public string[] Connected { get; init; } = [];
        public WeekUsage? Week { get; init; }
        /// <summary>Where the daemon found its command. A terminal's PATH may not have it.</summary>
        public string? CommandDir { get; init; }

        public bool IsInstalled => Status != "not_installed";
        /// <summary>It works, but there is no limit to show.</summary>
        public bool IsSignedIn => Status == "signed_in";

        /// <summary>The sign-in to offer wherever there is no usage to show. A missing agent is installed first.</summary>
        public AgentLogin? Login => Windows.Length == 0 && !IsSignedIn ? AgentLogins.Parse(Id) : null;

        /// <summary>
        /// It cannot answer until the user signs in. Usage that could not be read says nothing about
        /// that, so <c>unavailable</c> does not count; nor does <c>denied</c>, since the agents renew
        /// their own logins. CodeBuddy does not.
        /// </summary>
        public bool RequiresSignIn => Status is "not_installed" or "no_credentials" || (Id == "codebuddy" && Status == "denied");

        /// <summary>There is a login, but it did not get the usage.</summary>
        public bool NeedsNewLogin => Status is "denied" or "unavailable" or "rate_limited";
        /// <summary>The numbers are from before: the provider did not answer this time.</summary>
        public bool IsStale => Windows.Length > 0 && Status != "ok";

        /// <summary>Why there are no limits to show (a key of the Workbench's strings).</summary>
        public string ReasonKey => Status switch
        {
            "denied" => "AgentDenied",
            "not_installed" => "AgentMissing",
            "no_credentials" => "AgentAuth",
            "no_plan" => "AgentNoPlan",
            "rate_limited" => "AgentRateLimited",
            _ => "AgentUnavailable",
        };

        public string[] ConnectedNames => Connected
            .Select(id => id switch { "opencode" => "OpenCode", "opencode-go" => "OpenCode Go", _ => id }).ToArray();

        /// <summary>The rings, outside in: the longer limit around the shorter one, of the first group of models.</summary>
        public double?[] Rings => Windows.Where(w => w.Group == Windows[0].Group).Take(2).Reverse().Select(w => w.Fraction).ToArray();

        /// <summary>One line per group of models, when there is more than one: "Gemini: 5h 10%, 7d 40%".</summary>
        public string[] GroupLines
        {
            get
            {
                var groups = Windows.Select(w => w.Group).OfType<string>().Distinct().ToArray();
                if (groups.Length <= 1) return [];
                return groups.Select(g => $"{g}: {string.Join(", ", Windows.Where(w => w.Group == g).Select(w => $"{w.Label} {w.Percent}"))}").ToArray();
            }
        }
    }

    public static string PercentText(double? fraction)
    {
        if (fraction is not { } value) return "—";
        if (value is > 0 and < 0.005) return "<1%";
        return Math.Round(value * 100).ToString("0", CultureInfo.CurrentCulture) + "%";
    }

    /// <summary>The agents most people have, with two limits each: the usage card gives them a tile with large rings.</summary>
    private static readonly string[] Featured = ["claude", "codex"];

    public static Provider[] Tiles(IReadOnlyList<Provider> providers) =>
        Featured.Select(id => providers.FirstOrDefault(p => p.Id == id && p.IsInstalled)).OfType<Provider>().ToArray();

    /// <summary>The other installed agents. Missing ones are left to Settings.</summary>
    public static Provider[] Rows(IReadOnlyList<Provider> providers) =>
        providers.Where(p => p.IsInstalled && !Featured.Contains(p.Id)).ToArray();

    /// <summary>
    /// The agent behind a model provider when its models cannot be used until the user signs in: it
    /// says so, or its login was refused and all it lists is a default.
    /// </summary>
    public static Provider? SignedOut(LocalModelProvider provider, IReadOnlyList<Provider> agents)
    {
        if (provider.Kind != LocalProviderKind.Agent) return null;
        var agent = agents.FirstOrDefault(a => "agent:" + a.Id == provider.Id);
        if (agent is null || agent.Windows.Length > 0) return null;
        var onlyDefault = provider.Models.All(m => m.Id == "default");
        return agent.RequiresSignIn || (agent.Status == "denied" && onlyDefault) ? agent : null;
    }

    public static LocalAgentUsage Read(JsonElement e) => new(e.Clone());
    public void Write(Utf8JsonWriter w) => Data.WriteTo(w);

    public IEnumerable<Provider> Providers => Data.GetProperty("providers").EnumerateArray().Select(p =>
        new Provider(p.Str("id"), p.Str("name"), p.Str("status"), p.Str("account"),
            p.GetProperty("accounts").EnumerateArray().Select(a => a.GetString()!).ToArray(),
            p.GetProperty("windows").EnumerateArray().Select(w => new Window(w.Str("label"), w.GetProperty("used").GetDouble(),
                Text(w, "group"), Number(w, "left"), Number(w, "total"))).ToArray())
        {
            Connected = p.TryGetProperty("connected", out var c) && c.ValueKind == JsonValueKind.Array
                ? c.EnumerateArray().Select(a => a.GetString()).OfType<string>().ToArray() : [],
            Week = p.TryGetProperty("week", out var week) && week.ValueKind == JsonValueKind.Object
                && Number(week, "tokens") is { } tokens ? new WeekUsage(tokens, Number(week, "cost") ?? 0) : null,
            CommandDir = Text(p, "command_dir"),
        });

    private static string? Text(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private static double? Number(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;
}
