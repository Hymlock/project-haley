package com.privateagent.private_agent

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import androidx.core.content.FileProvider
import com.local.haley.agent.HaleyAssistantSessionService
import com.local.haley.agent.HaleyPanelGlyph
import java.io.File
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

/**
 * What the wake panel's "+" opens, over whatever app is in front (never Haley's own screen):
 *
 *  - text:  a small typing box that uses the phone's own keyboard;
 *  - file:  Android's file picker (one or several files or pictures);
 *  - photo, video: the phone's camera app, for one shot or one clip.
 *
 * Hearing is off while this is open (the panel holds the microphone for nobody). Whatever the
 * owner does here, [HaleyAssistantSessionService.inputDone] is told exactly once, which turns
 * hearing back on and brings the panel back in the same conversation. Typed words run like a
 * spoken request. Files, photos and videos go into Haley's share inbox, the same private place
 * "Share to Haley" uses; nothing is read or sent here.
 */
class HaleyPanelInputActivity : Activity() {
    private var reported = false
    private var field: EditText? = null
    private var capture: File? = null
    private var mode = "text"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        mode = intent?.getStringExtra("mode") ?: "text"
        capture = savedInstanceState?.getString("capture")?.let { File(it) }
        // One at a time: a quick second tap on "+" left a second box under the first (phone, Dec 12).
        // What was typed in the earlier one and not sent comes along.
        val earlier = open?.get()?.takeIf { it !== this && !it.isFinishing }
        open = WeakReference(this)
        val unsent = earlier?.field?.text?.toString().orEmpty()
        if (earlier != null) { earlier.reported = true; earlier.finish() }
        if (savedInstanceState?.getBoolean("asked") == true) return // the picker is still open
        try {
            when (mode) {
                "text" -> typingBox(unsent)
                "file" -> startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                    .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true), PICK)
                "photo", "video" -> camera(mode == "video")
                else -> done(null, 0, null)
            }
        } catch (_: ActivityNotFoundException) {
            done(null, 0, if (mode == "file") "This phone has no file picker I can open." else "This phone has no camera app I can open.")
        } catch (_: SecurityException) {
            // Android refuses another app's camera when Haley's own camera permission is declared but off.
            done(null, 0, "Allow the camera for Haley in her settings first, then try again.")
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean("asked", mode != "text")
        capture?.let { outState.putString("capture", it.path) }
    }

    private fun camera(video: Boolean) {
        val dir = File(cacheDir, "panel-capture").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() } // an abandoned earlier shot
        val file = File(dir, if (video) "Video from Haley panel.mp4" else "Photo from Haley panel.jpg")
        capture = file
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val ask = Intent(if (video) MediaStore.ACTION_VIDEO_CAPTURE else MediaStore.ACTION_IMAGE_CAPTURE)
            .putExtra(MediaStore.EXTRA_OUTPUT, uri)
            .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        if (video) ask.putExtra(MediaStore.EXTRA_SIZE_LIMIT, HaleyShareFiles.MAX_FILE - 1024 * 1024)
        startActivityForResult(ask, if (video) VIDEO else PHOTO)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val shot = capture
        val uris: List<Uri> = when {
            resultCode != RESULT_OK -> emptyList()
            requestCode == PICK -> {
                val clip = data?.clipData
                if (clip != null) (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
                else listOfNotNull(data?.data)
            }
            shot != null && shot.length() > 0 ->
                listOf(FileProvider.getUriForFile(this, "$packageName.fileprovider", shot))
            else -> emptyList()
        }
        if (uris.isEmpty()) { shot?.delete(); done(null, 0, null); return }
        val what = when (requestCode) { PHOTO -> "photo"; VIDEO -> "video"; else -> "file" }
        val app = applicationContext
        Executors.newSingleThreadExecutor().execute {
            val (kept, problem) = HaleyShareFiles.accept(app, uris, null, "Haley panel", ownFiles = requestCode != PICK)
            shot?.delete()
            val words = when {
                kept == 0 -> problem ?: "I could not keep that."
                kept == 1 -> "I have the $what."
                else -> "I have $kept ${what}s."
            } + if (kept > 0 && problem != null) " $problem" else ""
            runOnUiThread { done(null, kept, words) }
        }
    }

    private fun typingBox(unsent: String) {
        val dp = resources.displayMetrics.density
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE
            or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        val root = FrameLayout(this)
        root.fitsSystemWindows = true
        root.setOnClickListener { done(null, 0, null) } // a tap outside closes without sending

        val box = LinearLayout(this)
        box.orientation = LinearLayout.HORIZONTAL
        box.gravity = Gravity.CENTER_VERTICAL
        val pad = Math.round(14 * dp)
        box.setPadding(pad, pad, pad, pad)
        box.background = GradientDrawable().apply {
            setColor(Color.argb(242, 9, 14, 23))
            cornerRadius = com.local.haley.agent.HaleyTone.RADIUS * dp
            setStroke(Math.round(dp), com.local.haley.agent.HaleyTone.accent(this@HaleyPanelInputActivity, 120))
        }
        box.isClickable = true

        val field = EditText(this)
        this.field = field
        if (unsent.isNotEmpty()) { field.setText(unsent); field.setSelection(field.text.length) }
        field.hint = "Type to Haley"
        field.setHintTextColor(Color.argb(120, 255, 255, 255))
        field.setTextColor(Color.WHITE)
        field.textSize = 17f
        field.background = null
        field.maxLines = 5
        field.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or
            InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
        field.imeOptions = EditorInfo.IME_ACTION_SEND
        field.setRawInputType(InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_AUTO_CORRECT)
        val send = { done(field.text?.toString(), 0, null) }
        field.setOnEditorActionListener { _, action, _ ->
            if (action == EditorInfo.IME_ACTION_SEND) { send(); true } else false
        }
        box.addView(field, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        box.addView(HaleyPanelGlyph.button(this, HaleyPanelGlyph.Kind.SEND, "Send to Haley") { send() })
        box.addView(HaleyPanelGlyph.button(this, HaleyPanelGlyph.Kind.CLOSE, "Close without sending") { done(null, 0, null) })

        val at = FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM)
        val margin = Math.round(12 * dp)
        at.setMargins(margin, margin, margin, margin)
        root.addView(box, at)
        setContentView(root)
        field.requestFocus()
        field.post {
            (getSystemService(INPUT_METHOD_SERVICE) as? InputMethodManager)
                ?.showSoftInput(field, InputMethodManager.SHOW_IMPLICIT)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() { done(null, 0, null) }

    /** Tells the panel once, then closes. */
    private fun done(typed: String?, kept: Int, message: String?) {
        if (!reported) {
            reported = true
            HaleyAssistantSessionService.inputDone(applicationContext, typed, kept, message)
        }
        if (!isFinishing) finish()
    }

    override fun onDestroy() {
        // Swiped away or closed by Android: hearing must still come back on.
        if (isFinishing && !reported) {
            reported = true
            HaleyAssistantSessionService.inputDone(applicationContext, null, 0, null)
        }
        super.onDestroy()
    }

    private companion object {
        var open: WeakReference<HaleyPanelInputActivity>? = null
        const val PICK = 41
        const val PHOTO = 42
        const val VIDEO = 43
    }
}
