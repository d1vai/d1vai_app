using D1V.Core.Localization;

namespace D1V.Core.Environments;

/// <summary>Every string of the environment option, its dialogs and notes (English keys, the Mac's Chinese).</summary>
public static class EnvironmentStrings
{
    // The option and its menu.
    public static string Environment => L.T("Environment");
    public static string EnvironmentPlaceholder => L.T("Environment…");
    public static string EnvironmentUnknown => L.T("Environment Unknown");
    public static string Unsupported => L.T("This version of the local agent cannot read environments.");
    public static string FolderEnv => L.T("This Folder's .env");
    public static string CreateNewMenu => L.T("Create New Environment…");
    public static string ChooseMenu => L.T("Choose Environment…");
    public static string NoEnvironment => L.T("No Environment");
    public static string NewEnvironment => L.T("New Environment");
    public static string ShowEnvFile => L.T("Show .env in File Explorer");
    public static string ProjectFallbackName(string id) => L.T("Project {0}", id.Length > 8 ? id[..8] : id);

    // Notes under the composer.
    public static string CreatesOnStart => L.T("This folder has no D1V environment yet. Starting the session creates a new one for it.");
    public static string IsolationWarning =>
        L.T("Using an existing project shares its database, storage and keys with this folder. A new environment keeps projects isolated.");
    public static string UseNewEnvironment => L.T("Use New Environment");
    public static string KeepProject(string name) => L.T("Keep {0}", name);

    // Progress and results.
    public static string Binding(string name) => L.T("Binding {0}…", name);
    public static string Creating(string name) => L.T("Creating {0}…", name);
    public static string Writing => L.T("Writing .env…");
    public static string Merged(string name, int added, int replaced, int kept) =>
        L.T("{0}: {1} keys added, {2} replaced, {3} kept.", name, added, replaced, kept);
    public static string ReadFailed(string name, string reason) => L.T("Could not read the environment of {0}: {1}", name, reason);
    public static string CreatedButNotRead(string name, string reason) =>
        L.T("{0} was created, but its variables could not be read: {1}", name, reason);
    public static string CreateFailed(string reason) => L.T("Could not create the environment: {0}", reason);
    public static string MayHaveBeenCreated => L.T("The project may still have been created. Check Choose Environment… before creating another.");
    public static string WriteFailed(string reason) => L.T("Could not write .env: {0}", reason);
    public static string WriteUnsupported => L.T("This version of the local agent cannot write .env files. Update d1v and try again.");
    public static string Retry => L.T("Retry");
    public static string SignInAgain => L.T("Your d1v session has expired. Sign in again.");
    public static string Unreachable => L.T("Could not reach d1v.ai. Check your connection and try again.");
    public static string ServerFailed => L.T("d1v.ai could not complete the request. Try again.");

    // Create dialog.
    public static string CreateTitle => L.T("Create Project Environment");
    public static string CreateSubtitle =>
        L.T("Set up a project with the services and credentials it needs. Its variables are written to this folder's .env.");
    public static string ProjectName => L.T("Project Name");
    public static string DefaultProjectName => L.T("Project Environment");
    public static string Services => L.T("Services");
    public static string SelectedCount(int selected, int all) => L.T("{0} of {1} selected", selected, all);
    public static string SearchServices => L.T("Search services");
    public static string ClearSearch => L.T("Clear Search");
    public static string LastServiceHint => L.T("At least one service besides Sign in with d1v stays on.");
    public static string CreatingTitle => L.T("Creating project environment");
    public static string CreatingDetail =>
        L.T("Creating the GitHub repository and provisioning the selected services. This can take a few minutes.");
    public static string CreateButton => L.T("Create Environment");
    public static string StartWithout => L.T("Start Without Environment");
    public static string StartWithoutHint => L.T("Starts the session with the account's default environment instead.");
    public static string Cancel => L.T("Cancel");

    // Project picker.
    public static string SearchProjects => L.T("Search projects");
    public static string NoProjectsMatch(string query) => L.T("No projects match “{0}”", query);
    public static string LoadingProjects => L.T("Loading projects…");
    public static string NoProjects => L.T("No projects yet");
    public static string Selected => L.T("Selected");

    // Merge dialog.
    public static string MergeTitle(string name) => L.T("Add {0} to .env?", name);
    public static string MergeSubtitle(int keys) =>
        L.T("This folder already has a .env file with {0} keys. Choose how the environment's keys go in.", keys);
    public static string MergeFill => L.T("Fill in missing keys");
    public static string MergeReplace => L.T("Replace cloud keys");
    public static string Added(int count) => L.T("Added ({0})", count);
    public static string Replaced(int count) => L.T("Replaced ({0})", count);
    public static string Kept(int count) => L.T("Kept ({0})", count);
    public static string FillNote => L.T("A key that is already in .env keeps its value; an empty one is filled in and counts as replaced.");
    public static string ReplaceNote => L.T("A key whose value is already the same is kept.");
    public static string NoKeys => L.T("None");
    public static string WriteButton => L.T("Write .env");
}
