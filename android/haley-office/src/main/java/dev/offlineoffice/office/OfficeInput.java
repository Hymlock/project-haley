// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office;

/**
 * Which front-end messages put text into the document (pure; tool/OfficeInputTest). A spreadsheet
 * cell being typed in counts as changed at once: the engine says so only once the cell is accepted,
 * so X on a card with a cell still open closed without asking and lost the typing (emulator, Dec 29,
 * 4 of 4). Moving, Tab, Escape and Enter alone are not typing.
 */
final class OfficeInput {
    private OfficeInput() {}

    /** UNO key codes for Backspace, Delete and Space (letters are below 1024). */
    static final int KEY_BACKSPACE = 1283, KEY_DELETE = 1286, KEY_SPACE = 1284;

    static boolean types(String message) {
        if (message == null) return false;
        String command = message.indexOf(' ') < 0 ? message : message.substring(0, message.indexOf(' '));
        switch (command) {
            case "textinput": return field(message, "text=").length() > 0;
            case "removetextcontext": return number(field(message, "before=")) > 0 || number(field(message, "after=")) > 0;
            case "key": {
                if (!"input".equals(field(message, "type="))) return false;
                int key = number(field(message, "key=")), ch = number(field(message, "char="));
                if (key == KEY_BACKSPACE || key == KEY_DELETE) return true;
                return ch >= 32 && ch != 127 && (key < 1024 || key == KEY_SPACE);
            }
            default: return false;
        }
    }

    private static String field(String message, String name) {
        int at = message.indexOf(" " + name);
        if (at < 0) return "";
        int start = at + 1 + name.length(), end = message.indexOf(' ', start);
        return message.substring(start, end < 0 ? message.length() : end);
    }

    private static int number(String s) {
        try { return Integer.parseInt(s); } catch (NumberFormatException e) { return 0; }
    }
}
