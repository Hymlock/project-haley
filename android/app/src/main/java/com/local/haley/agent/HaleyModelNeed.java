package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * One answer for "the model this needs cannot run right now", for every job (closure gate:
 * capability-aware model choice). It says which of five things is wrong, then what can do the job
 * instead: another model already on the phone, then one this phone can run that is not installed,
 * then the owner's online model, only as a choice. Nothing here switches a model, turns Online on,
 * starts a download, sends anything or retries the request; the owner says "use ... for ..." first.
 */
public final class HaleyModelNeed {
    private HaleyModelNeed() {}

    static HaleyModelOffer.State state(Context c, String job) {
        List<HaleyModelOffer.Option> out = new ArrayList<>();
        for (HaleyModelCatalog.Entry e : HaleyModelCatalog.of(job)) {
            if (!e.wired) continue;
            String blocked = e.blocked(c);
            out.add(new HaleyModelOffer.Option(e.id, HaleyModelCatalog.nameOf(c, e), e.online(), blocked.isEmpty() && e.present(c),
                blocked, !e.online() && HaleyModelVault.settling(c, e), e.bytes()));
        }
        SharedPreferences f = c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
        return new HaleyModelOffer.State(out, f.getBoolean("flutter.haley_online_allowed", false), f.getBoolean("flutter.local_first_privacy_mode", false));
    }

    /** What else can do [job] now, in words, for a failure whose cause the caller already said. */
    public static String offer(Context c, String job) {
        try { return HaleyModelOffer.offer(state(c, job), job, ""); }
        catch (RuntimeException e) { return ""; }
    }

    /** The sentence for [job] when [id] did not run for [kind]; [detail] is the engine's own reason, or "". */
    static String words(Context c, String job, String id, HaleyModelOffer.Kind kind, String detail) {
        try { return HaleyModelOffer.words(state(c, job), job, id, kind, detail); }
        catch (RuntimeException e) { return detail == null || detail.isEmpty() ? "That model could not run just now." : detail; }
    }

}
