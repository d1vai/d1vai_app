namespace D1V.Controls.Text;

/// <summary>Kinds of highlighted code tokens (the Mac app's <c>SyntaxHighlighter.Kind</c>).</summary>
public enum SyntaxKind
{
    Keyword,
    String,
    Comment,
    Number,
    Type,
    /// <summary>A key: JSON object keys, YAML/TOML/INI keys, CSS properties, HTML tag names.</summary>
    Property,
    /// <summary>Diff lines: added, removed, and hunk or file headers.</summary>
    Inserted,
    Deleted,
    Meta,
}

public readonly record struct SyntaxToken(int Start, int Length, SyntaxKind Kind)
{
    public int End => Start + Length;
}

/// <summary>
/// A small single-pass tokenizer for colouring code, ported from the Mac app. It knows comments,
/// strings, numbers and keywords for common languages; it is not a parser and never fails. Text
/// between tokens is plain.
/// </summary>
public static class SyntaxTokenizer
{
    /// <summary>Above this size highlighting is skipped so large files stay responsive.</summary>
    public const int MaxLength = 200_000;

    private sealed class Grammar
    {
        public string[] LineComments = [];
        public (string Open, string Close)? BlockComment;
        public char[] StringDelimiters = ['"', '\''];
        public HashSet<string> Keywords = new();
        public bool CapitalizedTypes = true;
        /// <summary>A word or string that starts its line and is followed by <c>:</c> or <c>=</c> is a key.</summary>
        public bool Keys;
    }

    /// <summary>Maps a file extension or a code-fence info string to a grammar name, or null.</summary>
    public static string? Language(string? hint)
    {
        var key = (hint ?? "").Trim().TrimStart('.').ToLowerInvariant();
        return key switch
        {
            "swift" => "swift",
            "js" or "jsx" or "mjs" or "cjs" or "javascript" or "ts" or "tsx" or "typescript" => "javascript",
            "py" or "python" => "python",
            "json" or "jsonc" => "json",
            "html" or "htm" or "xml" or "svg" or "vue" or "svelte" or "astro" or "xaml" or "csproj" or "props" => "markup",
            "css" or "scss" or "less" => "css",
            "sh" or "bash" or "zsh" or "shell" or "console" or "dockerfile" or "env" or "ps1" or "powershell" or "pwsh" or "bat" or "cmd" => "shell",
            "yml" or "yaml" or "toml" or "ini" or "conf" or "gitignore" => "config",
            "go" or "golang" => "go",
            "rs" or "rust" => "rust",
            "java" or "kt" or "kotlin" or "dart" or "c" or "h" or "cpp" or "cc" or "hpp" or "cs" or "csharp" or "c#" or "php" or "m" or "mm" => "clike",
            "rb" or "ruby" => "ruby",
            "sql" => "sql",
            "diff" or "patch" or "udiff" => "diff",
            _ => null,
        };
    }

    private static readonly Dictionary<string, Grammar> Grammars = new();

    private static HashSet<string> Words(string text) => new(text.Split(' ', StringSplitOptions.RemoveEmptyEntries), StringComparer.Ordinal);

    private static Grammar GrammarFor(string language)
    {
        lock (Grammars)
        {
            if (Grammars.TryGetValue(language, out var cached)) return cached;
            var grammar = language switch
            {
                "swift" => new Grammar { LineComments = ["//"], BlockComment = ("/*", "*/"), StringDelimiters = ['"'], Keywords = Words(
                    "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in indirect init inout internal is lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var weak where while") },
                "javascript" => new Grammar { LineComments = ["//"], BlockComment = ("/*", "*/"), StringDelimiters = ['"', '\'', '`'], Keywords = Words(
                    "abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace new null number of private protected public readonly return satisfies set static string super switch this throw true try type typeof undefined unknown var void while yield") },
                "python" => new Grammar { LineComments = ["#"], Keywords = Words(
                    "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield match case") },
                "json" => new Grammar { StringDelimiters = ['"'], Keywords = Words("true false null"), CapitalizedTypes = false, Keys = true },
                "markup" => new Grammar { BlockComment = ("<!--", "-->"), CapitalizedTypes = false },
                "css" => new Grammar { LineComments = ["//"], BlockComment = ("/*", "*/"), Keywords = Words("important media import supports keyframes from to"), CapitalizedTypes = false, Keys = true },
                "shell" => new Grammar { LineComments = ["#"], Keywords = Words(
                    "if then else elif fi for in do done while until case esac function return export local readonly echo cd exit set unset source sudo"), CapitalizedTypes = false },
                "config" => new Grammar { LineComments = ["#", ";"], Keywords = Words("true false null yes no on off"), CapitalizedTypes = false, Keys = true },
                "go" => new Grammar { LineComments = ["//"], BlockComment = ("/*", "*/"), StringDelimiters = ['"', '\'', '`'], Keywords = Words(
                    "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false") },
                "rust" => new Grammar { LineComments = ["//"], BlockComment = ("/*", "*/"), StringDelimiters = ['"'], Keywords = Words(
                    "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while") },
                "ruby" => new Grammar { LineComments = ["#"], Keywords = Words(
                    "alias and begin break case class def defined do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require") },
                "sql" => new Grammar { LineComments = ["--"], BlockComment = ("/*", "*/"), StringDelimiters = ['\''], CapitalizedTypes = false,
                    Keywords = new HashSet<string>(Words("select from where insert into values update set delete create table alter drop index view join left right inner outer on as and or not null primary key foreign references default unique order by group having limit offset union all distinct case when then else end begin commit rollback if exists constraint returning with true false"), StringComparer.OrdinalIgnoreCase) },
                _ => new Grammar { LineComments = ["//"], BlockComment = ("/*", "*/"), Keywords = Words(
                    "abstract async await bool boolean break case catch char class const continue default do double dynamic else enum extends false final finally float for foreach fun function if implements import in int interface internal is late long namespace new null nullptr object override package private protected public readonly record required return sealed short static string struct super switch this throw throws true try typedef union unsigned use using val var virtual void volatile when while yield") },
            };
            Grammars[language] = grammar;
            return grammar;
        }
    }

    /// <summary>Tokens in source order for <paramref name="code"/> in the language named by <paramref name="hint"/>.</summary>
    public static List<SyntaxToken> Tokenize(string code, string? hint)
    {
        var tokens = new List<SyntaxToken>();
        var language = Language(hint);
        if (language is null || code.Length > MaxLength) return tokens;
        if (language == "diff") return DiffTokens(code);
        var grammar = GrammarFor(language);
        var end = code.Length;
        var index = 0;
        var json = language == "json";

        bool StartsLine(int position)
        {
            var cursor = position;
            while (cursor > 0)
            {
                var c = code[cursor - 1];
                if (c == '\n') return true;
                if (c is not (' ' or '\t' or '-' or '{' or ',')) return false;
                cursor--;
            }
            return true;
        }

        bool FollowedByKeySeparator(int position, bool isJson)
        {
            var cursor = position;
            while (cursor < end && code[cursor] is ' ' or '\t') cursor++;
            if (cursor >= end) return false;
            return code[cursor] == ':' || (!isJson && code[cursor] == '=');
        }

        while (index < end)
        {
            var character = code[index];

            string? comment = null;
            foreach (var candidate in grammar.LineComments)
                if (string.CompareOrdinal(code, index, candidate, 0, candidate.Length) == 0) { comment = candidate; break; }
            if (comment is not null)
            {
                // "#" inside a word (CSS colours, URLs) is not a comment.
                var startsWord = index == 0 || !char.IsLetterOrDigit(code[index - 1]);
                if (comment != "#" || startsWord)
                {
                    var stop = code.IndexOf('\n', index);
                    if (stop < 0) stop = end;
                    tokens.Add(new SyntaxToken(index, stop - index, SyntaxKind.Comment));
                    index = stop;
                    continue;
                }
            }

            if (grammar.BlockComment is { } block && string.CompareOrdinal(code, index, block.Open, 0, block.Open.Length) == 0)
            {
                var close = code.IndexOf(block.Close, index + block.Open.Length, StringComparison.Ordinal);
                var stop = close < 0 ? end : close + block.Close.Length;
                tokens.Add(new SyntaxToken(index, stop - index, SyntaxKind.Comment));
                index = stop;
                continue;
            }

            if (Array.IndexOf(grammar.StringDelimiters, character) >= 0)
            {
                var cursor = index + 1;
                while (cursor < end)
                {
                    var current = code[cursor];
                    if (current == '\\') { cursor = Math.Min(end, cursor + 2); continue; }
                    if (current == character) { cursor++; break; }
                    // Only backtick strings span lines.
                    if (current == '\n' && character != '`') break;
                    cursor++;
                }
                // A JSON string before ':' is a key wherever it is; elsewhere only at the start of a line.
                var isKey = grammar.Keys && (json || StartsLine(index)) && FollowedByKeySeparator(cursor, json);
                tokens.Add(new SyntaxToken(index, cursor - index, isKey ? SyntaxKind.Property : SyntaxKind.String));
                index = cursor;
                continue;
            }

            if (char.IsAsciiDigit(character))
            {
                var cursor = index;
                while (cursor < end && (char.IsAsciiLetterOrDigit(code[cursor]) || code[cursor] is '.' or '_')) cursor++;
                tokens.Add(new SyntaxToken(index, cursor - index, SyntaxKind.Number));
                index = cursor;
                continue;
            }

            if (language == "markup" && character == '<')
            {
                // A tag name: `<div`, `</span`.
                var start = index + 1;
                if (start < end && code[start] == '/') start++;
                var cursor = start;
                while (cursor < end && (char.IsLetterOrDigit(code[cursor]) || code[cursor] is '-' or ':' or '.')) cursor++;
                if (cursor > start)
                {
                    tokens.Add(new SyntaxToken(start, cursor - start, SyntaxKind.Property));
                    index = cursor;
                    continue;
                }
            }

            if (char.IsLetter(character) || character is '_' or '$' or '@')
            {
                var cursor = index + 1;
                while (cursor < end && (char.IsLetterOrDigit(code[cursor]) || code[cursor] is '_' or '$'
                                        || (grammar.Keys && code[cursor] is '-' or '.')))
                    cursor++;
                var word = code.Substring(index, cursor - index);
                if (grammar.Keys && StartsLine(index) && FollowedByKeySeparator(cursor, false))
                    tokens.Add(new SyntaxToken(index, cursor - index, SyntaxKind.Property));
                else if (grammar.Keywords.Contains(word))
                    tokens.Add(new SyntaxToken(index, cursor - index, SyntaxKind.Keyword));
                else if (grammar.CapitalizedTypes && word.Length > 1 && char.IsUpper(word[0]))
                    tokens.Add(new SyntaxToken(index, cursor - index, SyntaxKind.Type));
                index = cursor;
                continue;
            }

            index++;
        }
        return tokens;
    }

    /// <summary>Whole lines of a unified diff: <c>+</c> added, <c>-</c> removed, <c>@@</c> hunks and file headers.</summary>
    private static List<SyntaxToken> DiffTokens(string code)
    {
        var tokens = new List<SyntaxToken>();
        var lineStart = 0;
        while (lineStart < code.Length)
        {
            var lineEnd = code.IndexOf('\n', lineStart);
            if (lineEnd < 0) lineEnd = code.Length;
            var line = code.AsSpan(lineStart, lineEnd - lineStart);
            SyntaxKind? kind = null;
            if (line.StartsWith("+++") || line.StartsWith("---") || line.StartsWith("@@") || line.StartsWith("diff ") || line.StartsWith("index "))
                kind = SyntaxKind.Meta;
            else if (line.StartsWith("+")) kind = SyntaxKind.Inserted;
            else if (line.StartsWith("-")) kind = SyntaxKind.Deleted;
            if (kind is { } k && line.Length > 0) tokens.Add(new SyntaxToken(lineStart, line.Length, k));
            lineStart = lineEnd + 1;
        }
        return tokens;
    }
}
