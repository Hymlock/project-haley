import com.local.haley.agent.HaleyChatEyes;
import com.local.haley.agent.HaleyChatEyes.Node;
import com.local.haley.agent.HaleyChatEyes.Row;

import java.util.ArrayList;
import java.util.List;

/** javac -d OUT android/app/src/main/java/com/local/haley/agent/HaleyChatEyes.java tool/HaleyChatEyesTest.java && java -cp OUT HaleyChatEyesTest */
public final class HaleyChatEyesTest {
    static int checks;

    static void check(boolean ok, String what) {
        checks++;
        if (!ok) throw new AssertionError(what);
    }

    /** A 1000 x 2000 screen. */
    static final class Screen extends ArrayList<Node> {
        int add(int parent, String what, String text, String about, int l, int t, int r, int b) {
            Node n = new Node();
            n.parent = parent; n.text = text; n.about = about; n.left = l; n.top = t; n.right = r; n.bottom = b;
            n.click = what.contains("c"); n.edit = what.contains("e"); n.scrolls = what.contains("s"); n.hinting = what.contains("h");
            add(n);
            return size() - 1;
        }
    }

    static Screen chat(String title, String typed, boolean send) {
        Screen s = new Screen();
        int root = s.add(-1, "", "", "", 0, 0, 1000, 2000);
        int bar = s.add(root, "c", "", title + ", Active now", 100, 60, 700, 160);
        s.add(bar, "", title, "", 120, 70, 600, 110);
        s.add(root, "c", "", "Audio call", 800, 60, 900, 160);
        int list = s.add(root, "s", "", "", 0, 200, 1000, 1800);
        s.add(list, "", "Alex Lee", "", 0, 210, 400, 240); // a name inside the messages is not the title
        s.add(list, "c", "", "You, see you there, Sent at 5:01 PM", 300, 300, 1000, 400);
        s.add(root, typed == null ? "eh" : "e", typed == null ? "Aa" : typed, "", 100, 1850, 800, 1950);
        s.add(root, "c", "", "Send a like", 820, 1850, 900, 1950);
        if (send) s.add(root, "c", "", "Send", 910, 1850, 990, 1950);
        return s;
    }

    static int row(Screen s, int list, int top, String name, String under) {
        int r = s.add(list, "c", "", "", 0, top, 1000, top + 150);
        int face = s.add(r, "c", "", name + " profile picture", 0, top, 150, top + 150);
        s.add(r, "", name, "", 160, top, 900, top + 60);
        s.add(r, "", under, "", 160, top + 70, 900, top + 140);
        return r;
    }

    public static void main(String[] x) {
        // The home page: a search button; a search page: its box.
        Screen home = new Screen();
        int root = home.add(-1, "", "", "", 0, 0, 1000, 2000);
        int search = home.add(root, "c", "", "", 0, 100, 1000, 200);
        home.add(search, "", "Search", "", 100, 120, 400, 180);
        check(HaleyChatEyes.searchButton(home) == search && HaleyChatEyes.searchBox(home) == -1, "search opens by its button");

        Screen found = new Screen();
        root = found.add(-1, "", "", "", 0, 0, 1000, 2000);
        int box = found.add(root, "e", "Sam", "", 0, 50, 1000, 150);
        found.get(box).hint = "Search Messenger";
        int list = found.add(root, "s", "", "", 0, 200, 1000, 2000);
        found.add(list, "c", "Search for \"Sam\"", "", 0, 200, 1000, 260);
        int carter = row(found, list, 300, "Sam Carter", "Active now");
        int samuel = row(found, list, 500, "Samuel Hart", "");
        check(HaleyChatEyes.searchBox(found) == box, "the box to type in");
        check(HaleyChatEyes.composer(found) == -1, "a search box is never the message box");
        List<Row> rows = HaleyChatEyes.rows(found, "sam");
        check(rows.size() == 1 && rows.get(0).node() == carter && !rows.get(0).exact() && rows.get(0).name().equals("Sam Carter"), "part of a name is offered, not taken");
        rows = HaleyChatEyes.rows(found, "Sam Carter");
        check(rows.size() == 1 && rows.get(0).exact() && rows.get(0).node() == carter, "the whole row, not the picture in it");
        row(found, list, 700, "Sam Carter", "Active now");
        check(HaleyChatEyes.rows(found, "Sam Carter").size() == 1, "the same row in two lists");
        row(found, list, 900, "Sam Carter", "Leeds");
        check(HaleyChatEyes.rows(found, "Sam Carter").size() == 2, "two people with one name");
        row(found, list, 1100, "Sam", "");
        check(HaleyChatEyes.rows(found, "Sam").size() == 1 && HaleyChatEyes.rows(found, "Sam").get(0).exact(), "the very name wins");
        check(HaleyChatEyes.rows(found, "Samuel Hart").size() == 1, "one row");
        row(found, list, 1300, "Samuel Hart, Alex Lee", "Group");
        check(HaleyChatEyes.rows(found, "Samuel Hart").size() == 1, "a group with that person in it is another chat");
        check(HaleyChatEyes.rows(found, "José").isEmpty() && samuel > 0, "nobody");

        // An open chat.
        Screen chat = chat("Sam Carter", null, false);
        check(HaleyChatEyes.under(chat, "sam carter") && !HaleyChatEyes.under(chat, "Sam") && !HaleyChatEyes.under(chat, "Alex Lee"), "whose chat it is");
        check(HaleyChatEyes.typed(chat.get(HaleyChatEyes.composer(chat))).isEmpty(), "the hint is not a draft");
        check(HaleyChatEyes.send(chat) == -1, "a like is not Send");
        chat = chat("Sam Carter", "On my way.", true);
        Node typed = chat.get(HaleyChatEyes.composer(chat));
        check(HaleyChatEyes.typed(typed).equals("On my way.") && HaleyChatEyes.holds(typed, "On my way.") && !HaleyChatEyes.holds(typed, "On my way"), "the exact words");
        check(chat.get(HaleyChatEyes.send(chat)).about.equals("Send"), "the Send button");
        chat.add(0, "c", "", "Send", 910, 1700, 990, 1790);
        check(HaleyChatEyes.send(chat) == -1, "two Send buttons: neither");
        check(HaleyChatEyes.said(chat, "see you there").size() == 1 && HaleyChatEyes.said(chat, "see you").size() == 1 && HaleyChatEyes.said(chat, "ee you").isEmpty(), "a message in a description");
        check(HaleyChatEyes.said(chat, "On my way.").isEmpty(), "what is still in the box was not sent");
        Screen group = chat("Sam Carter", null, true);
        group.get(1).about = "Sam Carter, Alex Lee"; group.get(2).text = "Sam Carter, Alex Lee";
        check(!HaleyChatEyes.under(group, "Sam Carter"), "a group is not the person");
        Screen at = chat("@sam", "Message @sam", false);
        check(HaleyChatEyes.under(at, "Sam") && HaleyChatEyes.typed(at.get(HaleyChatEyes.composer(at))).isEmpty(), "a handle, and its hint");
        Screen draft = chat("Sam", "message me later", false);
        check(HaleyChatEyes.typed(draft.get(HaleyChatEyes.composer(draft))).equals("message me later"), "a draft is a draft");

        // Taking back.
        Screen menu = new Screen();
        menu.add(-1, "", "", "", 0, 0, 1000, 2000);
        menu.add(0, "c", "Remove for you", "", 0, 1500, 1000, 1600);
        check(HaleyChatEyes.takeBack(menu) == -1, "hiding it here is not taking it back");
        int more = menu.add(0, "c", "More", "", 0, 1400, 1000, 1500);
        check(HaleyChatEyes.takeBack(menu) == more, "further in the menu");
        int unsend = menu.add(0, "c", "Unsend for everyone", "", 0, 1600, 1000, 1700);
        check(HaleyChatEyes.takeBack(menu) == unsend, "for everyone");
        System.out.println(checks + " checks pass");
    }
}
