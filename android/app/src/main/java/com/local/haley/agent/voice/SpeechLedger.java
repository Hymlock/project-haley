package com.local.haley.agent.voice;

import java.security.SecureRandom;

/**
 * One terminal outcome per utterance (see HALEY-VOICE-MEMORY-delta.md).
 *
 * <p>{@link #begin} issues an unguessable id for the newest utterance. Starting
 * a new one settles the previous live one as {@link End#CANCELLED}. Every id is
 * settled exactly once: the first {@link #settle} wins and every later call for
 * the same id (a duplicate, stale or late callback) is a no-op that returns
 * false. Each settlement is reported once to the {@link Listener}.
 *
 * <p>{@link End#COMPLETED} means only that the AudioTrack playback head reached
 * the last frame while playback was still allowed and the stream was not muted.
 * That is "handed to the mixer", not proof that the owner heard it (Bluetooth
 * latency, a quiet room, very low volume and output routing are not observed).
 *
 * <p>Android-free and thread-safe so it can be host tested.
 */
public final class SpeechLedger {
  public enum End { COMPLETED, CANCELLED, FAILED, MUTED }

  public interface Listener {
    /** Called once per id, while the ledger lock is held: post, do not block. */
    void ended(String id, End end);
  }

  private final SecureRandom random = new SecureRandom();
  private final Listener listener;
  private String live;

  public SpeechLedger(Listener listener) {
    this.listener = listener == null ? (id, end) -> {} : listener;
  }

  /** A new utterance; supersedes (cancels) the previous live one. */
  public synchronized String begin() {
    if (live != null) settle(live, End.CANCELLED);
    byte[] b = new byte[12];
    random.nextBytes(b);
    StringBuilder s = new StringBuilder("u");
    for (byte x : b) s.append(String.format("%02x", x & 0xff));
    live = s.toString();
    return live;
  }

  public synchronized boolean isLive(String id) {
    return id != null && id.equals(live);
  }

  /** Barge-in, cancelSpeech, stop, lock: the live utterance ends cancelled. */
  public synchronized boolean cancelLive() {
    return live != null && settle(live, End.CANCELLED);
  }

  /**
   * Settle {@code id}. Returns true only for the first settlement of the live
   * id. A null, forged, superseded or already settled id changes nothing.
   */
  public synchronized boolean settle(String id, End end) {
    if (end == null || !isLive(id)) return false;
    live = null;
    listener.ended(id, end);
    return true;
  }

  /**
   * The outcome a finished playback loop may claim. Completion needs all of:
   * head at the end, still allowed, not cancelled, and not muted.
   */
  public static End outcome(boolean headReachedEnd, boolean stillAllowed, boolean cancelled,
      boolean failed, boolean muted) {
    if (failed) return End.FAILED;
    if (cancelled || !stillAllowed) return End.CANCELLED;
    if (!headReachedEnd) return End.FAILED; // deadline passed without the head reaching the end
    if (muted) return End.MUTED;
    return End.COMPLETED;
  }
}
