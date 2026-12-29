package com.privateagent.private_agent

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.CalendarContract.Attendees
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import android.provider.CalendarContract.Reminders
import java.util.TimeZone

/**
 * Adds, moves and removes events straight in the phone's calendar store, the way assistants are meant
 * to (owner, Dec 12): every calendar app on the phone shows that store, and it syncs by itself. Each
 * change is read back before it is said. A repeating event, or one with guests (who would be written
 * to), is left to the Calendar app.
 */
internal object HaleyCalendarWrite {
    internal val NEEDED = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
    class Refused(val code: String) : Exception(code)

    fun allowed(c: Context) = NEEDED.all { c.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    /** The calendars the owner can add to and has showing. */
    fun calendars(c: Context): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        c.contentResolver.query(Calendars.CONTENT_URI,
            arrayOf(Calendars._ID, Calendars.CALENDAR_DISPLAY_NAME, Calendars.ACCOUNT_NAME, Calendars.IS_PRIMARY),
            "${Calendars.VISIBLE} = 1 AND ${Calendars.CALENDAR_ACCESS_LEVEL} >= ${Calendars.CAL_ACCESS_CONTRIBUTOR}",
            null, "${Calendars.IS_PRIMARY} DESC, ${Calendars._ID} ASC")?.use {
            while (it.moveToNext()) out.add(mapOf("id" to it.getLong(0), "name" to (it.getString(1) ?: ""),
                "account" to (it.getString(2) ?: ""), "primary" to (it.getInt(3) == 1)))
        }
        return out
    }

    private fun times(v: ContentValues, begin: Long, end: Long, allDay: Boolean) {
        v.put(Events.DTSTART, begin)
        v.put(Events.DTEND, end)
        v.put(Events.ALL_DAY, if (allDay) 1 else 0)
        // An all-day event runs from midnight to midnight in UTC, by Android's own rule.
        v.put(Events.EVENT_TIMEZONE, if (allDay) "UTC" else TimeZone.getDefault().id)
    }

    /** The new event's id, once it can be read back. */
    fun add(c: Context, calendar: Long, title: String, begin: Long, end: Long, allDay: Boolean, remind: Int?): Long {
        val v = ContentValues()
        v.put(Events.CALENDAR_ID, calendar)
        v.put(Events.TITLE, title)
        times(v, begin, end, allDay)
        val id = c.contentResolver.insert(Events.CONTENT_URI, v)?.lastPathSegment?.toLongOrNull() ?: throw Refused("REFUSED")
        if (remind != null) runCatching { remind(c, id, remind, Reminders.METHOD_ALERT) }
        if (row(c, id) == null) throw Refused("REFUSED")
        return id
    }

    private fun remind(c: Context, event: Long, minutes: Int, method: Int) {
        val v = ContentValues()
        v.put(Reminders.EVENT_ID, event)
        v.put(Reminders.MINUTES, minutes)
        v.put(Reminders.METHOD, method)
        c.contentResolver.insert(Reminders.CONTENT_URI, v)
    }

    private val KEPT = arrayOf(Events.CALENDAR_ID, Events.TITLE, Events.DESCRIPTION, Events.EVENT_LOCATION, Events.EVENT_COLOR_KEY,
        Events.DTSTART, Events.DTEND, Events.ALL_DAY, Events.EVENT_TIMEZONE, Events.EVENT_END_TIMEZONE, Events.AVAILABILITY, Events.ACCESS_LEVEL)
    private val NUMBERS = setOf(Events.CALENDAR_ID, Events.DTSTART, Events.DTEND, Events.ALL_DAY, Events.AVAILABILITY, Events.ACCESS_LEVEL)

    private fun uri(id: Long): Uri = ContentUris.withAppendedId(Events.CONTENT_URI, id)

    /** What has to be put back to have the event again, or null when there is no such event. */
    fun row(c: Context, id: Long): Map<String, Any?>? =
        c.contentResolver.query(uri(id), KEPT, "${Events.DELETED} = 0", null, null)?.use { q ->
            if (!q.moveToFirst()) return null
            KEPT.withIndex().associate { (i, name) -> name to if (q.isNull(i)) null else if (name in NUMBERS) q.getLong(i) else q.getString(i) }
        }

    /** The event as it stands, refused when changing it here would reach further than this one event. */
    private fun own(c: Context, id: Long): Map<String, Any?> {
        val was = row(c, id) ?: throw Refused("GONE")
        c.contentResolver.query(uri(id), arrayOf(Events.RRULE, Events.RDATE, Events.ORIGINAL_ID, Events.CALENDAR_ACCESS_LEVEL, Events.IS_ORGANIZER), null, null, null)?.use {
            if (it.moveToFirst()) {
                if (!it.getString(0).isNullOrEmpty() || !it.getString(1).isNullOrEmpty() || !it.isNull(2)) throw Refused("SERIES")
                if (it.getInt(3) < Calendars.CAL_ACCESS_CONTRIBUTOR) throw Refused("READONLY")
                // Somebody else's event, its guest list hidden: their copy would put it back as it was.
                if (it.getString(4) == "0") throw Refused("GUESTS")
            }
        }
        // The organizer is listed as a guest of their own event: more than one means somebody else is.
        c.contentResolver.query(Attendees.CONTENT_URI, arrayOf(Attendees._ID), "${Attendees.EVENT_ID} = ?", arrayOf("$id"), null)?.use {
            if (it.count > 1) throw Refused("GUESTS")
        }
        return was
    }

    /** [from]: where it has to stand for this to be done at all, so an undo never moves what the owner moved since. */
    fun move(c: Context, id: Long, begin: Long, end: Long, allDay: Boolean, from: Long?): Map<String, Any?> {
        val was = own(c, id)
        if (from != null && was[Events.DTSTART] != from) throw Refused("MOVED")
        val v = ContentValues()
        times(v, begin, end, allDay)
        if (c.contentResolver.update(uri(id), v, null, null) != 1 || (row(c, id)?.get(Events.DTSTART) as? Long) != begin) throw Refused("REFUSED")
        return was
    }

    fun remove(c: Context, id: Long): Map<String, Any?> {
        val was = own(c, id).toMutableMap()
        was["reminders"] = c.contentResolver.query(Reminders.CONTENT_URI, arrayOf(Reminders.MINUTES, Reminders.METHOD),
            "${Reminders.EVENT_ID} = ?", arrayOf("$id"), null)?.use { q ->
            ArrayList<List<Int>>().also { while (q.moveToNext()) it.add(listOf(q.getInt(0), q.getInt(1))) }
        } ?: emptyList<List<Int>>()
        if (c.contentResolver.delete(uri(id), null, null) != 1 || row(c, id) != null) throw Refused("REFUSED")
        return was
    }

    fun putBack(c: Context, was: Map<*, *>): Long {
        val v = ContentValues()
        for (name in KEPT) when (val x = was[name]) {
            is Number -> v.put(name, x.toLong())
            is String -> v.put(name, x)
        }
        val id = c.contentResolver.insert(Events.CONTENT_URI, v)?.lastPathSegment?.toLongOrNull() ?: throw Refused("REFUSED")
        for (r in (was["reminders"] as? List<*>).orEmpty()) {
            val (minutes, method) = (r as? List<*>)?.mapNotNull { (it as? Number)?.toInt() }?.takeIf { it.size == 2 } ?: continue
            runCatching { remind(c, id, minutes, method) }
        }
        if (row(c, id) == null) throw Refused("REFUSED")
        return id
    }

    private var waiting: ((Boolean) -> Unit)? = null
    internal var asking = false

    /** Android's own question, over whatever is in front: the wake card has no screen to ask from. Main thread. */
    fun ask(c: Context, told: (Boolean) -> Unit) {
        if (allowed(c)) { told(true); return }
        waiting?.invoke(false)
        waiting = told
        asking = false
        try {
            c.startActivity(Intent(c, HaleyCalendarAskActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION))
        } catch (_: RuntimeException) { answered(false) }
        // Never opened (Android dropped it), or left unanswered: the request is answered all the same.
        val main = android.os.Handler(android.os.Looper.getMainLooper())
        main.postDelayed({ if (waiting === told && !asking) answered(allowed(c)) }, 8_000)
        main.postDelayed({ if (waiting === told) answered(allowed(c)) }, 90_000)
    }

    internal fun answered(ok: Boolean) { val told = waiting; waiting = null; told?.invoke(ok) }
}

/** Nothing but Android's calendar question; with reading already allowed, Android answers it by itself. */
class HaleyCalendarAskActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        HaleyCalendarWrite.asking = true
        if (state == null) requestPermissions(HaleyCalendarWrite.NEEDED, 0x4341)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        HaleyCalendarWrite.answered(HaleyCalendarWrite.allowed(this))
        finish()
    }
}
