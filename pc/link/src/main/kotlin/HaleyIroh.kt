import computer.iroh.*
import java.util.Base64
import kotlinx.coroutines.*

/** Private pipes to the Windows app. No socket listening on localhost. */
fun main() = runBlocking {
    val input = System.`in`.bufferedReader()
    val alpn = "haley/sync/1".toByteArray()
    val seed = Base64.getUrlDecoder().decode(input.readLine())
    val relays = input.readLine().split(" ").filter { it.isNotEmpty() }
    val mode = if (relays.isEmpty()) RelayMode.defaultMode() else RelayMode.custom(RelayMap.fromUrls(relays))
    val ep = Endpoint.bind(EndpointOptions(secretKey = seed, alpns = listOf(alpn), relayMode = mode))
    val encoder = Base64.getUrlEncoder()
    println(encoder.encodeToString(ep.id().toBytes()))
    try {
        while (true) {
            val incoming = ep.acceptNext() ?: break
            try {
                val conn = withTimeout(10000L) { incoming.accept().connect() }
                try {
                    val stream = withTimeout(10000L) { conn.acceptBi() }
                    val request = withTimeout(10000L) { stream.recv().readToEnd(8388608u) }
                    println(encoder.encodeToString(conn.remoteId().toBytes()) + " " + encoder.encodeToString(request))
                    val line = input.readLine() ?: break
                    if (line == "-") continue
                    val response = Base64.getUrlDecoder().decode(line)
                    require(response.size <= 8388608)
                    withTimeout(15000L) {
                        stream.send().apply { writeAll(response); finish(); stopped() }
                    }
                } finally { conn.close(0L, byteArrayOf()) }
            } catch (_: Exception) {
                // A disconnected or malformed peer does not end the listener.
            }
        }
    } finally { ep.shutdown() }
}
