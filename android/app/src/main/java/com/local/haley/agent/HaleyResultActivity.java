package com.local.haley.agent;

import android.app.Activity;
import android.os.Bundle;

/**
 * A tap on a finished result's notice: the result opens on its own card in the wake panel, over
 * whatever is on screen, not inside the Haley app. Only when the panel cannot be shown (wake off,
 * or no assistant) does Haley's own screen open, at that same result.
 */
public final class HaleyResultActivity extends Activity {
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        java.util.Map<String, Object> news = new java.util.HashMap<>();
        for (String key : new String[] {"kind", "id", "version", "title"}) {
            String value = getIntent().getStringExtra("haley_news_" + key);
            if (value != null) news.put(key, value);
        }
        if (!news.isEmpty()) {
            HaleyHeadless.showNext(news);
            if (!HaleyAssistantService.showResultSession(this)) {
                HaleyHeadless.takeToShow();
                android.content.Intent app = HaleyScreen.intent(this);
                if (app != null) {
                    for (java.util.Map.Entry<String, Object> e : news.entrySet())
                        app.putExtra("haley_news_" + e.getKey(), (String) e.getValue());
                    app.putExtra("haley_news_token", HaleyHeadless.NEWS_TOKEN);
                    try { startActivity(app.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)); }
                    catch (RuntimeException ignored) { }
                }
            }
        }
        finish();
        overridePendingTransition(0, 0);
    }
}
