import com.local.haley.agent.HaleyVoiceReadiness;
import java.util.Map;

/** Host test of the read-only readiness mapping over an injected probe. Synthetic values only. */
public final class HaleyVoiceReadinessTest {
  static int passed = 0;

  static void check(boolean ok, String what) {
    if (!ok) throw new AssertionError("FAILED: " + what);
    passed++;
    System.out.println("ok  " + what);
  }

  static class Fake implements HaleyVoiceReadiness.Probe {
    int sdk = 34;
    Boolean service = true, role = true, muted = false, toggle = true;
    boolean permission = true, mic = true, bundle = true, locked = false, throwing = false;
    String label = "Hey Haley";
    int labelReads = 0, lockChecks = 0, lockAfter = -1;
    public int sdk() { return sdk; }
    public Boolean voiceInteractionActive() { if (throwing) throw new SecurityException("x"); return service; }
    public Boolean assistantRoleHeld() { if (throwing) throw new IllegalStateException("x"); return role; }
    public boolean micPermissionGranted() { return permission; }
    public boolean hasMicrophoneFeature() { return mic; }
    public Boolean microphoneMuted() { if (throwing) throw new RuntimeException("x"); return muted; }
    public Boolean privacyToggleSupported() { return toggle; }
    public boolean voiceBundlePresent() { return bundle; }
    public String wakeLabel() { labelReads++; return label; }
    public boolean deviceLocked() { lockChecks++; return locked || (lockAfter >= 0 && lockChecks > lockAfter); }
    boolean wakeOn = true, wakePaused = false, wakeRunning = true, lockedWake = false;
    Integer volume = 8, volumeMax = 15;
    public boolean wakeOwnerOn() { return wakeOn; }
    public boolean wakePaused() { return wakePaused; }
    public boolean wakeRunning() { return wakeRunning; }
    public boolean lockedWakeOn() { return lockedWake; }
    public Integer speechVolume() { return volume; }
    public Integer speechVolumeMax() { return volumeMax; }
  }

  public static void main(String[] args) {
    Fake f = new Fake();
    Map<String, String> m = HaleyVoiceReadiness.read(f);
    check("1".equals(m.get("schema")) && "selected".equals(m.get("assistantRole")), "role held and service active: selected");
    check("granted".equals(m.get("micPermission")) && "present".equals(m.get("micHardware"))
        && "notMuted".equals(m.get("micMute")), "permission, hardware and mute as reported");
    check("stateNotReadable".equals(m.get("micPrivacyToggle")), "Android 12+: the privacy toggle exists but its state is not readable");
    check("Hey Haley".equals(m.get("wakePhrase")) && "present".equals(m.get("voiceBundle")), "configured wake phrase read from settings");
    check("unlocked".equals(m.get("locked")), "unlocked");

    f.role = false;
    check("mismatch".equals(HaleyVoiceReadiness.read(f).get("assistantRole")), "service active but role not held: mismatch");
    f.service = false; f.role = true;
    check("mismatch".equals(HaleyVoiceReadiness.read(f).get("assistantRole")), "role held but service inactive: mismatch");
    f.role = false;
    check("notSelected".equals(HaleyVoiceReadiness.read(f).get("assistantRole")), "neither: not selected");
    f.service = null; f.role = null;
    check("unknown".equals(HaleyVoiceReadiness.read(f).get("assistantRole")), "no reading at all: unknown, never selected");
    f.service = true; f.sdk = 28;
    m = HaleyVoiceReadiness.read(f);
    check("selected".equals(m.get("assistantRole")), "before Android 10 the voice service alone decides");
    check("notOnThisAndroid".equals(m.get("micPrivacyToggle")), "before Android 12 there is no privacy toggle");
    f.sdk = 34; f.toggle = false;
    check("notOnThisDevice".equals(HaleyVoiceReadiness.read(f).get("micPrivacyToggle")), "toggle not supported on this device");

    f.permission = false; f.muted = true;
    m = HaleyVoiceReadiness.read(f);
    check("denied".equals(m.get("micPermission")) && "muted".equals(m.get("micMute")), "denied permission and muted mic reported");
    f.mic = false;
    check("absent".equals(HaleyVoiceReadiness.read(f).get("micHardware")), "no microphone feature");

    f.throwing = true;
    m = HaleyVoiceReadiness.read(f);
    check("unknown".equals(m.get("assistantRole")) && "unknown".equals(m.get("micMute")), "API failures become unknown, not ready");
    f.throwing = false;

    f.bundle = false;
    m = HaleyVoiceReadiness.read(f);
    check("absent".equals(m.get("voiceBundle")) && "".equals(m.get("wakePhrase")), "stock build: no voice, no wake phrase claimed");
    f.bundle = true; f.label = "x".repeat(101);
    check("".equals(HaleyVoiceReadiness.read(f).get("wakePhrase")), "an oversized label is not reported");
    f.label = null;
    check("".equals(HaleyVoiceReadiness.read(f).get("wakePhrase")), "an unreadable label is empty");
    check(HaleyVoiceReadiness.read(f).keySet().equals(java.util.Set.of("schema", "assistantRole", "micPermission", "micHardware", "micMute", "micPrivacyToggle", "voiceBundle", "wakePhrase", "locked", "backgroundWake", "lockedWake", "speechVolume", "speechVolumeMax")), "the channel vocabulary is fixed (13 keys)");

    // Guard (Dec 30): the wake and hearing rows are read from the phone, never fixed text.
    check("listening".equals(HaleyVoiceReadiness.read(f).get("backgroundWake")), "wake on and running: listening");
    f.wakeRunning = false;
    check("notRunning".equals(HaleyVoiceReadiness.read(f).get("backgroundWake")), "wake on but service down: notRunning");
    f.wakePaused = true;
    check("paused".equals(HaleyVoiceReadiness.read(f).get("backgroundWake")), "paused wins over running state");
    f.wakeOn = false;
    check("off".equals(HaleyVoiceReadiness.read(f).get("backgroundWake")), "owner turned wake off: off");
    f.wakeOn = true; f.wakePaused = false; f.wakeRunning = true;
    check("off".equals(HaleyVoiceReadiness.read(f).get("lockedWake")), "listen while locked off as switched");
    f.lockedWake = true;
    check("on".equals(HaleyVoiceReadiness.read(f).get("lockedWake")), "listen while locked on as switched");
    m = HaleyVoiceReadiness.read(f);
    check("8".equals(m.get("speechVolume")) && "15".equals(m.get("speechVolumeMax")), "media volume as reported");
    f.volume = 99;
    check("15".equals(HaleyVoiceReadiness.read(f).get("speechVolume")), "volume is clamped to the maximum");
    f.volume = null;
    check(!HaleyVoiceReadiness.read(f).containsKey("speechVolume"), "unreadable volume is left out, not guessed");
    f.volume = 8;

    f.label = "Hey Haley";
    f.locked = true; f.labelReads = 0;
    m = HaleyVoiceReadiness.read(f);
    check(m.equals(Map.of("schema", "1", "locked", "locked")), "locked: only the locked notice, nothing else");
    check(f.labelReads == 0, "locked: the saved wake phrase is never read");
    f.locked = false; f.lockChecks = 0; f.lockAfter = 1;
    m = HaleyVoiceReadiness.read(f);
    check(m.equals(Map.of("schema", "1", "locked", "locked")) && f.labelReads == 1,
        "locked while reading: the phrase that was read is dropped");
    f.lockAfter = -1;

    Map<String, String> fresh = HaleyVoiceReadiness.read(f);
    check(HaleyVoiceReadiness.deliver(fresh, false, true) == fresh, "delivery while in front and unlocked: as read");
    check(HaleyVoiceReadiness.deliver(fresh, true, true).equals(Map.of("schema", "1", "locked", "locked")),
        "locked at delivery: only the locked notice");
    check(HaleyVoiceReadiness.deliver(fresh, false, false).equals(Map.of("schema", "1", "locked", "unlocked", "focus", "lost")),
        "focus lost at delivery: no phrase, no rows");
    check(HaleyVoiceReadiness.deliver(null, false, true) == null, "a failed read stays unknown");
    f.role = false; f.service = true;
    check(!"selected".equals(HaleyVoiceReadiness.read(f).get("assistantRole")), "a role/service mismatch is never selected");

    System.out.println("\nAll " + passed + " voice readiness mapping checks passed.");
  }
}
