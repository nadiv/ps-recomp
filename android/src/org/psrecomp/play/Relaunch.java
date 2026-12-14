package org.psrecomp.play;

import android.app.Activity;
import android.app.ActivityManager;
import android.content.Intent;
import android.os.Bundle;
import android.util.Log;

import java.util.List;

// Starts the app again once the game's process has ended, after Back's
// library: a console holds process-wide state, so the launcher comes up in
// a fresh process rather than one the game ran in. This activity runs in a
// process of its own (AndroidManifest.xml), waits for the game's pid to go,
// then opens PlayActivity with a plain intent: no disc, no PS_* extras.
public class Relaunch extends Activity {
    // The game's pid (int extra).
    static final String PID = "pid";

    private static final String TAG = "ps-recomp";
    // How long the game's quit (memory cards written, process gone) may take.
    private static final long WAIT_MS = 30_000;
    private static final long STEP_MS = 50;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        final int pid = getIntent().getIntExtra(PID, 0);
        new Thread(() -> {
            long waited = 0;
            while (alive(pid) && waited < WAIT_MS) {
                try {
                    Thread.sleep(STEP_MS);
                } catch (InterruptedException e) {
                    break;
                }
                waited += STEP_MS;
            }
            if (waited >= WAIT_MS) {
                Log.w(TAG, "relaunch: pid " + pid + " still up after " + WAIT_MS + " ms, starting anyway");
            }
            runOnUiThread(() -> {
                startActivity(new Intent(this, PlayActivity.class)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TASK));
                finish();
                // Nothing is left for this process to do.
                Runtime.getRuntime().exit(0);
            });
        }, "relaunch").start();
    }

    // Whether the process `pid` of this app still runs (the app's own
    // processes are all getRunningAppProcesses lists).
    private boolean alive(int pid) {
        if (pid == 0) {
            return false;
        }
        ActivityManager am = getSystemService(ActivityManager.class);
        List<ActivityManager.RunningAppProcessInfo> ps = am.getRunningAppProcesses();
        if (ps == null) {
            return false;
        }
        for (ActivityManager.RunningAppProcessInfo p : ps) {
            if (p.pid == pid) {
                return true;
            }
        }
        return false;
    }
}
