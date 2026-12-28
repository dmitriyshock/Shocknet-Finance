package com.shocknight.finance

import android.content.Intent
import android.net.Uri
import androidx.core.content.IntentCompat
import java.util.ArrayDeque

/** In-memory delivery only. The first call to next() happens after the app
 * lock has opened. No shared URI is resolved, opened or persisted on arrival.
 */
internal class ShareInbox {
    companion object {
        const val MAX_BATCH = 12
        private const val MAX_PENDING = 4
        private const val MAX_TEXT = 2_000_000
    }

    sealed interface Part {
        data class Stream(val uri: Uri) : Part
        data class Text(val text: String, val mime: String) : Part
        data object TooMany : Part
        data object Invalid : Part
    }

    private val pending = ArrayDeque<Intent>()
    private val parts = ArrayDeque<Part>()
    private var overflow = false
    val hasNext get() = parts.isNotEmpty() || pending.isNotEmpty() || overflow

    fun offer(intent: Intent): Boolean {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) {
            return false
        }
        // Keep a strict bound even if another activity repeatedly invokes Share
        // while the phone is locked. Earlier requests retain their order.
        if (pending.size >= MAX_PENDING) overflow = true else pending.addLast(intent)
        return true
    }

    fun next(): Part? {
        if (parts.isEmpty() && pending.isNotEmpty()) {
            val intent = pending.removeFirst()
            try {
                split(intent)
            } catch (_: RuntimeException) {
                // A malformed parcel cannot discard valid later requests.
                parts.clear()
                parts.add(Part.Invalid)
            }
        }
        if (parts.isNotEmpty()) return parts.removeFirst()
        if (!overflow) return null
        overflow = false
        return Part.TooMany
    }

    fun clear() {
        pending.clear()
        parts.clear()
        overflow = false
    }

    private fun split(intent: Intent) {
        val multiple = intent.action == Intent.ACTION_SEND_MULTIPLE
        val clip = intent.clipData
        val limit = if (multiple) MAX_BATCH else 1
        val streams: List<Uri?> = when {
            intent.hasExtra(Intent.EXTRA_STREAM) -> if (multiple) {
                requireNotNull(IntentCompat.getParcelableArrayListExtra(
                    intent, Intent.EXTRA_STREAM, Uri::class.java
                ))
            } else {
                listOf(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            }
            clip != null && clip.itemCount > limit -> return parts.addLast(Part.TooMany)
            clip != null && (0 until clip.itemCount).any { clip.getItemAt(it).uri != null } ->
                List(clip.itemCount) { clip.getItemAt(it).uri }
            else -> emptyList()
        }
        if (streams.size > limit) return parts.addLast(Part.TooMany)
        if (streams.isNotEmpty()) {
            // EXTRA_STREAM and ClipData normally contain the same URIs. Pick
            // exactly one source, without dropping intentionally equal files.
            for (uri in streams) {
                if (uri == null) parts.add(Part.Invalid) else parts.add(Part.Stream(uri))
            }
            return
        }
        if (multiple) {
            val texts = intent.getCharSequenceArrayListExtra(Intent.EXTRA_TEXT)
            val limitTexts = texts?.size ?: clip?.itemCount ?: 0
            require(limitTexts > 0)
            if (limitTexts > MAX_BATCH) return parts.addLast(Part.TooMany)
            for (i in 0 until limitTexts) {
                val text = if (texts != null) texts[i] else clip?.getItemAt(i)?.text
                when {
                    text.isNullOrEmpty() -> parts.add(Part.Invalid)
                    text.length > MAX_TEXT -> parts.add(Part.TooMany)
                    else -> parts.add(Part.Text(text.toString(), "text/plain"))
                }
            }
            return
        }
        val html = intent.getStringExtra(Intent.EXTRA_HTML_TEXT)
            ?: clip?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.htmlText
        val text = html?.takeIf { it.isNotBlank() }
            ?: intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
            ?: clip?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.text
        require(text != null && text.isNotEmpty())
        if (text.length > MAX_TEXT) return parts.addLast(Part.TooMany)
        val mime = if (!html.isNullOrBlank() || intent.type == "text/html") "text/html" else "text/plain"
        parts.addLast(Part.Text(text.toString(), mime))
    }
}
