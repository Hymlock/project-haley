package com.local.haley.agent;

import android.app.Activity;
import android.app.KeyguardManager;
import android.os.Bundle;
import android.text.InputFilter;
import android.text.InputType;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Visible, user-initiated JavaScript scratchpad. No project files or tools. */
public final class HaleyCodeScratchpadActivity extends Activity {
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private EditText script;
    private EditText input;
    private TextView output;
    private TextView status;
    private Button run;
    private boolean resumed;
    private boolean busy;
    private long generation;

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        ScrollView scroller = new ScrollView(this);
        LinearLayout body = new LinearLayout(this);
        body.setOrientation(LinearLayout.VERTICAL);
        int pad = Math.round(16 * getResources().getDisplayMetrics().density);
        body.setPadding(pad, pad, pad, pad);
        scroller.addView(body);
        TextView title = label(body, "JavaScript scratchpad");
        title.setTextSize(24);
        label(body, "Runs on this device. Scripts get only the input below, not your files, apps or network.");
        script = editor(body, "JavaScript source", 8000, 4);
        input = editor(body, "Optional input text", 32000, 2);
        Button sample = new Button(this);
        sample.setAllCaps(false);
        sample.setText("Load example");
        sample.setOnClickListener(v -> { if (busy) return;
            script.setText("const x = JSON.parse(input); ({sum: x.reduce((a,b) => a+b, 0)});");
            input.setText("[2,3,7]");
            status.setText("Example loaded. Review the code, then tap Run.");
            output.setText("");
        });
        body.addView(sample);
        run = new Button(this);
        run.setAllCaps(false);
        run.setText("Run JavaScript");
        run.setFilterTouchesWhenObscured(true);
        run.setOnClickListener(v -> evaluate());
        body.addView(run);
        status = label(body, "Ready. Nothing has run.");
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        output = label(body, "");
        output.setTextIsSelectable(true);
        Button close = new Button(this);
        close.setAllCaps(false);
        close.setText("Close scratchpad");
        close.setOnClickListener(v -> finish());
        body.addView(close);
        body.setFocusableInTouchMode(true);
        body.requestFocus();
        setContentView(scroller);
    }

    private TextView label(LinearLayout root, String text) {
        TextView v = new TextView(this);
        v.setText(text);
        v.setSaveEnabled(false);
        root.addView(v);
        return v;
    }

    private EditText editor(LinearLayout root, String name, int limit, int lines) {
        EditText v = new EditText(this);
        v.setHint(name);
        v.setMinLines(lines);
        v.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE
            | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        v.setImeOptions(android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        v.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        v.setSaveEnabled(false);
        v.setFilters(new InputFilter[] { new InputFilter.LengthFilter(limit) });
        root.addView(v);
        return v;
    }

    private boolean allowed() {
        KeyguardManager keyguard = getSystemService(KeyguardManager.class);
        return resumed && hasWindowFocus() && !isFinishing()
            && keyguard != null && !keyguard.isDeviceLocked() && !keyguard.isKeyguardLocked();
    }

    private void evaluate() {
        if (busy || !allowed()) return;
        String code = script.getText().toString();
        String value = input.getText().toString();
        if (code.trim().isEmpty()) {
            status.setText("Enter JavaScript first.");
            return;
        }
        final long ticket = ++generation;
        busy = true;
        run.setEnabled(false);
        script.setEnabled(false);
        input.setEnabled(false);
        status.setText("Running in the isolated JavaScript worker.");
        output.setText("");
        worker.execute(() -> {
            String text;
            boolean succeeded;
            try {
                text = LocalCode.eval(this, code, value);
                succeeded = true;
            } catch (Exception | LinkageError e) {
                text = e instanceof java.io.IOException && e.getMessage() != null
                    ? e.getMessage() : "The isolated worker could not run.";
                succeeded = false;
            }
            final String result = text;
            final boolean complete = succeeded;
            runOnUiThread(() -> {
                if (isDestroyed()) return;
                busy = false;
                run.setEnabled(true);
                script.setEnabled(true);
                input.setEnabled(true);
                if (ticket != generation || !allowed()) {
                    status.setText("Run ended without displaying results.");
                    return;
                }
                status.setText(complete ? "Finished locally." : "Script stopped.");
                output.setText(result);
            });
        });
    }

    @Override protected void onResume() {
        super.onResume();
        resumed = true;
    }

    @Override protected void onPause() {
        resumed = false;
        generation++;
        // Scratch data and results never survive leaving this Activity.
        if (script != null) script.setText("");
        if (input != null) input.setText("");
        if (output != null) output.setText("");
        if (status != null) status.setText("Ready. Nothing has run.");
        super.onPause();
    }

    @Override protected void onDestroy() {
        worker.shutdownNow();
        super.onDestroy();
    }
}
