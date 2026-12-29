package com.local.haley.agent.reader;

public final class HaleyReaderTextRequestTest {
    private static void require(boolean ok) {
        if (!ok) throw new AssertionError("Selected text request escaped its lifetime");
    }

    public static void main(String[] args) {
        var pending = new HaleyReaderTextRequest();
        long app = pending.begin(100);
        long wake = pending.begin(105);
        require(!pending.active(app, 109));
        require(pending.active(wake, 109));
        require(pending.active(wake, 110)); // checking a viewport does not consume the ticket
        require(!pending.claim(app, 109));
        pending.release(app);
        require(pending.claim(wake, 111));
        require(!pending.claim(wake, 112));
        long stopped = pending.begin(113);
        require(pending.cancel(114));
        require(!pending.active(stopped, 115));
        require(!pending.claim(stopped, 115));
        long expired = pending.begin(120);
        require(!pending.claim(expired, 60_120));
        require(!pending.claim(null, 60_121));
        long after = pending.begin(60_122);
        require(pending.claim(after, 60_123));
        long pdf = pending.begin(60_124);
        var samePdf = new java.util.concurrent.atomic.AtomicBoolean(true);
        require(pending.bind(pdf, 60_125, samePdf::get));
        samePdf.set(false);
        require(!pending.claim(pdf, 60_126)); // source changed while OCR words were in transit
        long newPdf = pending.begin(60_127);
        require(!pending.bind(pdf, 60_128, () -> false));
        require(pending.claim(newPdf, 60_129)); // a new selection does not inherit the old guard
        System.out.println("Shared reader request checks passed");
    }
}