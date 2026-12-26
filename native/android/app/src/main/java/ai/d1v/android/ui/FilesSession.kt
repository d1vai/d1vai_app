package ai.d1v.android.ui

import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.FileContent
import ai.d1v.android.data.ProjectFiles
import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** The file that is open: what was read, the draft while editing, and saving it once. */
@Stable internal class FileSession(private val files: ProjectFiles, private val scope: CoroutineScope) {
    var path by mutableStateOf<String?>(null); private set
    var content by mutableStateOf<FileContent?>(null); private set
    var error by mutableStateOf<ErrorText?>(null); private set
    var editing by mutableStateOf(false); private set
    var draft by mutableStateOf("")
    var saving by mutableStateOf(false); private set
    var saveError by mutableStateOf<ErrorText?>(null)
    var hoursExhausted by mutableStateOf(false); private set
    private var job: Job? = null

    val dirty: Boolean get() = editing && draft != content?.content.orEmpty()

    fun open(next: String) {
        job?.cancel()
        path = next
        content = null
        error = null
        saveError = null
        editing = false
        draft = ""
        job = scope.launch {
            try {
                content = files.file(next)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if ((e as? ApiFailure)?.code == 40302) hoursExhausted = true
                error = errorText(e)
            }
        }
    }

    fun close() {
        job?.cancel()
        path = null
        content = null
        error = null
        editing = false
        draft = ""
    }

    fun edit() {
        val open = content?.takeIf { it.editable } ?: return
        draft = open.content
        saveError = null
        editing = true
    }

    fun cancel() {
        if (saving) return
        editing = false
        draft = ""
        saveError = null
    }

    fun save(done: () -> Unit = {}) {
        val target = path ?: return
        val open = content ?: return
        if (!editing || saving) return
        if (!dirty) { cancel(); return }
        val text = draft
        saving = true
        saveError = null
        scope.launch {
            try {
                files.save(target, text)
                if (path == target) {
                    content = open.copy(content = text, size = text.toByteArray().size.toLong())
                    editing = false
                }
                done()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                saveError = errorText(e)
            } finally {
                saving = false
            }
        }
    }
}
