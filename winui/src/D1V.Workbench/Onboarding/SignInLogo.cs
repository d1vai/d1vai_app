using D1V.Controls;
using D1V.Core.Account;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Onboarding;

/// <summary>
/// The companies' own marks, in their own colors, from the Mac app's assets. Apple's and GitHub's
/// are one color and follow the text.
/// </summary>
internal static class SignInLogo
{
    /// <summary>The D1V mark above "Sign in to D1V" (the Mac's BrandLogo).</summary>
    public static Image Brand()
    {
        var image = new Image { Width = 72, Height = 72, HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetAccessibilityView(image, AccessibilityView.Raw);
        image.Loaded += (_, _) => AsyncHandler.Run(async () =>
        {
            try
            {
                using var resource = typeof(SignInLogo).Assembly.GetManifestResourceStream("D1V.ProviderIcons.BrandLogo.png");
                if (resource is null) return;
                var bitmap = new BitmapImage { DecodePixelWidth = 72, DecodePixelType = DecodePixelType.Logical };
                await bitmap.SetSourceAsync(resource.AsRandomAccessStream());
                image.Source = bitmap;
            }
            catch (Exception) { /* The title below names the app without it. */ }
        });
        return image;
    }

    public static Image Create(OAuthProvider provider)
    {
        var image = new Image { Width = 18, Height = 18, VerticalAlignment = VerticalAlignment.Center };
        var name = provider == OAuthProvider.Apple ? "SignIn-apple" : "SignIn-" + provider.Id();
        image.Loaded += (_, _) => _ = AgentIcon.LoadSvgAsync(image, name, Tint);
        image.ActualThemeChanged += (_, _) => _ = AgentIcon.LoadSvgAsync(image, name, Tint);
        return image;

        // Only the black of a one-color mark is replaced.
        string Tint(ElementTheme theme) => theme == ElementTheme.Dark ? "#F5F5F5" : "#1F1F1F";
    }
}
