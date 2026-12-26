package ai.d1v.android.ui

import androidx.compose.material.icons.rounded.Inbox
import androidx.compose.runtime.Composable

/** Routes: community */
@Composable internal fun CommunityRoutes(route: Route) {
    EmptyState(androidx.compose.material.icons.Icons.Rounded.Inbox, route.name)
}
