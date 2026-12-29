package com.local.haley.agent;

import android.os.Bundle;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.accessibility.AccessibilityNodeInfo;

/**
 * The swipe that puts the wake dock's View queue button away (#1005 item 3). The rules are in
 * HaleyQueueDock. A tap still reaches the button's own click (the item 2 toggle). TalkBack gets
 * the same thing as a Dismiss action.
 */
final class HaleyQueueDockSwipe {
    private HaleyQueueDockSwipe() { }

    static void attach(View button, Runnable gone) {
        final float slop = ViewConfiguration.get(button.getContext()).getScaledTouchSlop();
        button.setOnTouchListener(new View.OnTouchListener() {
            float downX, downY;
            boolean sliding;

            @Override public boolean onTouch(View v, MotionEvent e) {
                switch (e.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN -> {
                        downX = e.getRawX();
                        downY = e.getRawY();
                        sliding = false;
                        return false; // the button's own press and click go on as usual
                    }
                    case MotionEvent.ACTION_MOVE -> {
                        float dx = e.getRawX() - downX, dy = e.getRawY() - downY;
                        if (!sliding && HaleyQueueDock.sliding(dx, dy, slop)) {
                            sliding = true;
                            if (v.getParent() != null) v.getParent().requestDisallowInterceptTouchEvent(true);
                            v.setPressed(false);
                            v.cancelLongPress();
                        }
                        if (!sliding) return false;
                        v.setTranslationX(dx);
                        v.setAlpha(HaleyQueueDock.fade(dx, v.getWidth()));
                        return true;
                    }
                    case MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (!sliding) return false;
                        sliding = false;
                        float dx = e.getRawX() - downX;
                        v.setTranslationX(0f);
                        v.setAlpha(1f);
                        if (e.getActionMasked() == MotionEvent.ACTION_UP && HaleyQueueDock.gone(dx, v.getWidth())) gone.run();
                        return true; // a swipe is never also a tap
                    }
                    default -> {
                        return sliding;
                    }
                }
            }
        });
        button.setAccessibilityDelegate(new View.AccessibilityDelegate() {
            @Override public void onInitializeAccessibilityNodeInfo(View host, AccessibilityNodeInfo info) {
                super.onInitializeAccessibilityNodeInfo(host, info);
                info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_DISMISS);
                info.setDismissable(true);
            }

            @Override public boolean performAccessibilityAction(View host, int action, Bundle args) {
                if (action == AccessibilityNodeInfo.ACTION_DISMISS) {
                    gone.run();
                    return true;
                }
                return super.performAccessibilityAction(host, action, args);
            }
        });
    }
}