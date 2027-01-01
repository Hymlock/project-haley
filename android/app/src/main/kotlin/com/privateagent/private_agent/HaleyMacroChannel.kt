package com.privateagent.private_agent

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Macro recording for the headless engine: the same three methods MainActivity's
 * com.privateagent/accessibility handler offers, answered straight from the screen-control
 * service, so "record macro ..." and "save macro" work with Haley's screen closed. The steps of a
 * saved skill (tap, type, scroll) act on the app under her card, only while the phone is unlocked.
 */
object HaleyMacroChannel {
    @JvmStatic
    fun register(app: android.content.Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.privateagent/accessibility").setMethodCallHandler { call, result ->
            val s = AgentAccessibilityService.instance
            /** The card steps aside, [step] acts on the app under it, and its answer brings the card back. */
            fun under(whole: Boolean, step: (AgentAccessibilityService, MethodChannel.Result) -> Unit) {
                if (s == null) { result.error("SERVICE_OFF", "Accessibility service is not enabled", null); return }
                val lock = app.getSystemService(android.app.KeyguardManager::class.java)
                if (lock?.isKeyguardLocked != false) { result.success(false); return }
                com.local.haley.agent.HaleyCardCover.seen(app, whole) { done ->
                    val end = object : MethodChannel.Result {
                        override fun success(r: Any?) { done.run(); result.success(r) }
                        override fun error(c: String, m: String?, d: Any?) { done.run(); result.error(c, m, d) }
                        override fun notImplemented() { done.run(); result.notImplemented() }
                    }
                    try { step(s, end) } catch (e: RuntimeException) { end.error("STEP_FAILED", e.message, null) }
                }
            }
            when (call.method) {
                "startMacroRecording" ->
                    if (s == null) result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                    else { s.startMacroRecording(); result.success(true) }
                "stopMacroRecording" ->
                    if (s == null) result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                    else result.success(s.stopMacroRecording())
                "isMacroRecording" -> result.success(s?.getMacroRecordingStatus() ?: false)
                // The owner's yes to a read-back on the card sends the text, as on her screen.
                "sendSms" -> HaleySms.send(app, call.argument("to"), call.argument("body"), call.argument("who"), call.argument("attempt")) { result.success(it) }
                // "Take a screenshot" from the card: of what is under it, so the card steps out first.
                "takeScreenshot" ->
                    if (s == null) result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                    else com.local.haley.agent.HaleyCardCover.around { done ->
                        s.takeScreenshotBase64(object : MethodChannel.Result {
                            override fun success(r: Any?) { done.run(); result.success(r) }
                            override fun error(c: String, m: String?, d: Any?) { done.run(); result.error(c, m, d) }
                            override fun notImplemented() { done.run(); result.notImplemented() }
                        })
                    }
                "frontPackage", "appInFront" ->
                    if (s == null) result.success(null)
                    else com.local.haley.agent.HaleyCardCover.seen(app, false) { done ->
                        val front = try { s.packageUnderCard() } catch (_: RuntimeException) { null } finally { done.run() }
                        result.success(front)
                    }
                "homePackages" -> result.success(s?.homePackages() ?: emptyList<String>())
                // Reading and tapping the home screen, for starting a home-screen shortcut by its
                // name from the card when Haley's shell is off (owner, Dec 9).
                "isServiceEnabled" -> result.success(AgentAccessibilityService.isConnected)
                // Same status read as Settings. It does not grant access or read notifications.
                "isNotificationListenerEnabled" ->
                    result.success(com.local.haley.agent.HaleyNotificationGrant.granted(app))
                "screenHelp" -> com.local.haley.agent.HaleyScreenHelp.read(app, call.argument<Boolean>("readText") == true) { result.success(it) }
                "dumpScreen" ->
                    if (s == null) result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                    else com.local.haley.agent.HaleyCardCover.seen(app, false) { done ->
                        // Under the card is the app the owner means, never the card's own words.
                        try { result.success(s.dumpScreen(call.argument<String>("formWindow"))) } catch (e: Exception) { result.error("DUMP_FAILED", e.message, null) } finally { done.run() }
                    }
                "clickAt" -> {
                    // A tap asked for one app, within a time: it is left when either has gone by the
                    // moment it would land (her look at where Clock landed, Dec 31: a late tap must
                    // never hit what the owner has open by then).
                    val only = call.argument<String>("package")
                    val by = call.argument<Number>("withinMs")?.let { android.os.SystemClock.uptimeMillis() + it.toLong() }
                    under(true) { it, end ->
                        if (by != null && android.os.SystemClock.uptimeMillis() > by || only != null && it.packageUnderCard() != only) end.success(false)
                        else it.clickAt((call.argument<Number>("x") ?: 0).toFloat(), (call.argument<Number>("y") ?: 0).toFloat(), end)
                    }
                }
                "press" -> under(true) { it, end ->
                    it.press(call.argument<Number>("x")?.toInt() ?: 0, call.argument<Number>("y")?.toInt() ?: 0, end)
                }
                "screenMark" ->
                    if (s == null) result.success(null)
                    else com.local.haley.agent.HaleyCardCover.seen(app, true) { done ->
                        val mark = try { s.screenMark() } catch (_: RuntimeException) { null } finally { done.run() }
                        result.success(mark)
                    }
                "ownerOnly" ->
                    if (s == null) result.success(null)
                    else com.local.haley.agent.HaleyCardCover.seen(app, false) { done ->
                        val own = try { s.ownerOnlyWhy() } catch (_: RuntimeException) { null } finally { done.run() }
                        result.success(own)
                    }
                "typeText" -> under(false) { it, end ->
                    val text = call.argument<String>("text") ?: ""
                    val x = call.argument<Number>("x")?.toInt()
                    val y = call.argument<Number>("y")?.toInt()
                    // With a place: into that very box, as on her screen (filling a form).
                    end.success(if (x != null && y != null) it.typeAt(x, y, text, call.argument("box"), call.argument<String>("formWindow")) else it.typeText(text))
                }
                "scroll" -> under(true) { it, end ->
                    if (it.ownerOnlyScreen()) end.success(false) else it.scroll(call.argument<String>("direction") ?: "down", end)
                }
                "swipe" -> under(true) { it, end ->
                    fun at(name: String) = (call.argument<Number>(name) ?: 0).toFloat()
                    if (it.ownerOnlyScreen()) end.success(false)
                    else it.swipe(at("startX"), at("startY"), at("endX"), at("endY"), (call.argument<Number>("durationMs") ?: 350).toLong(), end)
                }
                "move" -> {
                    val way = call.argument<String>("way") ?: "down"
                    val times = call.argument<Number>("times")?.toInt() ?: 1
                    // Stopping does not wait for the card to step aside again.
                    if (s == null || way == "stop") com.local.haley.agent.HaleyScreenScroll.move(app, way, times) { result.success(if (s == null) "off" else it) }
                    else com.local.haley.agent.HaleyCardCover.seen(app, true) { done -> // a finger may move the page right under the card
                        com.local.haley.agent.HaleyScreenScroll.move(app, way, times) { done.run(); result.success(it) }
                    }
                }
                "getBatteryStatus" -> {
                    val b = app.getSystemService(android.os.BatteryManager::class.java)
                    result.success(mapOf("level" to (b?.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1),
                        "isCharging" to (b?.isCharging ?: false)))
                }
                "closeRecent" -> HaleyRecents.close(app, call.argument("package"), call.argument("label")) { result.success(it) }
                "setTorch" -> result.success(com.local.haley.agent.HaleyTorch.set(app, call.argument<Boolean>("enable") ?: false))
                "pressKey" ->
                    if (s == null) result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                    // Back belongs to the app behind the card: on top, the card would close instead.
                    else if (call.argument<String>("key") == "back") com.local.haley.agent.HaleyCardCover.around { done ->
                        val pressed = s.pressKey("back")
                        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(done, 400)
                        result.success(pressed)
                    }
                    else result.success(s.pressKey(call.argument<String>("key") ?: ""))
                else -> result.notImplemented()
            }
        }
    }
}
