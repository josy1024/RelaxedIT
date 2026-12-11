// RelaxedIT telemetry client for .NET apps (one file, no dependencies, netstandard2.0 / .NET Framework 4.6.2+ / .NET 6+).
// Copy this file into the app. Usage:
//
//   // at app start, only if the user / admin opted in:
//   RelaxedITTelemetry.Start("praxisrecorder", optIn: settings.TelemetryEnabled);
//   // after a job finished (optional):
//   RelaxedITTelemetry.Run("praxisrecorder", ok: true, optIn: settings.TelemetryEnabled,
//       counters: new Dictionary<string, int> { ["recordings"] = 3 });
//
// Rules (docs/spec-telemetry.md): fire and forget, 3 s timeout, every error is swallowed, never blocks the app.
// Sends: random install id (one per device), app name + version, .NET runtime, Windows build, optional counters.
// No hostname, no user name, no file paths. Env RELAXEDIT_TELEMETRY=0 (user or machine) always switches it off.
using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

public static class RelaxedITTelemetry
{
    public static string Endpoint = "https://api.relaxedit-telemetry.workers.dev/v1/event";

    private static readonly HttpClient Http = new HttpClient { Timeout = TimeSpan.FromSeconds(3) };
    private static readonly Regex CounterKey = new Regex("^[a-z][A-Za-z0-9]{0,31}$");

    /// <summary>Event "start": the app was started. Returns immediately.</summary>
    public static void Start(string app, bool optIn, string appVersion = null)
    {
        Send(app, optIn, appVersion, "start", null, null);
    }

    /// <summary>Event "run": a job of the app finished (ok = Done, else Error). Returns immediately.</summary>
    public static void Run(string app, bool ok, bool optIn, string appVersion = null, IDictionary<string, int> counters = null)
    {
        Send(app, optIn, appVersion, "run", ok ? "Done" : "Error", counters);
    }

    public static bool IsEnabled(bool optIn)
    {
        if (!optIn) return false;
        foreach (var target in new[] { EnvironmentVariableTarget.Process, EnvironmentVariableTarget.Machine })
        {
            var v = (Environment.GetEnvironmentVariable("RELAXEDIT_TELEMETRY", target) ?? "").Trim().ToLowerInvariant();
            if (v == "0" || v == "false" || v == "off" || v == "no") return false;
        }
        return true;
    }

    private static void Send(string app, bool optIn, string appVersion, string evt, string action, IDictionary<string, int> counters)
    {
        try
        {
            if (!IsEnabled(optIn)) return;
            var json = BuildJson(app, appVersion ?? DefaultVersion(), evt, action, counters);
            // fire and forget: the task is not awaited, errors end in the empty catch
            Task.Run(async () =>
            {
                try
                {
                    using (var content = new StringContent(json, Encoding.UTF8, "application/json"))
                    using (var resp = await Http.PostAsync(Endpoint, content).ConfigureAwait(false)) { }
                }
                catch { }
            });
        }
        catch { }
    }

    public static string BuildJson(string app, string appVersion, string evt, string action, IDictionary<string, int> counters)
    {
        var sb = new StringBuilder("{\"v\":1");
        Add(sb, "installId", GetInstallId());
        Add(sb, "app", (app ?? "").ToLowerInvariant());
        Add(sb, "appVersion", appVersion);
        Add(sb, "event", evt);
        Add(sb, "action", action);
        Add(sb, "runtime", ".NET " + Environment.Version.ToString(3));
        sb.Append(",\"os\":").Append(Environment.OSVersion.Version.Build);
        if (counters != null && counters.Count > 0)
        {
            sb.Append(",\"counters\":{");
            var first = true;
            foreach (var kv in counters)
            {
                if (!CounterKey.IsMatch(kv.Key) || kv.Value < 0) continue;
                if (!first) sb.Append(',');
                sb.Append('"').Append(kv.Key).Append("\":").Append(kv.Value);
                first = false;
            }
            sb.Append('}');
        }
        return sb.Append('}').ToString();
    }

    private static void Add(StringBuilder sb, string name, string value)
    {
        if (string.IsNullOrEmpty(value)) return;
        // only simple values go out (ids, names, versions): drop everything that would need escaping
        var clean = Regex.Replace(value, "[^0-9A-Za-z .+_-]", "");
        sb.Append(",\"").Append(name).Append("\":\"").Append(clean).Append('"');
    }

    private static string DefaultVersion()
    {
        var asm = Assembly.GetEntryAssembly();
        var v = asm == null ? null : asm.GetName().Version;
        return v == null ? null : v.ToString(3);
    }

    /// <summary>
    /// One random id per device, shared with the RelaxedIT PowerShell modules:
    /// C:\ProgramData\RelaxedIT\installid if it exists (written by RelaxedIT as SYSTEM),
    /// else %LOCALAPPDATA%\RelaxedIT\installid (created once).
    /// </summary>
    public static string GetInstallId()
    {
        var machine = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "RelaxedIT", "installid");
        var user = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "RelaxedIT", "installid");
        foreach (var path in new[] { machine, user })
        {
            try
            {
                if (File.Exists(path))
                {
                    Guid g;
                    if (Guid.TryParse(File.ReadAllText(path).Trim(), out g)) return g.ToString();
                }
            }
            catch { }
        }
        var id = Guid.NewGuid().ToString();
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(user));
            File.WriteAllText(user, id);
        }
        catch { }
        return id;
    }
}
