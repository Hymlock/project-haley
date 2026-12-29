// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office

/** Messages between [OfficeClient] (app process) and [OfficeService] (`:office` process). */
internal object OfficeProtocol {
    // Client to service
    /** Data: [KEY_PATH], [KEY_DARK], [KEY_READ_ONLY]. `replyTo` receives every service message. */
    const val OPEN = 1
    /** Data: [KEY_HOST_TOKEN], [KEY_DISPLAY], [KEY_KEYBOARD]; arg1/arg2: width/height. */
    const val ATTACH = 2
    /** arg1/arg2: width/height. */
    const val RESIZE = 3
    /** arg1: the attach id it ends; the service ignores a detach of an attach that is no longer shown. */
    const val DETACH = 4
    /** arg1: request id. */
    const val SAVE = 5
    /** arg1: 1 for the dark theme. */
    const val THEME = 6
    /** Data: [KEY_QUERY]; arg1: [FIND_BACKWARD] and/or [FIND_ALL] flags. */
    const val FIND = 7
    const val FIND_CLEAR = 8
    /** arg1: request id. */
    const val GET_SELECTION = 9
    /** Data: [KEY_PATH], the PDF to write; arg1: request id. */
    const val EXPORT_PDF = 11
    /** Haley: data [KEY_COMMAND] (".uno:Name") and [KEY_ARGS] (JSON object or empty); arg1: request id. */
    const val UNO = 12
    /** Haley: data [KEY_PATH] (the copy to write) and [KEY_FORMAT] (docx, xlsx, pptx, odt, pdf...); arg1: request id. */
    const val SAVE_AS = 13
    const val RESUME_ASSISTANT = 14
    /** The owner chose Edit: Haley pauses once her command in flight has finished; arg1: request id. */
    const val PAUSE_ASSISTANT = 15
    /** The owner's typing from the app's keyboard: data [KEY_INPUT] (text, remove, key) and [KEY_TEXT]; arg1/arg2 counts or key code. */
    const val TYPE = 16
    const val TAKEN_OVER = "TAKEN_OVER"
    /** A copy was asked for while a spreadsheet cell was being typed in, and the page did not enter it. */
    const val CELL_NOT_ENTERED = "CELL_NOT_ENTERED"
    /** Haley's edit reached the engine but the document did not change. */
    const val NO_CHANGE = "NO_CHANGE"
    /** The document changed, but this exact edit could not be read back. */
    const val UNCONFIRMED = "UNCONFIRMED"

    // Service to client
    /** arg1: the service's pid. */
    const val OPENED = 101
    /** Data: [KEY_SURFACE]. */
    const val SURFACE = 102
    /** arg1: [STATE_LOADING], [STATE_READY] or [STATE_FAILED]; data: [KEY_MESSAGE] when failed. */
    const val STATE = 103
    /** arg1: 1 when modified. */
    const val MODIFIED = 104
    const val SAVE_REQUESTED = 105
    /** arg1: request id; data: [KEY_MESSAGE] when the save failed. */
    const val SAVED = 106
    /** arg1: number of matches of a find-all (0: none). */
    const val FOUND = 107
    /** Data: [KEY_MESSAGE], Writer's word count line. */
    const val WORD_COUNT = 108
    /** arg1: request id; data: [KEY_MESSAGE], the selected text (absent on failure). */
    const val SELECTION = 109
    /** arg1: request id; data: [KEY_MESSAGE] when the export failed. */
    const val EXPORTED = 110
    /** Data: [KEY_MESSAGE], a web, e-mail or phone link the user chose to open. */
    const val OPEN_LINK = 111
    /** The user tapped the page while an editable document is in reading mode. */
    const val VIEW_TAP = 112
    /** arg1: the page mostly on screen (from 1); data: [KEY_PAGES], the page count. Word only. */
    const val PAGE = 113
    /** Haley: the owner touched or typed in the page (the voice takeover signal). */
    const val OWNER_INPUT = 114
    /** Haley: arg1: request id; data: [KEY_MESSAGE] when the command was refused. */
    const val UNO_DONE = 115
    /** A tap on the page; arg1: 1 bring up the keyboard, 0 not, 2 put it away. */
    const val PAGE_TOUCH = 116

    const val FIND_BACKWARD = 1
    const val FIND_ALL = 2
    const val STATE_LOADING = 0
    const val STATE_READY = 1
    const val STATE_FAILED = 2

    const val KEY_PATH = "path"
    const val KEY_DARK = "dark"
    const val KEY_READ_ONLY = "readOnly"
    const val KEY_QUERY = "query"
    const val KEY_HOST_TOKEN = "hostToken"
    const val KEY_DISPLAY = "display"
    const val KEY_KEYBOARD = "keyboard"
    /** ATTACH and its SURFACE answer: which attach the package belongs to (late ones are dropped). */
    const val KEY_ATTACH_ID = "attachId"
    /** Which page host (SurfaceControlViewHost) made a SURFACE package: the same number is the same page layer. */
    const val KEY_HOST_GEN = "hostGen"
    /** Which of the app's views an ATTACH is for (Android 12: each view gets its own page host). */
    const val KEY_VIEW_ID = "viewId"
    const val KEY_SURFACE = "surface"
    const val KEY_MESSAGE = "message"
    /** Haley: with [STATE_FAILED], why the engine could not start (ENGINE_UNAVAILABLE, LOW_MEMORY). */
    const val KEY_CODE = "code"
    const val KEY_PAGES = "pages"
    const val KEY_COMMAND = "command"
    const val KEY_ARGS = "args"
    const val KEY_FORMAT = "format"
    const val KEY_INPUT = "input"
    const val KEY_TEXT = "text"
}
