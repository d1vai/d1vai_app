package ai.d1v.android.data

import org.json.JSONObject
import java.io.IOException

internal data class FileNode(
    val name: String, val path: String, val isDirectory: Boolean, val size: Long? = null, val children: List<FileNode> = emptyList(),
) {
    val extension: String get() = name.lastIndexOf('.').let { if (it <= 0) "" else name.substring(it + 1).lowercase() }
    val isImage: Boolean get() = extension in setOf("png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "ico")

    fun files(): Sequence<FileNode> = if (isDirectory) children.asSequence().flatMap { it.files() } else sequenceOf(this)

    /** The rows of the tree with their depth: children only under open folders. The root itself is not a row. */
    fun visible(open: Set<String>): List<Pair<FileNode, Int>> {
        val out = mutableListOf<Pair<FileNode, Int>>()
        fun walk(node: FileNode, depth: Int) {
            out += node to depth
            if (node.isDirectory && node.path in open) node.children.forEach { walk(it, depth + 1) }
        }
        children.forEach { walk(it, 0) }
        return out
    }

    fun search(query: String, limit: Int = 200): List<FileNode> {
        val needle = query.trim()
        return if (needle.isEmpty()) emptyList() else files().filter { it.path.contains(needle, true) }.take(limit).toList()
    }
}

internal data class FileContent(val content: String, val size: Long, val isBinary: Boolean, val isBase64: Boolean) {
    /** Larger files open read-only. */
    val editable: Boolean get() = !isBinary && !isBase64 && size <= EDIT_LIMIT
    companion object { const val EDIT_LIMIT = 1_000_000L }
}

internal object FilesWire {
    /** Folders first, then by name with numbers in order. */
    val order = Comparator<FileNode> { a, b ->
        if (a.isDirectory != b.isDirectory) (if (a.isDirectory) -1 else 1) else natural(a.name, b.name)
    }

    fun natural(a: String, b: String): Int {
        var i = 0
        var j = 0
        while (i < a.length && j < b.length) {
            if (a[i].isDigit() && b[j].isDigit()) {
                val x = a.substring(i).takeWhile { it.isDigit() }
                val y = b.substring(j).takeWhile { it.isDigit() }
                val tx = x.trimStart('0')
                val ty = y.trimStart('0')
                if (tx.length != ty.length) return tx.length - ty.length
                if (tx != ty) return tx.compareTo(ty)
                i += x.length
                j += y.length
            } else {
                val d = a[i].lowercaseChar().compareTo(b[j].lowercaseChar())
                if (d != 0) return d
                i++
                j++
            }
        }
        return (a.length - i) - (b.length - j)
    }

    fun tree(reply: Any?): FileNode {
        val root = reply as? JSONObject ?: throw IOException("Expected an object")
        fun children(dir: JSONObject, parent: String, depth: Int): List<FileNode> {
            if (depth > 64) throw IOException("File tree too deep")
            return dir.optJSONArray("children")?.items().orEmpty().mapNotNull { child ->
                val name = child.string("name") ?: return@mapNotNull null
                // A name that could leave its folder is never turned into a request path.
                if (runCatching { Wire.segment(name) }.isFailure) return@mapNotNull null
                val path = if (parent.isEmpty()) name else "$parent/$name"
                val folder = child.optBoolean("is_directory")
                FileNode(name, path, folder, child.string("size")?.toDoubleOrNull()?.toLong(),
                    if (folder) children(child, path, depth + 1) else emptyList())
            }.sortedWith(order)
        }
        return FileNode(root.string("name").orEmpty(), "", true, null, children(root, "", 0))
    }

    fun content(reply: Any?): FileContent {
        val x = reply as? JSONObject ?: throw IOException("Expected an object")
        val text = if (x.isNull("content")) "" else x.optString("content")
        val size = x.string("size")?.toDoubleOrNull()?.toLong() ?: text.toByteArray().size.toLong()
        return FileContent(text, size, x.optBoolean("is_binary"), x.string("encoding") == "base64")
    }

    fun encodedPath(path: String): String = path.split('/').filter { it.isNotEmpty() }.joinToString("/") { Wire.segment(it) }
}

internal class ProjectFiles(private val api: AccountHttp, private val projectId: String) {
    private val base get() = "/api/projects/storage/${Wire.segment(projectId)}"
    suspend fun tree(): FileNode = FilesWire.tree(api.call("GET", "$base/structure"))
    suspend fun file(path: String): FileContent = FilesWire.content(api.call("GET", "$base/files/${FilesWire.encodedPath(path)}"))
    /** Saving uploads over the existing file. */
    suspend fun save(path: String, text: String) {
        api.upload("$base/upload", text.toByteArray(), "application/octet-stream", path.substringAfterLast('/'),
            mapOf("target_dir" to path.substringBeforeLast('/', "")))
    }
}
