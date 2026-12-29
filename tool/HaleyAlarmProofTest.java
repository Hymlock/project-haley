package com.local.haley.agent;

import static com.local.haley.agent.HaleyAlarmProof.*;

public final class HaleyAlarmProofTest {
    public static void main(String[] a) {
        long due = 1_797_000_000_000L, hour = 3_600_000L;
        // Turned on.
        assert of(true, true, due, due, true, true, false) == YES;
        assert of(true, true, due, due - hour, false, false, false) == UNKNOWN : "another app's earlier alarm proves nothing";
        assert of(true, true, due, due - hour, false, true, false) == UNKNOWN;
        assert of(true, true, due, due, true, false, false) == UNKNOWN : "another alarm of the same time";
        assert of(true, true, due, due + hour, false, true, false) == NO : "it would have been first";
        assert of(true, true, due, 0, false, false, false) == NO;
        assert of(true, false, due, due + hour, false, true, false) == UNKNOWN : "a weekday alarm may be days away";
        // Turned off.
        assert of(false, true, due, due, true, true, true) == NO : "still about to ring";
        assert of(false, true, due, due - hour, false, false, false) == UNKNOWN : "hidden behind an earlier one";
        assert of(false, false, due, due + hour, false, true, true) == YES : "it was next and is not any more";
        assert of(false, false, due, due + hour, false, true, false) == UNKNOWN;
        assert of(false, true, due, due + hour, false, true, false) == YES;
        assert of(false, true, due, 0, false, false, false) == YES;
        assert of(false, false, due, due, true, false, false) == UNKNOWN;
    }
}
