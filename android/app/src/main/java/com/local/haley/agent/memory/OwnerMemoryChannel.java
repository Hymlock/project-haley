package com.local.haley.agent.memory;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.security.GeneralSecurityException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * MethodChannel "haley/owner_memory". The only native write path for owner memory.
 *
 * <pre>
 * load()                               -> {status, version, payload}
 * commit({expected: long, payload: String}) -> {status, version, payload}
 * loadChecked()                        -> {status, version, payload, stamp}
 * commitChecked({expected,stamp,payload}) -> {status, version, payload}
 * reset()                              -> {status, version, payload}
 * status: OK | EMPTY | CONFLICT | TOO_LARGE | WRITE_FAILED | UNREADABLE | BAD_REQUEST | LOCKED
 * </pre>
 *
 * All calls run in order on one background thread. Storage is
 * {@code getNoBackupFilesDir()/haley-memory/}: app-private, excluded from
 * cloud backup and device transfer, no shared or external path.
 * Wiring (one line in MainActivity.configureFlutterEngine):
 * {@code OwnerMemoryChannel.register(this, flutterEngine.getDartExecutor().getBinaryMessenger());}
 */
public final class OwnerMemoryChannel implements MethodChannel.MethodCallHandler {
  public static final String NAME = "haley/owner_memory";
  private final Context app;
  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private final Handler main = new Handler(Looper.getMainLooper());
  private SealedMemoryStore store; // only touched on the worker thread

  private OwnerMemoryChannel(Context app) {
    this.app = app;
  }

  public static void register(Context context, BinaryMessenger messenger) {
    new MethodChannel(messenger, NAME).setMethodCallHandler(new OwnerMemoryChannel(context.getApplicationContext()));
  }

  @Override
  public void onMethodCall(MethodCall call, MethodChannel.Result result) {
    worker.execute(() -> {
      SealedMemoryStore.Snapshot s;
      try {
        SealedMemoryStore st = store();
        switch (call.method) {
          case "load":
            s = st.load();
            break;
          case "loadChecked":
            s = st.loadChecked();
            break;
          case "commitChecked": {
            Number expected = call.argument("expected");
            String stamp = call.argument("stamp");
            String payload = call.argument("payload");
            s = st.commitChecked(expected == null ? -1 : expected.longValue(), stamp, payload);
            break;
          }
          case "commit": {
            Number expected = call.argument("expected");
            String payload = call.argument("payload");
            s = expected == null ? st.commit(-1, null) : st.commit(expected.longValue(), payload);
            break;
          }
          case "reset":
            s = st.reset();
            break;
          default:
            main.post(result::notImplemented);
            return;
        }
      } catch (GeneralSecurityException | RuntimeException e) {
        // Key missing, invalidated or Keystore unavailable: never fall back to plaintext.
        s = new SealedMemoryStore.Snapshot(SealedMemoryStore.Status.UNREADABLE, -1, null);
      }
      final SealedMemoryStore.Snapshot out = s;
      main.post(() -> result.success(out.toMap()));
    });
  }

  private SealedMemoryStore store() throws GeneralSecurityException {
    if (store == null) {
      File dir = new File(app.getNoBackupFilesDir(), "haley-memory");
      store = new SealedMemoryStore(dir, "owner_memory", AndroidKeystoreAead.getOrCreate(false));
      // Preview policy: no memory access while the device is locked. Final lock-screen policy is the owner's.
      final android.app.KeyguardManager km = (android.app.KeyguardManager) app.getSystemService(Context.KEYGUARD_SERVICE);
      store.deviceLocked = () -> km == null || km.isDeviceLocked();
    }
    return store;
  }
}
