using Microsoft.UI.Xaml;

namespace D1V.Controls;

/// <summary>
/// Marks the buttons that open and close content under themselves (a step group, a tool call, a
/// diff). The transcript keeps such a row where it is while it opens, instead of following its end.
/// </summary>
public static class Disclosure
{
    public static readonly DependencyProperty IsDisclosureProperty =
        DependencyProperty.RegisterAttached("IsDisclosure", typeof(bool), typeof(Disclosure), new PropertyMetadata(false));

    public static T Mark<T>(T element) where T : DependencyObject
    {
        element.SetValue(IsDisclosureProperty, true);
        return element;
    }

    public static bool IsMarked(DependencyObject element) => element.GetValue(IsDisclosureProperty) is true;
}
