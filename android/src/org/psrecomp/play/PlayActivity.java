package org.psrecomp.play;

import android.content.pm.ApplicationInfo;
import android.os.Bundle;
import android.system.ErrnoException;
import android.system.Os;
import android.util.Log;

import org.libsdl.app.SDLActivity;

/**
 * SDL's activity, loading libSDL2.so and libmain.so (play/main_android.odin).
 *
 * A debuggable build (a dev build) takes the play environment from the
 * launching intent's string extras: each extra named PS_* is set as that
 * variable before the game starts, and the extra "disc" is the disc image to
 * play in place of the launcher, as `play <disc image>`. For example:
 * adb shell am start -n org.psrecomp.play/.PlayActivity --es disc /path --es PS_FRAMES 600
 * A release build ignores both.
 */
public class PlayActivity extends SDLActivity {
    private static final String TAG = "ps-recomp";

    private boolean debuggable() {
        return (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
    }

    @Override
    protected void onCreate(Bundle state) {
        if (debuggable()) {
            Bundle extras = getIntent().getExtras();
            if (extras != null) {
                for (String key : extras.keySet()) {
                    if (!key.startsWith("PS_")) {
                        continue;
                    }
                    String value = extras.getString(key);
                    if (value == null) {
                        Log.w(TAG, "extra " + key + " is not a string, ignored");
                        continue;
                    }
                    try {
                        Os.setenv(key, value, true);
                    } catch (ErrnoException e) {
                        Log.e(TAG, "setenv " + key + " failed", e);
                    }
                }
            }
        }
        super.onCreate(state);
    }

    @Override
    protected String[] getArguments() {
        if (debuggable()) {
            String disc = getIntent().getStringExtra("disc");
            if (disc != null) {
                return new String[] {disc};
            }
        }
        return new String[0];
    }
}
