package dev.meain.dashy

/** What a coloured run of code is. Anything not covered by a run is plain text. */
enum class Tok { Keyword, Type, String, Comment, Number, Literal, Key }

data class CodeRun(val start: Int, val end: Int, val tok: Tok)

/** The syntax rules of one language family. */
private class Lang(
    val keywords: Set<String>,
    val literals: Set<String> = setOf("true", "false", "null", "nil", "None", "True", "False", "undefined", "NaN"),
    val line: List<String> = listOf("//"),
    val block: Pair<String, String>? = "/*" to "*/",
    val quotes: String = "\"'",
    val multi: List<String> = emptyList(),
    val caseless: Boolean = false,
    val types: Boolean = true,
    val keys: Boolean = false,
)

private fun words(s: String) = s.split(' ', '\n').filter { it.isNotEmpty() }.toSet()

private val cLike = words("if else for while do switch case default break continue return in is as new delete this super throw try catch finally class interface enum extends implements import export from package const let var static public private protected internal abstract final override async await yield typeof instanceof void function fun val when object companion where with")
private val swift = words("if else for while repeat switch case default break continue return in is as try catch throw throws rethrows defer guard let var func class struct enum protocol extension import init deinit self Self super static public private fileprivate internal open final override async await actor some any where typealias associatedtype subscript inout lazy weak unowned mutating nonmutating @MainActor @State")
private val go = words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var")
private val rust = words("as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while")
private val python = words("and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case")
private val shell = words("if then else elif fi for while until do done case esac in function return local export source alias unset set echo cd exit read test select time")
private val sql = words("select from where group by order having join left right inner outer full cross on as and or not in is null like between insert into values update set delete create alter drop table index view primary key foreign references distinct union all limit offset case when then else end count sum avg min max with desc asc exists")
private val ruby = words("def end class module if elsif else unless while until for in do begin rescue ensure return yield self super require include extend attr_accessor lambda proc and or not then case when nil")
private val java = words("abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for goto if implements import instanceof int interface long native new package private protected public return short static strictfp super switch synchronized this throw throws transient try void volatile while var record sealed permits using namespace struct readonly string object bool async await get set override virtual")
private val cWords = words("auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while class namespace template typename using public private protected virtual new delete this nullptr bool true false constexpr noexcept operator")

private val cStyle = Lang(cLike, multi = listOf("`"))
private val langs: Map<String, Lang> = buildMap {
    fun put(lang: Lang, vararg names: String) = names.forEach { put(it, lang) }
    put(cStyle, "js", "javascript", "jsx", "ts", "typescript", "tsx", "kotlin", "kt", "dart", "scala", "groovy", "php")
    put(Lang(swift, multi = listOf("\"\"\"")), "swift")
    put(Lang(go, multi = listOf("`"), quotes = "\"'"), "go", "golang")
    put(Lang(rust), "rust", "rs")
    put(Lang(java), "java", "cs", "csharp")
    put(Lang(cWords), "c", "cpp", "c++", "h", "hpp", "objc", "objective-c", "cc")
    put(Lang(python, line = listOf("#"), block = null, multi = listOf("\"\"\"", "'''")), "py", "python")
    put(Lang(shell, line = listOf("#"), block = null, literals = setOf("true", "false")), "sh", "bash", "zsh", "shell", "console", "fish")
    put(Lang(sql, line = listOf("--"), block = "/*" to "*/", caseless = true, types = false, quotes = "'\""), "sql", "postgres", "mysql", "sqlite")
    put(Lang(ruby, line = listOf("#"), block = null), "rb", "ruby")
    put(Lang(words("function end local if then else elseif for while do repeat until return in and or not break"), line = listOf("--"), block = null), "lua")
    put(Lang(emptySet(), line = listOf("#"), block = null, keys = true, types = false, literals = setOf("true", "false", "null", "yes", "no", "on", "off", "True", "False")), "yaml", "yml", "toml", "ini", "conf", "env", "dockerfile")
    put(Lang(emptySet(), line = emptyList(), block = null, quotes = "\"", keys = true, types = false, literals = setOf("true", "false", "null")), "json", "jsonc", "json5")
    put(Lang(words("FROM RUN CMD COPY ADD ENTRYPOINT ENV EXPOSE WORKDIR ARG USER LABEL VOLUME"), line = listOf("#"), block = null), "docker")
}

/** Rules for [lang] (a fence's info string, any case), or null when it is not a language we colour. */
private fun rulesFor(lang: String): Lang? = langs[lang.trim().lowercase().substringBefore(' ').substringBefore('{')]

/** Whether [highlight] knows [lang]. */
fun canHighlight(lang: String) = rulesFor(lang) != null

/**
 * Colour runs for [text] in [lang]: comments, strings, numbers, keywords, capitalised type names and, for
 * JSON and YAML, keys. Sorted, non-overlapping, empty for unknown languages. A small scanner, not a parser,
 * so odd syntax can be mis-coloured but never fails or changes the text.
 */
fun highlight(lang: String, text: String): List<CodeRun> {
    val r = rulesFor(lang) ?: return emptyList()
    if (text.length > 60_000) return emptyList()
    val out = ArrayList<CodeRun>()
    var i = 0
    val n = text.length
    fun at(s: String) = text.startsWith(s, i)
    fun colonAfter(pos: Int): Boolean {
        var k = pos
        while (k < n && text[k] == ' ') k++
        return k < n && text[k] == ':'
    }
    fun isWord(c: Char) = c.isLetterOrDigit() || c == '_'
    while (i < n) {
        val c = text[i]
        // comments
        val lc = r.line.firstOrNull { at(it) && !(it == "#" && lang.lowercase() in setOf("sh", "bash", "zsh") && i > 0 && text[i - 1] == '$') }
        if (lc != null) {
            val e = text.indexOf('\n', i).let { if (it < 0) n else it }
            out += CodeRun(i, e, Tok.Comment); i = e; continue
        }
        val b = r.block
        if (b != null && at(b.first)) {
            val e = text.indexOf(b.second, i + b.first.length).let { if (it < 0) n else it + b.second.length }
            out += CodeRun(i, e, Tok.Comment); i = e; continue
        }
        // strings
        val m = r.multi.firstOrNull { at(it) }
        if (m != null) {
            val e = text.indexOf(m, i + m.length).let { if (it < 0) n else it + m.length }
            out += CodeRun(i, e, Tok.String); i = e; continue
        }
        if (c in r.quotes) {
            var j = i + 1
            while (j < n && text[j] != c && text[j] != '\n') { if (text[j] == '\\') j++; j++ }
            val e = minOf(if (j < n && text[j] == c) j + 1 else j, n)
            // a JSON/YAML key is a string followed by a colon
            val isKey = r.keys && colonAfter(e)
            out += CodeRun(i, e, if (isKey) Tok.Key else Tok.String); i = e; continue
        }
        // numbers (not inside a word)
        if (c.isDigit() && (i == 0 || !isWord(text[i - 1]))) {
            var j = i + 1
            while (j < n && (text[j].isLetterOrDigit() || text[j] == '.' || text[j] == '_')) j++
            out += CodeRun(i, j, Tok.Number); i = j; continue
        }
        // words
        if (c.isLetter() || c == '_' || c == '@') {
            var j = i + 1
            while (j < n && isWord(text[j])) j++
            val w = text.substring(i, j)
            val key = if (r.caseless) w.lowercase() else w
            val tok = when {
                key in r.keywords -> Tok.Keyword
                w in r.literals -> Tok.Literal
                r.keys && !r.types && colonAfter(j) && (i == 0 || text[i - 1] == '\n' || text[i - 1] == ' ' || text[i - 1] == '-') -> Tok.Key
                r.types && c.isUpperCase() && w.length > 1 && w.any { it.isLowerCase() } -> Tok.Type
                else -> null
            }
            if (tok != null) out += CodeRun(i, j, tok)
            i = j; continue
        }
        i++
    }
    return out
}
