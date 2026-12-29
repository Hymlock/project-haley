// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office

import android.util.Log

/**
 * Trial-only input trace for the live Office page (Motorola touch investigation). It logs
 * numbers and states only: never document text, names or paths. [ON] is false in a release.
 */
object OfficeTrace {
    const val ON = false
    private const val TAG = "HaleyOfficeTrace"

    @JvmStatic
    fun log(event: String, vararg fields: Pair<String, Any?>) {
        if (!ON) return
        Log.i(TAG, buildString {
            append(event)
            for ((k, v) in fields) append(' ').append(k).append('=').append(v)
        })
    }

    /** A stable short id for an object (a token or a view), never its contents. */
    @JvmStatic
    fun id(o: Any?): String = if (o == null) "null" else Integer.toHexString(System.identityHashCode(o))
}
