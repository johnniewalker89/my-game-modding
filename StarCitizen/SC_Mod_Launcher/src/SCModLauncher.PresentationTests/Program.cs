using System.Reflection;
using SCModLauncher;
using System.IO;
using System.IO.Compression;
using System.Runtime.CompilerServices;
using System.Text;
using System.Windows.Controls;

var owner = typeof(MainWindow);
var statusMethod = owner.GetMethod("GetPreflightStatus", BindingFlags.NonPublic | BindingFlags.Static)!;
void Check(string log, bool blocked, bool stale, bool fallback, bool requireGlobal = true)
{
    var status = statusMethod.Invoke(null, new object[] { log, requireGlobal })!;
    bool Read(string name) => (bool)status.GetType().GetProperty(name)!.GetValue(status)!;
    if (Read("HasBlockingFailure") != blocked || Read("HasCacheStale") != stale || Read("HasDataFallback") != fallback)
        throw new Exception("Incorrect actual GUI preflight status: " + log);
}
Check("global.ini: OK\nCache mining item passports: HIT; age: 1h", false, false, false);
Check("global.ini: OK\nSource Wiki item passports: FAIL; no LIVE data\nCache mining item passports: FALLBACK; age: 31d 9h; source version: 4.10.0", false, true, true);
Check("global.ini: OK\nCache mining item passports: FALLBACK; age: 1d", false, false, true);
Check("global.ini: OK\nCache mining data: STALE; age: 8d", false, true, false);
Check("global.ini: OK\nCache mining data: MISSING", true, false, false);
Check("global.ini: OK\nSource SCMDB data: FAIL", true, false, false);
Check("global.ini: MISSING\nCache mining data: HIT; age: 1h", false, false, false, false);
var aliases = owner.GetMethod("ExpandSavedOptionAliases", BindingFlags.NonPublic | BindingFlags.Static)!;
var choices = new Dictionary<string,string>
{
    ["variant:Arrowhead\u00C2 Sniper Rifle"] = "variant:Arrowhead Sniper Rifle",
    ["variant:P8-SC\u00C2 SMG"] = "variant:P8-SC SMG",
    ["armor:Lynx\u00C2"] = "armor:Lynx",
    ["armor:Oracle\u00C2"] = "armor:Oracle",
    ["exact:Hellion\u00C2\u00A0Scattergun"] = "exact:Hellion Scattergun",
    ["exact:F55 Shadowflux LMG"] = "variant:F55 LMG",
    ["armor:Monolith-Shadowflux"] = "armor:Monolith",
    ["exact:YellowJacket GT-210 Gatling"] = "weapon:GT Gatling",
    ["exact:Scorpion GT-215 Gatling"] = "weapon:GT Gatling",
    ["exact:Mantis GT-220 Gatling"] = "weapon:GT Gatling",
    ["armor:Arden-CL"] = "armor:Arden",
    ["armor:Arden-SL"] = "armor:Arden",
    ["armor:Aztalan Galena"] = "armor:Aztalan",
    ["armor:Aztalan Tamarack"] = "armor:Aztalan",
    ["exact:Coda Pistol (Modified)"] = "variant:Coda Pistol",
    ["variant:Salvo Esteban Frag Pistol"] = "variant:Salvo Frag Pistol"
};
foreach (var prefix in new[] { "craftFamily", "questCraftFamily" })
foreach (var pair in choices)
{
    var input = new[] { prefix + "|Category|Subcategory|" + pair.Key };
    var result = (IEnumerable<string>)aliases.Invoke(null, new object[] { input })!;
    if (!result.Contains(prefix + "|Category|Subcategory|" + pair.Value)) throw new Exception("GUI dropped saved choice: " + input[0]);
}
Console.WriteLine("PASS: compiled GUI fallback ages, source failure/missing states and saved choice migration");
foreach (var prefix in new[] { "craftFamily", "questCraftFamily" })
{
    var input = new[] { prefix + "|Корабельные орудия|Баллистика|exact:Thlilye Laser Gatling" };
    var result = (IEnumerable<string>)aliases.Invoke(null, new object[] { input })!;
    if (!result.Contains(prefix + "|Корабельные орудия|Энергетика|exact:Thlilye Laser Gatling"))
        throw new Exception("GUI dropped the moved laser weapon choice.");
}
Console.WriteLine("PASS: compiled GUI preserves the moved Thlilye choice in both modules");
foreach(var prefix in new[] { "craftFamily", "questCraftFamily" })
foreach(var key in new[] { "exact:BRVS Repeater", "exact:CVSA Cannon", "exact:Havoc Scattergun", "exact:Hellion Scattergun", "exact:Predator Scattergun" })
{
    var input = new[] { prefix + "|Корабельные орудия|Энергетика|" + key };
    var result = (IEnumerable<string>)aliases.Invoke(null, new object[] { input })!;
    if(!result.Contains(prefix + "|Корабельные орудия|Баллистика|" + key)) throw new Exception("GUI dropped moved ballistic choice.");
}
Console.WriteLine("PASS: compiled GUI preserves merged armor/pistols and moved ballistic choices");

Exception? menuFailure = null;
var menuThread = new Thread(() =>
{
    try
    {
        var window = (MainWindow)RuntimeHelpers.GetUninitializedObject(owner);
        owner.GetField("_rootPath", BindingFlags.NonPublic | BindingFlags.Instance)!.SetValue(window, @"C:\isolated\launcher");
        owner.GetField("LivePathBox", BindingFlags.NonPublic | BindingFlags.Instance)!.SetValue(window, new TextBox { Text = @"C:\isolated\LIVE" });
        var method = owner.GetMethod("BuildBackendArguments", BindingFlags.NonPublic | BindingFlags.Instance)!;
        var modeType = method.GetParameters()[0].ParameterType;
        var currentVersion = (string)owner.GetField("CurrentLauncherVersion", BindingFlags.NonPublic | BindingFlags.Static)!.GetRawConstantValue()!;
        foreach (var mode in new[] { "DryRun", "LiveApply", "Preflight", "CachePreflight", "WarmCache" })
        {
            var args = method.Invoke(window, new object?[] { Enum.Parse(modeType, mode), null })!.ToString()!;
            var shouldStamp = mode is "DryRun" or "LiveApply";
            if (args.Contains(" -LauncherVersion ") != shouldStamp || (shouldStamp && !args.Contains(" -LauncherVersion \"" + currentVersion + "\"")))
                throw new Exception("GUI passed an incorrect menu version for " + mode + ": " + args);
        }
        var patch = owner.GetMethod("PatchGameMenuVersionBytes", BindingFlags.NonPublic | BindingFlags.Static)!;
        var input = Encoding.UTF8.GetBytes("Frontend_PU_Version,P=SC Mod Launcher: 2.1.7 \\nРусификатор RuSC: 4.10.2-v128\r\n");
        var patched = (byte[])patch.Invoke(null, new object[] { input, "4.10.2-v128" })!;
        if (!Encoding.UTF8.GetString(patched).Contains("SC Mod Launcher: " + currentVersion + " \\nРусификатор RuSC: 4.10.2-v128"))
            throw new Exception("RuSC installation and apply use different menu versions.");
    }
    catch (Exception ex) { menuFailure = ex; }
});
menuThread.SetApartmentState(ApartmentState.STA);
menuThread.Start();
menuThread.Join();
if (menuFailure != null) throw new Exception("Compiled GUI menu version contract failed.", menuFailure);
Console.WriteLine("PASS: compiled GUI passes current menu version only to dry-run/apply and agrees with RuSC installation");

var familyCategory = owner.GetMethod("GetRecipeFamilyDisplayCategory", BindingFlags.NonPublic | BindingFlags.Static)!;
var familySubcategory = owner.GetMethod("GetRecipeFamilyDisplaySubcategory", BindingFlags.NonPublic | BindingFlags.Static)!;
var familyOrder = owner.GetMethod("GetRecipeFamilySubcategorySortKey", BindingFlags.NonPublic | BindingFlags.Static)!;
int GetFpsOrder(string name) => (int)familyOrder.Invoke(null, new object[] { "FPS-оружие", name })!;
var priorOrder = GetFpsOrder("Дробовики");
foreach (var (saved, label) in new[] { ("Оптика", "Прицелы"), ("Дульные насадки", "Дульные насадки"), ("Подствольное оборудование", "Подствольники") })
{
    var entry = new MiningCraftFamilyEntry { Category = "Оружейные насадки", Subcategory = saved };
    var parent = (string)familyCategory.Invoke(null, new object[] { entry })!;
    var child = (string)familySubcategory.Invoke(null, new object[] { entry })!;
    var order = GetFpsOrder(child);
    if (parent != "FPS-оружие" || child != label || order <= priorOrder)
        throw new Exception($"Incorrect FPS attachment placement: {parent} / {child}");
    priorOrder = order;
}
Console.WriteLine("PASS: optics, muzzle and underbarrel display at the end of FPS-оружие in order.");

var isolated = Directory.CreateTempSubdirectory("sc-english-tests-");
try
{
    var game = Directory.CreateDirectory(Path.Combine(isolated.FullName, "LIVE"));
    var launcher = Directory.CreateDirectory(Path.Combine(isolated.FullName, "launcher"));
    var manifest = Path.Combine(game.FullName, "build_manifest.id");
    File.WriteAllText(manifest, """{"Data":{"Branch":"sc-alpha-5.0.0","RequestedP4ChangeNum":"1234"}}""");
    var stock = Encoding.UTF8.GetBytes("Base=English text\r\nOther=Text kept\r\n");
    using (var archive = ZipFile.Open(Path.Combine(game.FullName, "Data.p4k"), ZipArchiveMode.Create))
    using (var entry = archive.CreateEntry("Data/Localization/english/global.ini").Open())
        entry.Write(stock);
    var ini = Path.Combine(game.FullName, "data", "Localization", "english", "global.ini");
    var cfg = Path.Combine(game.FullName, "user.cfg");
    var originalCfg = Encoding.UTF8.GetPreamble().Concat(
        Encoding.UTF8.GetBytes("g_language = korean_(south_korea)\r\nr_Custom = 1\r\n")).ToArray();
    File.WriteAllBytes(cfg, originalCfg);
    var build = EnglishGameBuild.Read(game.FullName);
    Require(EnglishGameText.Read(game.FullName, build).SequenceEqual(stock), "Read the stock ZIP entry");
    var installation = new EnglishLocalizationInstallation(game.FullName, launcher.FullName);
    var result = Encoding.UTF8.GetBytes("Base=English text\\nПодсказка\r\nOther=Text kept\r\n");
    Require(installation.Apply(installation.Inspect(), build, result, false), "First English apply");
    Require(File.ReadAllBytes(ini).SequenceEqual(result), "English output written");
    Require(EnglishLocalizationInstallation.ReadLanguage(cfg) == "english", "English activated with BOM");
    Require(File.ReadAllText(cfg).Contains("r_Custom = 1"), "Unrelated configuration preserved");
    var appliedAt = File.GetLastWriteTimeUtc(ini);
    Require(!installation.Apply(installation.Inspect(), build, result, false), "Repeat is no change");
    Require(File.GetLastWriteTimeUtc(ini) == appliedAt, "Repeat did not write");
    installation.Restore();
    Require(!File.Exists(ini) && File.ReadAllBytes(cfg).SequenceEqual(originalCfg), "Return to prior language and no loose file");

    var foreign = Encoding.UTF8.GetBytes("Base=Custom English\r\n");
    File.WriteAllBytes(ini, foreign);
    var found = installation.Inspect();
    Require(found.Foreign, "Foreign file detected");
    RequireThrows<InvalidOperationException>(() => installation.Apply(found, build, result, false), "Foreign file protected");
    Require(File.ReadAllBytes(ini).SequenceEqual(foreign), "Foreign file untouched without choice");
    installation.Apply(found, build, result, true);
    File.WriteAllBytes(ini, foreign);
    RequireThrows<IOException>(installation.Restore, "Out-of-band edits protected during restore");
    File.WriteAllBytes(ini, result);
    var appliedConfig = File.ReadAllBytes(cfg);
    File.AppendAllText(cfg, "\r\nr_Unrelated = 2");
    var editedConfig = File.ReadAllBytes(cfg);
    RequireThrows<IOException>(installation.Restore, "External config edits protected during restore");
    Require(File.ReadAllBytes(cfg).SequenceEqual(editedConfig), "Failed restore did not rewrite externally edited config");
    Require(File.ReadAllBytes(ini).SequenceEqual(result), "Failed restore did not partly remove the overlay");
    File.WriteAllBytes(cfg, appliedConfig);
    installation.Restore();
    Require(File.ReadAllBytes(ini).SequenceEqual(foreign), "Confirmed replacement is reversible");
    Require(File.ReadAllBytes(cfg).SequenceEqual(originalCfg), "Original config restored byte for byte");

    var inspected = installation.Inspect();
    File.AppendAllText(cfg, "\r\nnew_SETTING = 1");
    RequireThrows<IOException>(() => installation.Apply(inspected, build, result, true), "Concurrent config edit protected");
    var current = installation.Inspect();
    File.WriteAllText(manifest, """{"Data":{"Branch":"sc-alpha-5.0.0","RequestedP4ChangeNum":"1235"}}""");
    RequireThrows<IOException>(() => installation.Apply(current, build, result, true), "Changed game build protected");
    var duplicateSettings = Encoding.UTF8.GetBytes("g_language = korean_(south_korea)\r\ng_languageAudio = english\r\ng_language = \"english\"\r\n");
    Require(EnglishLocalizationInstallation.ReadLanguage(duplicateSettings) == "english", "Last effective language setting is used");
    var normalized = Encoding.UTF8.GetString(EnglishLocalizationInstallation.SetLanguage(duplicateSettings, "korean_(south_korea)"));
    Require(normalized.Split("g_language = korean_(south_korea)").Length == 3 &&
        normalized.Contains("g_languageAudio = english"), "Conflicting language assignments are normalized while audio is preserved");
    Console.WriteLine("PASS: English base read, first apply, repeat, foreign files, build drift and exact rollback");
}
finally
{
    if (string.Equals(Path.GetDirectoryName(isolated.FullName),
        Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.GetTempPath())), StringComparison.OrdinalIgnoreCase) &&
        (isolated.Attributes & FileAttributes.ReparsePoint) == 0)
        isolated.Delete(recursive: true);
}

static void Require(bool condition, string message)
{
    if (!condition) throw new Exception(message);
}

static void RequireThrows<T>(Action action, string message) where T : Exception
{
    try { action(); }
    catch (T) { return; }
    throw new Exception(message);
}
