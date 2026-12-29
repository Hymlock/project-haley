package com.privateagent.private_agent

import android.Manifest
import android.app.KeyguardManager
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.provider.CalendarContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * haley/calendar: reads the owner's own calendar on the phone (Android's calendar provider, every
 * account the Calendar app shows). "granted" says whether Android's calendar permission is on;
 * "events" lists what falls between two times, earliest first. Adding, moving and removing an
 * event is HaleyCalendarWrite. The permission to read is asked for on Haley's screen, the one to
 * change events when the owner first asks for a change.
 */
internal object HaleyCalendarChannel {
    private fun unlocked(context: Context): Boolean {
        val km = context.getSystemService(KeyguardManager::class.java) ?: return false
        return !km.isDeviceLocked && !km.isKeyguardLocked
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/calendar").setMethodCallHandler { call, result ->
            val granted = app.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED
            when (call.method) {
                "granted" -> result.success(granted)
                // While the phone is locked: only when the next thing begins, never what it is.
                "nextBegin" -> {
                    if (!granted) { result.success(null); return@setMethodCallHandler }
                    val from = System.currentTimeMillis()
                    val to = from + (call.argument<Number>("within")?.toLong() ?: 0L).coerceIn(0L, 24L * 60 * 60 * 1000)
                    Thread {
                        val begin = runCatching {
                            val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().also {
                                ContentUris.appendId(it, from); ContentUris.appendId(it, to)
                            }.build()
                            app.contentResolver.query(uri, arrayOf(CalendarContract.Instances.BEGIN),
                                "${CalendarContract.Instances.VISIBLE} = 1 AND ${CalendarContract.Instances.ALL_DAY} = 0 AND ${CalendarContract.Instances.BEGIN} >= $from",
                                null, "${CalendarContract.Instances.BEGIN} ASC")?.use { c -> if (c.moveToFirst()) c.getLong(0) else null }
                        }.getOrNull()
                        android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(begin) }
                    }.start()
                }
                "events" -> {
                    if (!granted) { result.error("DENIED", "Calendar access is off.", null); return@setMethodCallHandler }
                    if (!unlocked(app)) { result.error("LOCKED", "Unlock your phone first.", null); return@setMethodCallHandler }
                    val from = call.argument<Number>("from")?.toLong() ?: 0L
                    val to = call.argument<Number>("to")?.toLong() ?: 0L
                    val most = (call.argument<Number>("most")?.toInt() ?: 40).coerceIn(1, 1000)
                    if (from <= 0L || to < from || to - from > 101L * 24 * 60 * 60 * 1000) {
                        result.error("RANGE", "The calendar range is not supported.", null)
                        return@setMethodCallHandler
                    }
                    Thread {
                        val out = ArrayList<Map<String, Any?>>()
                        val failed = runCatching {
                            val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().also {
                                ContentUris.appendId(it, from); ContentUris.appendId(it, to)
                            }.build()
                            app.contentResolver.query(uri, arrayOf(
                                CalendarContract.Instances.TITLE, CalendarContract.Instances.BEGIN, CalendarContract.Instances.END,
                                CalendarContract.Instances.ALL_DAY, CalendarContract.Instances.EVENT_LOCATION, CalendarContract.Instances.EVENT_ID),
                                "${CalendarContract.Instances.VISIBLE} = 1", null, "${CalendarContract.Instances.BEGIN} ASC")?.use { c ->
                                while (c.moveToNext() && out.size < most) {
                                    out.add(mapOf("title" to (c.getString(0) ?: ""), "begin" to c.getLong(1), "end" to c.getLong(2),
                                        "allDay" to (c.getInt(3) == 1), "where" to (c.getString(4) ?: ""), "id" to c.getLong(5)))
                                }
                            } ?: error("Calendar provider did not return a cursor")
                        }.isFailure
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            when {
                                !unlocked(app) -> result.error("LOCKED", "Unlock your phone first.", null)
                                app.checkSelfPermission(Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED ->
                                    result.error("DENIED", "Calendar access is off.", null)
                                failed -> result.error("UNREADABLE", "The calendar could not be read.", null)
                                else -> result.success(out)
                            }
                        }
                    }.start()
                }
                "mayWrite" -> if (!unlocked(app)) result.error("LOCKED", "Unlock your phone first.", null)
                    else HaleyCalendarWrite.ask(app) { result.success(it) }
                "calendars", "add", "move", "remove", "putBack" -> {
                    if (!HaleyCalendarWrite.allowed(app)) { result.error("DENIED", "Calendar access is off.", null); return@setMethodCallHandler }
                    if (!unlocked(app)) { result.error("LOCKED", "Unlock your phone first.", null); return@setMethodCallHandler }
                    val id = call.argument<Number>("id")?.toLong() ?: 0L
                    val begin = call.argument<Number>("begin")?.toLong() ?: 0L
                    val end = call.argument<Number>("end")?.toLong() ?: 0L
                    val allDay = call.argument<Boolean>("allDay") ?: false
                    Thread {
                        val done = runCatching<Any?> {
                            when (call.method) {
                                "calendars" -> HaleyCalendarWrite.calendars(app)
                                "add" -> HaleyCalendarWrite.add(app, call.argument<Number>("calendar")!!.toLong(), call.argument<String>("title")!!,
                                    begin, end, allDay, call.argument<Number>("remind")?.toInt())
                                "move" -> HaleyCalendarWrite.move(app, id, begin, end, allDay, call.argument<Number>("from")?.toLong())
                                "remove" -> HaleyCalendarWrite.remove(app, id)
                                else -> HaleyCalendarWrite.putBack(app, call.argument<Map<*, *>>("event")!!)
                            }
                        }
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            done.fold({ result.success(it) }, { result.error((it as? HaleyCalendarWrite.Refused)?.code ?: "REFUSED", "The calendar was not changed.", null) })
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }
}
