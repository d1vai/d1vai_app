package ai.d1v.android.demo

import ai.d1v.android.data.D1vClient
import ai.d1v.android.data.Secrets
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody

/**
 * The app without a server: the real client, with every request answered from here. Each feature
 * registers its own endpoints (`DemoProjects.kt`, …) with replies shaped like the backend's, so the
 * real parsing runs too. Debug builds only. All names and addresses are made up.
 */
internal class Demo {
    class Call(val request: Request, val params: List<String>) {
        val query: (String) -> String? = { request.url.queryParameter(it) }
        val body: String get() = okio.Buffer().also { request.body?.writeTo(it) }.readUtf8()
    }
    private class Answer(val method: String, val pattern: Regex, val reply: (Call) -> String)
    private val answers = mutableListOf<Answer>()
    /** `on("GET", "/api/projects/{id}") { call -> """{"id":"${call.params[0]}"}""" }`: the JSON of `data`. Later wins. */
    fun on(method: String, path: String, reply: (Call) -> String) {
        answers.add(0, Answer(method, Regex(path.split(Regex("\\{[^}]*\\}")).joinToString("([^/]+)") { Regex.escape(it) }), reply))
    }
    /** The projects behind `/api/projects/{id}`, set by `projectDemo` and changed by the data screens. */
    var demoProjects = mutableMapOf<String, org.json.JSONObject>()
    /** Requests nothing answers get a 404; the tests list them. */
    val missing = mutableSetOf<String>()

    private val interceptor = Interceptor { chain ->
        val request = chain.request(); val path = request.url.encodedPath
        val hit = answers.firstNotNullOfOrNull { a -> if (a.method == request.method) a.pattern.matchEntire(path)?.let { a to it.groupValues.drop(1) } else null }
        if (hit == null) synchronized(missing) { missing += "${request.method} $path" }
        val json = if (hit == null) """{"code":404,"msg":"Not in the demo","data":null}""" else """{"code":0,"msg":"ok","data":${hit.first.reply(Call(request, hit.second))}}"""
        Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(if (hit == null) 404 else 200).message("demo")
            .body(json.toResponseBody("application/json".toMediaType())).build()
    }

    fun client(signedIn: Boolean = true): D1vClient {
        val saved = mutableMapOf<String, String?>("token" to if (signedIn) "demo-token" else null)
        return D1vClient(object : Secrets {
            override fun get(name: String) = saved[name]
            override fun set(name: String, value: String?) { saved[name] = value }
        }, "https://api.d1v.ai".toHttpUrl(), OkHttpClient.Builder().addInterceptor(interceptor).build())
    }

    companion object {
        fun standard() = Demo().apply {
            projectsDemo(); projectDemo(); projectDataDemo(); chatDemo(); communityDemo(); accountDemo(); signInDemo()
        }
    }
}
