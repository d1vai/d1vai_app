package ai.d1v.android.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.onNodeWithText
import ai.d1v.android.ui.*
import org.junit.Test

class ShellShots : Shots() {
    @Test fun shell() { look(Look.Light); open(); compose.onNodeWithText("Computers").assertExists(); shot("shell") }
    @Test fun shellTablet() { look(Look.Tablet); open(); shot("shell-tablet") }
    @Test fun kit() { look(Look.Light); show { Gallery() }; shot("kit-light") }
    @Test fun kitDark() { look(Look.Dark); show(true) { Gallery() }; shot("kit-dark") }
    @Test fun markdown() { look(Look.Light); show { Surface(color = MaterialTheme.colorScheme.background) { Column(Modifier.fillMaxSize().padding(Space.l)) { MarkdownText(SAMPLE) } } }; shot("markdown") }
}

@Composable private fun Gallery() = Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
    Column(Modifier.verticalScroll(rememberScrollState())) {
        TopBar("Atlas workspace", {}, "atlas.d1v.app") { IconAction(Icons.Rounded.MoreHoriz, "More") {} }
        Column(Modifier.padding(horizontal = Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            SearchField("", {}, "Search projects")
            Segmented(listOf(1 to "Posts", 2 to "Components", 3 to "Skills"), 1) {}
            SectionLabel("Project", action = "See All")
            Card {
                ListRow("Deployments", icon = Icons.Rounded.RocketLaunch, value = "Live") {}
                RowDivider(IconRowInset)
                ListRow("Domains", subtitle = "atlas.example.com", icon = Icons.Rounded.Language) {}
                RowDivider(IconRowInset)
                SwitchRow("Keep awake", true, "Stay connected while a task runs", Icons.Rounded.Bolt) {}
                RowDivider()
                ListRow("Delete Project", danger = true) {}
            }
            Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                StatusPill("Live", Tone.Success); StatusPill("Building", Tone.Info); StatusPill("Paused", Tone.Warning); StatusPill("Failed", Tone.Danger); StatusPill("Draft"); PlanBadge("Build", true)
            }
            Banner("Your last deployment failed.", Tone.Danger, action = "Retry")
            UsageBar(0.62f)
            Field("", {}, "Project name", placeholder = "My app", hint = "You can change this later.")
            PrimaryButton("Create Project") {}
            SecondaryButton("Import from GitHub", icon = Icons.Rounded.Download) {}
        }
    }
}

private const val SAMPLE = """## Release checklist

The build **passed**. Open `src/App.kt` or read [the guide](https://www.d1v.ai/docs).

1. Check the preview
2. Tag the release
   - notes in English

- [x] Tests
- [ ] Screenshots

| Page | Before | After |
|---|---|---|
| Home | 1.8 s | 0.9 s |
| Pricing | 2.4 s | 1.1 s |

> Deploy on a quiet day.

```kotlin
val status = "ready"
println(status)
```
"""
