package ai.d1v.android.ui

import androidx.compose.material.icons.rounded.Inbox
import androidx.compose.runtime.Composable

/** Routes: files(id, name) */
@Composable internal fun FilesRoutes(route: Route) {
    EmptyState(androidx.compose.material.icons.Icons.Rounded.Inbox, route.name)
}
