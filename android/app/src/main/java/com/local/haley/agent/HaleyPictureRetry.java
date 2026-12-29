package com.local.haley.agent;

import java.nio.charset.StandardCharsets;
import java.util.Locale;

final class HaleyPictureRetry {
    private HaleyPictureRetry() {}

    /** Retry once in the held slot, after native has destroyed the failed GPU context. */
    static boolean onGpu(int attempt, boolean gpu, boolean stopped, byte[] result) {
        if (attempt != 0 || !gpu || stopped || result == null || result.length < 2 || result[0] != '-') {
            return false;
        }
        String reason = new String(result, 1, result.length - 1, StandardCharsets.UTF_8)
            .toLowerCase(Locale.ROOT);
        return reason.contains("cl_mem_object_allocation_failure")
            || reason.contains("cl_out_of_resources")
            || reason.contains("cl_out_of_host_memory")
            || reason.contains("out of gpu memory")
            || reason.contains("gpu allocation failed")
            || reason.contains("out of memory");
    }
}
