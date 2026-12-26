using D1V.Controls;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Composer;
using D1V.Workbench.Composer;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Conversation;

/// <summary>
/// An answer with a plan (ProposedPlanCard.swift): the plan in a card, with the buttons to have it
/// carried out or changed while it is the one waiting for an answer.
/// </summary>
internal sealed class ProposedPlanRowElement : RowElement
{
    private readonly MarkdownView _before = new();
    private readonly MarkdownView _plan = new();
    private readonly MarkdownView _after = new();
    private readonly Border _card = new() { Padding = new Thickness(14), CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1) };
    private readonly ContentPresenter _icon = new();
    private readonly TextBlock _heading = new() { FontFamily = D1VTypography.Text, FontSize = D1VTypography.SectionLabel, FontWeight = D1VTypography.Medium };
    private readonly StackPanel _actions = new() { Spacing = 10 };

    public ProposedPlanRowElement(ConversationTranscriptView owner) : base(owner)
    {
        AutomationProperties.SetHeadingLevel(_heading, AutomationHeadingLevel.Level3);
        _card.Child = UI.Column(10, UI.Row(6, _icon, _heading), _plan, _actions);
        AutomationProperties.SetLandmarkType(_card, AutomationLandmarkType.Custom);
        SetBody(UI.Column(12, _before, _card, _after));
        ActualThemeChanged += (_, _) =>
        {
            if (Row is ProposedPlanRow row) Render(row);
        };
    }

    public override string? CopyText => (Row as ProposedPlanRow)?.FullText;

    protected override string SpokenName(ConversationRow row) =>
        D1V.Controls.Strings.Get("Agent") + ": " + ConversationStrings.Get("ProposedPlan") + ". " + Shorten(((ProposedPlanRow)row).Proposed.Plan);

    protected override void Apply(ConversationRow row, ConversationRow? old) => Render((ProposedPlanRow)row);

    private void Render(ProposedPlanRow row)
    {
        var p = Palette;
        Show(_before, row.Proposed.Before);
        Show(_plan, row.Proposed.Plan);
        Show(_after, row.Proposed.After);
        _card.BorderBrush = p.Divider;
        _icon.Content = UI.Icon(ComposerIcons.Plan, 13, p.SecondaryText);
        _heading.Text = ConversationStrings.Get("ProposedPlan");
        _heading.Foreground = p.SecondaryText;
        AutomationProperties.SetName(_card, _heading.Text);
        AutomationProperties.SetLocalizedLandmarkType(_card, _heading.Text);

        _actions.Children.Clear();
        _actions.Visibility = row.Actions is null ? Visibility.Collapsed : Visibility.Visible;
        if (row.Actions is not { } actions) return;
        var start = UI.Filled(ConversationStrings.Get("StartWorking"), p, (_, _) =>
        {
            // The buttons go away with the answer: without this, focus lands on whatever comes next.
            Owner.FocusComposer();
            AsyncHandler.Run(() => Model.StartPlanAsync());
        });
        var change = UI.Outline(ConversationStrings.Get("ChangePlan"), p, (_, _) => Model.ChangePlan());
        ToolTipService.SetToolTip(change, ConversationStrings.Get("ChangePlanHelp"));
        AutomationProperties.SetHelpText(change, ConversationStrings.Get("ChangePlanHelp"));
        start.IsEnabled = change.IsEnabled = actions.Enabled;

        // The mode it will work in.
        var title = ComposerOptions.PresetTitle(actions.Preset);
        var label = UI.Text(title, D1VTypography.Caption, p.TertiaryText);
        label.VerticalAlignment = VerticalAlignment.Center;
        var mode = UI.Row(6, new ContentPresenter
        {
            Content = ComposerOptionButtons.Icon(ComposerIcons.Preset(actions.Preset)), Foreground = p.TertiaryText,
            VerticalAlignment = VerticalAlignment.Center,
        }, label);
        mode.Background = p.Transparent;
        ToolTipService.SetToolTip(mode, ComposerOptions.PresetDetail(actions.Preset));
        AutomationProperties.SetName(label, ConversationStrings.Get("Permissions") + ": " + title);

        _actions.Children.Add(UI.Divider(p.Divider));
        var buttons = new WrapPanel { HorizontalSpacing = 8, VerticalSpacing = 8 };
        buttons.Children.Add(start);
        buttons.Children.Add(change);
        _actions.Children.Add(UI.Columns("*,auto", 8, buttons, mode));
    }

    private static void Show(MarkdownView view, string text)
    {
        if (view.Text != text) view.Text = text;
        view.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }
}
