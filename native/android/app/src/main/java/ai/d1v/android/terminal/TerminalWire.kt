package ai.d1v.android.terminal

import java.net.URI
import okhttp3.HttpUrl.Companion.toHttpUrl
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject

internal object TerminalWire {
    const val protocol = "d1v-terminal.v1"
    const val packet = 65536
    fun control(kind: String, vararg pairs: Pair<String, Any>): String =
        JSONObject().put("type",kind).apply { pairs.forEach { (k,v) -> put(k,v) } }.toString()
    fun size(kind: String, cols: Int, rows: Int): String {
        require(kind in setOf("open", "resize") && cols in 1..1000 && rows in 1..500)
        return if (kind == "open") control(kind,"version" to 1, "cols" to cols,"rows" to rows,"term" to "xterm-256color")
               else control(kind,"cols" to cols,"rows" to rows)
    }
    fun input(bytes: ByteArray): Sequence<ByteString> = sequence {
        var offset=0
        while (offset < bytes.size) {
            val n=minOf(packet, bytes.size-offset)
            yield(ByteArray(n+1).also { bytes.copyInto(it,1,offset,offset+n) }.toByteString())
            offset+=n
        }
    }
    fun output(frame: ByteString): ByteArray {
        require(frame.size in 1..(packet+1) && frame[0].toInt()==1) { "Unexpected terminal channel" }
        return frame.substring(1).toByteArray()
    }
    /** Only a short-lived single-use ticket is sent to a URL returned by an authenticated REST call.
     * Never attach the account Bearer token, cookies, or follow redirects on this socket. */
    fun ticketUrl(raw: String, ticket: String): String {
        val uri=URI(raw)
        require(uri.scheme.equals("wss",true) && !uri.host.isNullOrBlank() && uri.rawUserInfo==null && uri.rawFragment==null)
        require(ticket.isNotBlank() && ticket.length<=8192 && ticket.none { it.code < 32 })
        return ("https:" + raw.substringAfter(':')).toHttpUrl().newBuilder().setQueryParameter("ticket",ticket)
            .build().toString().replaceFirst("https:", "wss:")
    }
}
