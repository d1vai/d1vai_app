package ai.d1v.android.ui

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.annotation.StringRes
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import kotlinx.coroutines.CancellationException

internal sealed interface Resource<out T> {
    data object Loading : Resource<Nothing>
    data class Ready<T>(val value: T) : Resource<T>
    data class Failed(@StringRes val message: Int) : Resource<Nothing>
}

@Composable
internal fun <T> load(vararg keys: Any?, block: suspend () -> T): Resource<T> = key(keys.toList()) {
    val latest by rememberUpdatedState(block)
    val result by produceState<Resource<T>>(Resource.Loading) {
        value = try { Resource.Ready(latest()) } catch (e: CancellationException) { throw e }
        catch (e: Exception) { Resource.Failed(failure(e)) }
    }
    result
}

@Composable internal fun <T> Content(r: Resource<T>, retry: () -> Unit, content: @Composable (T) -> Unit) {
    when (r) {
        Resource.Loading -> Progress()
        is Resource.Failed -> ErrorPanel(r.message, retry)
        is Resource.Ready -> content(r.value)
    }
}

@Composable internal fun Progress(@StringRes label: Int = R.string.ui_loading) {
    Row(Modifier.padding(16.dp).semantics { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
        Text(stringResource(label), style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable internal fun ErrorPanel(@StringRes message: Int, action: (() -> Unit)? = null) {
    Surface(color = MaterialTheme.colorScheme.errorContainer, shape = MaterialTheme.shapes.medium,
        modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite }) {
        Column(Modifier.padding(12.dp)) {
            Text(stringResource(message), color = MaterialTheme.colorScheme.onErrorContainer)
            if (action != null) TextButton(onClick = action) { Text(stringResource(R.string.ui_retry)) }
        }
    }
}

@Composable internal fun Heading(@StringRes title: Int, caption: String? = null, back: (() -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (back != null) TextButton(onClick = back) { Text(stringResource(R.string.ui_back)) }
        Column {
            Text(stringResource(title), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.semantics { heading() })
            caption?.takeIf { it.isNotBlank() }?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
    }
}

@Composable internal fun Mark(dest: Destination) {
    val tint = LocalContentColor.current
    Canvas(Modifier.size(24.dp)) {
        val u = size.minDimension / 24f
        fun pos(x: Int, y: Int) = Offset(x * u, y * u)
        fun line(x: Int,y: Int,xx: Int, yy: Int) = drawLine(tint, pos(x,y),pos(xx,yy), 1.6f*u, cap = StrokeCap.Round)
        when (dest) {
            Destination.Projects -> { line(3,6,9,6);line(9,6,11,8);line(11,8,21,8);line(21,8,21,19);line(21,19,3,19);line(3,19,3,6) }
            Destination.Computers -> { drawRoundRect(tint, pos(2,4), Size(20*u,13*u), CornerRadius(2*u), style=Stroke(1.6f*u));line(12,17,12,20);line(8,20,16,20) }
            Destination.Community -> { drawCircle(tint,3*u,pos(9,8),style=Stroke(1.5f*u));drawCircle(tint,2.5f*u,pos(17,9),style=Stroke(1.5f*u));drawArc(tint,180f,180f,false,pos(2,14),Size(14*u,10*u),style=Stroke(1.5f*u));drawArc(tint,260f,100f,false,pos(13,14),Size(9*u,7*u),style=Stroke(1.5f*u)) }
            Destination.Terminal -> { drawRoundRect(tint,pos(2,4), Size(20*u,16*u), CornerRadius(2*u),style=Stroke(1.6f*u));line(6,9,9,12);line(9,12,6,15);line(12,15,17,15) }
            Destination.Account -> { drawCircle(tint,3.5f*u,pos(12,8),style=Stroke(1.6f*u)); drawArc(tint,180f,180f,false,pos(4,14),Size(16*u,10*u),style=Stroke(1.6f*u)) }
        }
    }
}

/** Observe connectivity, not reachability of a specific API host. Request failures still show retry. */
@Composable internal fun online(): Boolean {
    val context = LocalContext.current.applicationContext
    val cm = remember(context) { context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager }
    fun connected(): Boolean = cm.getNetworkCapabilities(cm.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
    var active by remember(cm) { mutableStateOf(runCatching { connected() }.getOrDefault(true)) }
    DisposableEffect(cm) {
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { active = true }
            override fun onLost(network: Network) { active = runCatching { connected() }.getOrDefault(false) }
        }
        val subscribed = runCatching { cm.registerDefaultNetworkCallback(cb) }.isSuccess
        onDispose { if (subscribed) cm.unregisterNetworkCallback(cb) }
    }
    return active
}

@Composable internal fun SectionLabel(@StringRes title: Int, modifier: Modifier = Modifier) {
    Text(stringResource(title), modifier.semantics { heading() },
        style = MaterialTheme.typography.titleMedium)
}

@Composable internal fun GroupSurface(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(modifier.fillMaxWidth(), shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLowest,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
        Column(content = content)
    }
}

@Composable internal fun Chevron() {
    val tint = MaterialTheme.colorScheme.onSurfaceVariant
    Canvas(Modifier.size(16.dp)) {
        val x = size.width; val y = size.height
        drawLine(tint, Offset(x*.38f,y*.23f),Offset(x*.65f,y*.50f),strokeWidth=1.6.dp.toPx(),cap=StrokeCap.Round)
        drawLine(tint, Offset(x*.65f,y*.50f),Offset(x*.38f,y*.77f),strokeWidth=1.6.dp.toPx(),cap=StrokeCap.Round)
    }
}

/** Text remains the accessible name. The indicator is decorative. */
@Composable internal fun ActionRow(label: String, subtitle: String? = null, action: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min=56.dp).clickable(role = Role.Button, onClick=action)
        .padding(horizontal=Space.l,vertical=Space.m),verticalAlignment=Alignment.CenterVertically,
        horizontalArrangement=Arrangement.spacedBy(Space.m)) {
        Column(Modifier.weight(1f)) {
            Text(label,style=MaterialTheme.typography.titleMedium)
            subtitle?.takeIf { it.isNotBlank() }?.let {
                Text(it,style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Chevron()
    }
}

@Composable internal fun EmptyPanel(@StringRes title: Int, @StringRes description: Int, modifier: Modifier = Modifier) {
    GroupSurface(modifier) {
        Column(Modifier.fillMaxWidth().padding(Space.xl),verticalArrangement=Arrangement.spacedBy(Space.s)) {
            Text(stringResource(title),style=MaterialTheme.typography.titleLarge)
            Text(stringResource(description),style=MaterialTheme.typography.bodyMedium,color=MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable internal fun StatusPill(value: String) {
    Surface(shape=RoundedCornerShape(20.dp), color=MaterialTheme.colorScheme.surfaceContainer,
        contentColor=MaterialTheme.colorScheme.onSurfaceVariant) {
        Text(value,Modifier.padding(horizontal=Space.s,vertical=Space.xs),
            style=MaterialTheme.typography.labelMedium)
    }
}
