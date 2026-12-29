package com.privateagent.private_agent

import android.graphics.Color
import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

/** A PDF from plain text. Needs no screen, so the wake card makes one too. */
object HaleyTextPdf {
    private const val MAX_PDF_CHARS = 24_000

    /** Lays reviewed text out as US-letter PDF pages. Ported from Studio
     * MainActivity.writePdf (612x792 pages, 44/46 margins, 12 pt, 700 px page body). */
    fun make(bytes: ByteArray): ByteArray? {
        val text = try {
            StandardCharsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes)).toString()
        } catch (_: CharacterCodingException) {
            return null
        }
        if (text.isBlank() || text.length > MAX_PDF_CHARS || text.indexOf('\u0000') >= 0) return null
        val pdf = PdfDocument()
        try {
            val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 12f }
            val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, 524)
                .setAlignment(Layout.Alignment.ALIGN_NORMAL).setIncludePad(false).build()
            val lines = layout.lineCount
            var first = 0
            var page = 1
            while (first < lines) {
                val top = layout.getLineTop(first)
                var end = first + 1
                while (end < lines && layout.getLineBottom(end) - top <= 700) end++
                val p = pdf.startPage(PdfDocument.PageInfo.Builder(612, 792, page++).create())
                val c = p.canvas
                c.drawColor(Color.WHITE)
                c.clipRect(44, 46, 568, 46 + layout.getLineBottom(end - 1) - top)
                c.translate(44f, (46 - top).toFloat())
                layout.draw(c)
                pdf.finishPage(p)
                first = end
            }
            return ByteArrayOutputStream().also { pdf.writeTo(it) }.toByteArray()
        } finally {
            pdf.close()
        }
    }
}
