package ai.d1v.android.ui

import androidx.compose.runtime.*
import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.PreviewStep
import ai.d1v.android.data.PreviewTracker
import ai.d1v.android.data.ProjectAdmin
import ai.d1v.android.data.Release
import ai.d1v.android.data.ReleaseDraft
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal sealed interface PreviewProgress {
    data object Idle : PreviewProgress
    data class Running(val stage: String?) : PreviewProgress
    data class Ready(val url: String?) : PreviewProgress
    data class Failed(val message: String) : PreviewProgress
}

/** Cloud workspace hours used up. */
private const val HOURS_EXHAUSTED = 40302
private const val POLL = 3_000L

/**
 * The preview deployment and production release of one project, shared by its screens and followed
 * for as long as the project stays open.
 */
@Stable internal class ProjectRun(private val scope: CoroutineScope, private val admin: ProjectAdmin,
    private val now: () -> Long = System::currentTimeMillis) {
    var preview by mutableStateOf<PreviewProgress>(PreviewProgress.Idle); private set
    var release by mutableStateOf<Release?>(null); private set
    var releaseError by mutableStateOf<Msg?>(null); private set
    var submitting by mutableStateOf(false); private set
    var hoursExhausted by mutableStateOf(false)
    /** Goes up when the deployments changed, so screens read them again. */
    var version by mutableIntStateOf(0); private set
    private var previewJob: Job? = null
    private var releaseJob: Job? = null

    val previewRunning get() = preview is PreviewProgress.Running
    val releasing get() = submitting || release?.active == true

    fun deployPreview() {
        if (previewRunning) return
        preview = PreviewProgress.Running(null)
        previewJob = scope.launch {
            try {
                admin.deployPreview()
                version++
                val tracker = PreviewTracker(now())
                var failures = 0
                while (true) {
                    delay(POLL)
                    val step = try { tracker.read(admin.previewStatus(), now()).also { failures = 0 } }
                    catch (e: CancellationException) { throw e }
                    catch (e: Exception) { if (++failures >= 5) throw e else continue }
                    when (step) {
                        is PreviewStep.Building -> preview = PreviewProgress.Running(step.stage)
                        is PreviewStep.Ready -> { preview = PreviewProgress.Ready(step.url); version++; return@launch }
                        is PreviewStep.Failed -> { preview = PreviewProgress.Failed(step.message); version++; return@launch }
                    }
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if ((e as? ApiFailure)?.code == HOURS_EXHAUSTED) { preview = PreviewProgress.Idle; hoursExhausted = true }
                else preview = PreviewProgress.Failed(message(e).text.orEmpty())
            }
        }
    }

    fun dismissPreview() { if (!previewRunning) preview = PreviewProgress.Idle }

    fun start(draft: ReleaseDraft) = send { admin.createRelease(draft.body(admin.projectId, now() * 1000)) }
    fun retry() { val failed = release?.takeIf { it.failed } ?: return; send { admin.retryRelease(failed.id) } }
    /** A finished release is forgotten, so the sheet starts from the checks again. */
    fun clear() { if (release?.active != true) { release = null; releaseError = null } }

    private fun send(request: suspend () -> Release) {
        if (submitting || release?.active == true) return
        submitting = true; releaseError = null
        scope.launch {
            try { follow(request()) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { releaseError = message(e) }
            finally { submitting = false }
        }
    }

    private fun follow(started: Release) {
        release = started
        releaseJob?.cancel()
        if (!started.active) { version++; return }
        if (started.id.isEmpty()) return
        releaseJob = scope.launch {
            var failures = 0
            while (true) {
                delay(POLL)
                try {
                    val current = admin.release(started.id)
                    failures = 0
                    release = current
                    if (!current.active) { version++; return@launch }
                } catch (e: CancellationException) { throw e }
                catch (e: Exception) {
                    // A dropped poll is not a failed release; give up after several in a row.
                    if (++failures >= 5) { releaseError = message(e); return@launch }
                }
            }
        }
    }
}

private const val RUN = "project-run"

/** Kept with the project's first screen on the stack, so it ends when that screen is left. */
@Composable internal fun rememberProjectRun(projectId: String): ProjectRun {
    val nav = LocalShell.current.nav
    val admin = rememberAdmin(projectId)
    val here = rememberCoroutineScope()
    return remember(admin) {
        val owner = nav.stack.firstOrNull { it.route.name.startsWith("project") && it.route.arg(0) == projectId }
        if (owner == null) ProjectRun(here, admin)
        else owner.kept.getOrPut(RUN) { ProjectRun(owner.scope, admin) } as ProjectRun
    }
}

/** Calls `changed` when the run moved since this screen last looked. */
@Composable internal fun OnRunChange(run: ProjectRun, changed: () -> Unit) {
    var seen by androidx.compose.runtime.saveable.rememberSaveable { mutableIntStateOf(run.version) }
    LaunchedEffect(run.version) { if (run.version != seen) { seen = run.version; changed() } }
}

/** The prompt for the plan's limit, shown by whichever project screen is in front. */
@Composable internal fun HoursLimit(run: ProjectRun) {
    if (!run.hoursExhausted) return
    val nav = LocalShell.current.nav
    Confirm(androidx.compose.ui.res.stringResource(R.string.project_hours_title),
        androidx.compose.ui.res.stringResource(R.string.project_hours_message),
        androidx.compose.ui.res.stringResource(R.string.project_view_plans),
        close = { run.hoursExhausted = false }) { run.hoursExhausted = false; nav.push("account/plan") }
}
