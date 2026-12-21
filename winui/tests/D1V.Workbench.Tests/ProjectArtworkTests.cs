using D1V.Workbench.Sidebar;

namespace D1V.Workbench.Tests;

public class ProjectArtworkTests
{
    [Fact]
    public async Task PrioritizesNativeThenWebWithoutScanningDependencies()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            string Add(string path)
            {
                var file = Path.Combine(root.FullName, path.Replace('/', Path.DirectorySeparatorChar));
                Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                File.WriteAllText(file, "fixture");
                return file;
            }
            Add("node_modules/lib/app-icon.png");
            Add("build/vendor/app-icon.svg");
            Add("a/b/c/d/e/app-icon.svg");
            var logo = Add("logo.svg");
            var web = Add("public/favicon.png");
            var app = Add("resources/windows/icon.ico");
            var actual = await ProjectArtwork.PathsAsync(root.FullName);
            Assert.Equal(app, actual.First());
            Assert.Contains(web, actual);
            Assert.Contains(logo, actual);
            Assert.DoesNotContain(actual, path => path.Contains("node_modules", StringComparison.OrdinalIgnoreCase));
            Assert.DoesNotContain(actual, path => path.Contains("vendor", StringComparison.OrdinalIgnoreCase));
        }
        finally { root.Delete(true); }
    }
}
