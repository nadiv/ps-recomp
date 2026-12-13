package org.psrecomp.play;

import android.app.AlertDialog;
import android.content.ClipData;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.net.Uri;
import android.os.Bundle;
import android.os.StatFs;
import android.system.ErrnoException;
import android.system.Os;
import android.util.Log;
import android.widget.ProgressBar;

import org.libsdl.app.SDLActivity;

import java.io.File;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * SDL's activity, loading libSDL2.so and libmain.so (play/main_android.odin).
 *
 * The launcher asks for the system picker with the message PICK
 * (SDL_AndroidSendMessage). The discs picked are kept as documents
 * (Documents.java), each read where it is, or, if the player asks, from a copy
 * on the phone, and dropped on the launcher by URI, as a file dropped on its
 * window on a desktop is.
 *
 * A debuggable build (a dev build) takes the play environment from the
 * launching intent's string extras: each extra named PS_* is set as that
 * variable before the game starts, and the extra "disc" is the disc image to
 * play in place of the launcher, as `play <disc image>`. For example:
 * adb shell am start -n org.psrecomp.play/.PlayActivity --es disc /path --es PS_FRAMES 600
 * The extra "copy_size" (bytes) stands in for the size of a copy, to test the
 * free-space refusal. A release build ignores all three.
 */
public class PlayActivity extends SDLActivity {
    private static final String TAG = "ps-recomp";
    // The launcher's message for the picker (play/main_android.odin ANDROID_PICK).
    static final int PICK = COMMAND_USER;
    private static final int PICK_REQUEST = 1;

    private Documents documents;

    private boolean debuggable() {
        return (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
    }

    @Override
    protected void onCreate(Bundle state) {
        documents = new Documents(this);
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

    // On SDL's thread, before the game's code starts: the documents are
    // opened here, where a slow provider holds no screen up.
    @Override
    protected String[] getArguments() {
        documents.refresh();
        if (debuggable()) {
            String disc = getIntent().getStringExtra("disc");
            if (disc != null) {
                return new String[] {disc};
            }
        }
        return new String[0];
    }

    @Override
    protected boolean onUnhandledMessage(int command, Object param) {
        if (command != PICK) {
            return super.onUnhandledMessage(command, param);
        }
        Intent pick = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        pick.addCategory(Intent.CATEGORY_OPENABLE);
        pick.setType("*/*");
        pick.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
        startActivityForResult(pick, PICK_REQUEST);
        return true;
    }

    @Override
    protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request != PICK_REQUEST || result != RESULT_OK || data == null) {
            return;
        }
        List<String> uris = new ArrayList<>();
        List<String> names = new ArrayList<>();
        ClipData clip = data.getClipData();
        int n = clip != null ? clip.getItemCount() : (data.getData() != null ? 1 : 0);
        for (int i = 0; i < n; i++) {
            Uri uri = clip != null ? clip.getItemAt(i).getUri() : data.getData();
            try {
                getContentResolver().takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
            } catch (SecurityException e) {
                Log.w(TAG, "no lasting grant for " + uri, e);
            }
            uris.add(uri.toString());
            names.add(documents.displayName(uri));
        }
        List<Documents.Disc> discs;
        try {
            discs = documents.group(uris, names);
        } catch (IOException e) {
            tell(e.getMessage());
            return;
        }
        if (discs.isEmpty()) {
            return;
        }
        Log.i(TAG, "picked " + discs.size() + " disc(s)");
        new AlertDialog.Builder(this)
                .setTitle("Keep a copy on this phone?")
                .setMessage("The disc can play from where it is, or from a copy on this phone ("
                        + megabytes(need(discs)) + "), which plays without the storage it came from.")
                .setPositiveButton("Keep a copy", (d, w) -> copy(discs))
                .setNegativeButton("Play from where it is", (d, w) -> add(discs))
                .show();
    }

    // Keep the discs and drop each on the launcher.
    private void add(List<Documents.Disc> discs) {
        if (!documents.add(discs)) {
            tell("Cannot write the library's list of documents.");
            return;
        }
        for (Documents.Disc d : discs) {
            Log.i(TAG, "document " + d.name + " read by " + d.path);
            SDLActivity.onNativeDropFile(d.uri);
        }
    }

    // Copy the discs to the app's storage, with a progress bar, then add
    // them; refused before it starts when the copy does not fit.
    private void copy(List<Documents.Disc> discs) {
        long need = need(discs);
        String fake = debuggable() ? getIntent().getStringExtra("copy_size") : null;
        if (fake != null) {
            try {
                need = Long.parseLong(fake);
            } catch (NumberFormatException e) {
                Log.w(TAG, "copy_size " + fake + " is not a number, ignored");
            }
        }
        long free = new StatFs(getFilesDir().getPath()).getAvailableBytes();
        Log.i(TAG, "copy needs " + need + " bytes, " + free + " free");
        if (need < 0 || need > free) {
            new AlertDialog.Builder(this)
                    .setTitle("Not enough space")
                    .setMessage(need < 0 ? "The storage does not say how large the disc is."
                            : "The copy needs " + megabytes(need) + ", and this phone has "
                            + megabytes(free) + " free.")
                    .setPositiveButton("Play from where it is", (d, w) -> add(discs))
                    .setNegativeButton("Cancel", null)
                    .show();
            return;
        }
        ProgressBar bar = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        bar.setMax(1000);
        bar.setPadding(48, 24, 48, 24);
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("Copying " + discs.get(0).name)
                .setView(bar)
                .setCancelable(false)
                .show();
        long total = Math.max(need, 1);
        new Thread(() -> {
            long[] done = {0};
            int[] shown = {-1};
            String error = null;
            try {
                for (Documents.Disc d : discs) {
                    copyDisc(d, done, () -> {
                        int at = (int) Math.min(done[0] * 1000 / total, 1000);
                        if (at != shown[0]) {
                            shown[0] = at;
                            runOnUiThread(() -> bar.setProgress(at));
                        }
                    });
                }
            } catch (IOException e) {
                Log.e(TAG, "copy failed", e);
                error = e.getMessage();
            }
            String failed = error;
            runOnUiThread(() -> {
                dialog.dismiss();
                if (failed != null) {
                    tell("The copy failed: " + failed);
                } else {
                    add(discs);
                }
            });
        }, "ps-recomp copy").start();
    }

    // Copy one disc (a cue sheet with its .bin files) into a fresh directory,
    // renamed to its copy's place once whole, so a part copy is never read.
    private void copyDisc(Documents.Disc d, long[] done, Runnable progress) throws IOException {
        File dir = documents.copyDir(d);
        File part = new File(dir.getPath() + ".part");
        deleteTree(part);
        if (!part.mkdirs()) {
            throw new IOException("cannot make " + part);
        }
        List<String[]> files = new ArrayList<>(d.bins);
        files.add(new String[] {d.name, d.uri});
        for (String[] f : files) {
            if (f[0].isEmpty() || f[0].contains("/") || f[0].equals(".") || f[0].equals("..")) {
                throw new IOException("cannot copy a file named " + f[0]);
            }
            documents.copy(f[1], new File(part, f[0]), done, progress);
        }
        deleteTree(dir);
        if (!part.renameTo(dir)) {
            throw new IOException("cannot rename " + part);
        }
    }

    // Delete a directory of files (a copy holds no directories).
    private static void deleteTree(File dir) {
        File[] files = dir.listFiles();
        if (files != null) {
            for (File f : files) {
                if (!f.delete()) {
                    Log.w(TAG, "cannot delete " + f);
                }
            }
        }
        if (dir.exists() && !dir.delete()) {
            Log.w(TAG, "cannot delete " + dir);
        }
    }

    // The bytes the discs' documents hold, -1 when one's size is unknown.
    private long need(List<Documents.Disc> discs) {
        long sum = 0;
        for (Documents.Disc d : discs) {
            List<String> uris = new ArrayList<>();
            uris.add(d.uri);
            for (String[] e : d.bins) {
                uris.add(e[1]);
            }
            for (String u : uris) {
                long s = documents.size(u);
                if (s < 0) {
                    return -1;
                }
                sum += s;
            }
        }
        return sum;
    }

    private static String megabytes(long bytes) {
        return bytes < 0 ? "size unknown" : String.format(Locale.ROOT, "%.1f MB", bytes / 1e6);
    }

    private void tell(String message) {
        Log.w(TAG, message);
        new AlertDialog.Builder(this).setMessage(message).setPositiveButton("OK", null).show();
    }
}
