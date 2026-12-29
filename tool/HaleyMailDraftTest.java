package com.local.haley.agent;

/** HaleyMailDraft: the card's email draft out of the headless turn's mailto: link. */
public final class HaleyMailDraftTest {
    private static int checks;

    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        checks++;
    }

    public static void main(String[] args) {
        // The links HaleyEmailRoute.composer makes (test/haley_email_route_test.dart).
        HaleyMailDraft d = HaleyMailDraft.read("mailto:sam@example.com?body=This%20is%20a%20test");
        check(d != null && "sam@example.com".equals(d.to) && "".equals(d.subject) && "This is a test".equals(d.body),
                "address and words from the phone's request");
        d = HaleyMailDraft.read("mailto:sam@example.com?subject=Lunch%20%26%20plans&body=Meet%20at%201%3F%20ok");
        check(d != null && "Lunch & plans".equals(d.subject) && "Meet at 1? ok".equals(d.body), "subject and words decoded");
        d = HaleyMailDraft.read("mailto:jo.smith+work@example.co.uk?body=a+b");
        check(d != null && "jo.smith+work@example.co.uk".equals(d.to) && "a+b".equals(d.body), "a plus stays a plus");
        d = HaleyMailDraft.read("mailto:sam@example.com");
        check(d != null && d.body.isEmpty(), "no query: empty words");
        d = HaleyMailDraft.read("mailto:sam@example.com?cc=boss@example.com&bcc=x@example.com&body=hi");
        check(d != null && "hi".equals(d.body) && "sam@example.com".equals(d.to), "cc and bcc are never taken");
        // Only one plain address: anything else is not a draft the card opens.
        check(HaleyMailDraft.read("mailto:a@example.com,b@example.com?body=hi") == null, "two addresses refused");
        check(HaleyMailDraft.read("mailto:my boss?body=hi") == null, "a name refused");
        check(HaleyMailDraft.read("mailto:?body=hi") == null, "no address refused");
        check(HaleyMailDraft.read("mailto:sam@example.com?body=%E0%A4%A") == null, "malformed encoding refused");
        check(HaleyMailDraft.read("sms:+15550100?body=hi") == null, "a text is not an email");
        check(HaleyMailDraft.read("https://wa.me/15550100?text=hi") == null, "WhatsApp is not an email");
        check(HaleyMailDraft.read(null) == null, "nothing is nothing");
        System.out.println("HaleyMailDraftTest: " + checks + " checks passed");
    }
}