package ai.d1v.android.ui

internal enum class CodeInk { Keyword, Text, Comment, Number, Name }

internal data class CodeSpan(val start: Int, val end: Int, val ink: CodeInk)

internal data class CodeLine(val number: Int, val text: String, val spans: List<CodeSpan>)

/** A small highlighter: comments, strings, numbers, keywords and capitalised names. Good enough to read by. */
internal object Syntax {
    private class Language(val line: List<String>, val block: Pair<String, String>?, val quotes: String, val words: Set<String>, val ignoreCase: Boolean = false)

    private fun words(value: String) = value.split(' ').toSet()
    private val script = words("abstract as async await break case catch class const continue default delete do else enum export extends false " +
        "finally for from function if implements import in instanceof interface let new null of private protected public readonly return static " +
        "super switch this throw true try type typeof undefined var void while yield")
    private val general = words("actor and as async await break case catch chan class const continue crate data def default defer do elif else " +
        "enum except extension false final finally fn for from fun func go guard if impl import in init interface is let loop match mod " +
        "mut new nil none not null object or override package pass private protocol pub public raise return self static struct super switch " +
        "this throw throws trait true try type use val var void when where while with yield True False None")
    private val shell = words("case cd do done echo elif else esac exit export fi for function if in local read return set then until while")
    private val sql = words("add all alter and as asc begin between by case check column commit constraint create default delete desc distinct drop " +
        "else end exists foreign from group having if in index inner insert integer into is join key left like limit not null offset on or order " +
        "outer primary references right rollback select serial set table text then timestamp union unique update values view when where with boolean")

    private fun language(name: String): Language? = when (name.lowercase()) {
        "ts", "tsx", "js", "jsx", "mjs", "cjs" -> Language(listOf("//"), "/*" to "*/", "\"'`", script)
        "swift", "kt", "kts", "java", "go", "rs", "c", "h", "cpp", "m", "cs", "dart", "php", "scala", "gradle" ->
            Language(listOf("//"), "/*" to "*/", "\"'", general)
        "py", "rb" -> Language(listOf("#"), null, "\"'", general)
        "sh", "bash", "zsh", "dockerfile", "makefile" -> Language(listOf("#"), null, "\"'", shell)
        "yml", "yaml", "toml", "env", "ini", "conf", "gitignore", "properties" -> Language(listOf("#"), null, "\"'", words("true false null"))
        "json", "jsonc" -> Language(listOf("//"), "/*" to "*/", "\"", words("true false null"))
        "css", "scss", "less" -> Language(emptyList(), "/*" to "*/", "\"'", words("important"))
        "html", "xml", "svg", "vue", "svelte" -> Language(emptyList(), "<!--" to "-->", "\"", emptySet())
        "sql" -> Language(listOf("--"), "/*" to "*/", "'", sql, ignoreCase = true)
        else -> null
    }

    /** Very long lines (minified files) are cut into pieces so that each one stays cheap to draw. */
    private const val PIECE = 2000

    fun lines(source: String, name: String): List<CodeLine> {
        val language = language(name)
        var inBlock = false
        val result = mutableListOf<CodeLine>()
        source.removeSuffix("\n").split('\n').forEachIndexed { index, raw ->
            val line = raw.removeSuffix("\r").replace("\t", "  ")
            var from = 0
            do {
                val piece = line.substring(from, minOf(from + PIECE, line.length))
                val spans = if (language == null) emptyList() else {
                    val (found, open) = scan(piece, language, inBlock)
                    inBlock = open
                    found
                }
                result += CodeLine(if (from == 0) index + 1 else 0, piece, spans)
                from += PIECE
            } while (from < line.length)
        }
        return result
    }

    private fun scan(line: String, language: Language, startsInBlock: Boolean): Pair<List<CodeSpan>, Boolean> {
        val spans = mutableListOf<CodeSpan>()
        var i = 0
        var inBlock = startsInBlock
        fun blockFrom(start: Int, search: Int) {
            val close = language.block!!.second
            val end = line.indexOf(close, search)
            if (end < 0) { spans += CodeSpan(start, line.length, CodeInk.Comment); i = line.length; inBlock = true }
            else { spans += CodeSpan(start, end + close.length, CodeInk.Comment); i = end + close.length; inBlock = false }
        }
        if (inBlock) blockFrom(0, 0)
        while (i < line.length) {
            val c = line[i]
            val block = language.block
            when {
                block != null && line.startsWith(block.first, i) -> blockFrom(i, i + block.first.length)
                // "#" and "//" only start a comment after a space or at the start, so URLs stay whole.
                language.line.any { line.startsWith(it, i) && (i == 0 || line[i - 1].isWhitespace() || line[i - 1] in ";{}(),") } -> {
                    spans += CodeSpan(i, line.length, CodeInk.Comment); i = line.length
                }
                c in language.quotes -> {
                    var end = i + 1
                    while (end < line.length && line[end] != c) end += if (line[end] == '\\') 2 else 1
                    end = minOf(end + 1, line.length)
                    spans += CodeSpan(i, end, CodeInk.Text); i = end
                }
                c.isDigit() -> {
                    var end = i + 1
                    while (end < line.length && (line[end].isLetterOrDigit() || line[end] == '.' || line[end] == '_')) end++
                    spans += CodeSpan(i, end, CodeInk.Number); i = end
                }
                c.isLetter() || c == '_' -> {
                    var end = i + 1
                    while (end < line.length && (line[end].isLetterOrDigit() || line[end] == '_')) end++
                    val word = line.substring(i, end)
                    if ((if (language.ignoreCase) word.lowercase() else word) in language.words) spans += CodeSpan(i, end, CodeInk.Keyword)
                    else if (word[0].isUpperCase() && word.any { it.isLowerCase() }) spans += CodeSpan(i, end, CodeInk.Name)
                    i = end
                }
                else -> i++
            }
        }
        return spans to inBlock
    }
}
