package org.psrecomp.play;

import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import android.util.Log;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Discs picked through the system picker (ACTION_OPEN_DOCUMENT): documents,
 * read where they are through a descriptor, or from a copy kept in the app's
 * storage.
 *
 * The game's code finds them through files/documents.tsv (play/document.odin),
 * a row per disc: its URI, which library.tsv keeps; the path it is read by in
 * this process ("" when it cannot be opened now); its display name; then a
 * cue sheet's .bin files, a display name and a URI each. The path is the
 * disc's kept copy, files/copies/KEY/NAME, when there is one; else its
 * descriptor's name, /proc/self/fd/N; else, for a cue sheet, a cue sheet in
 * the cache over its .bin files' descriptors, which the game's disc code
 * opens by those names (core/disc fd_android.odin). Each descriptor stays
 * open for the life of the process, so a child the game starts reads the
 * disc at the same numbers.
 */
final class Documents {
    private static final String TAG = "ps-recomp";
    // The most rows and .bin files a row the file is read with.
    private static final int MAX_ROWS = 4096;
    private static final int MAX_BINS = 99;

    /** A disc: its document, and a cue sheet's .bin files. */
    static final class Disc {
        String uri;
        String path = "";
        String name;
        final List<String[]> bins = new ArrayList<>(); // {display name, URI}
    }

    private final Context context;
    private final File index;
    // The descriptor of each document opened in this process, by URI.
    private final Map<String, Integer> fds = new HashMap<>();
    // The URIs add has written rows for that library.tsv may not name yet:
    // the launcher adds each disc dropped on it after add returns, and a
    // forget between two of those drops must not take the later disc's row.
    // One leaves once library.tsv names it.
    private final Set<String> pending = new HashSet<>();

    Documents(Context context) {
        this.context = context;
        this.index = new File(context.getFilesDir(), "documents.tsv");
    }

    /**
     * Open every disc again, as this process reads it, and rewrite the file.
     * A row library.tsv no longer names (one left by a run that ended before
     * forget) is dropped unopened and its grants let go; its copy stays, as
     * the player may have kept it.
     */
    synchronized void refresh() {
        List<Disc> discs = load();
        List<Disc> gone = orphans(discs);
        release(gone, discs);
        for (Disc d : discs) {
            try {
                d.path = readPath(d);
            } catch (IOException | RuntimeException e) {
                Log.w(TAG, "cannot open " + d.uri, e);
                d.path = "";
            }
        }
        save(discs);
    }

    /**
     * Add discs (a row by URI replaced), each opened as refresh opens it,
     * and return the ones that opened; one that does not is left out, its
     * grants let go, and named in failed. Throws when the file cannot be
     * written. Slow (a provider may read the network): not on the UI thread.
     */
    synchronized List<Disc> add(List<Disc> fresh, List<String> failed) throws IOException {
        List<Disc> discs = load();
        List<Disc> opened = new ArrayList<>();
        List<Disc> shut = new ArrayList<>();
        for (Disc f : fresh) {
            try {
                f.path = readPath(f);
            } catch (IOException | RuntimeException e) {
                Log.w(TAG, "cannot open " + f.uri, e);
                failed.add(f.name + ": " + e.getMessage());
                shut.add(f);
                continue;
            }
            discs.removeIf(d -> d.uri.equals(f.uri));
            discs.add(f);
            opened.add(f);
            pending.add(f.uri);
        }
        release(shut, discs);
        if (!save(discs)) {
            throw new IOException("cannot write " + index);
        }
        return opened;
    }

    /**
     * Drop the rows library.tsv no longer names (a disc removed, or one an
     * add replaced): close their descriptors and let go of their grants.
     * Returns the copies they leave, each a directory that exists; deleted
     * here instead when removed is false (the copy went with the row it
     * replaced), else the caller's to delete once the player says so.
     */
    synchronized List<File> forget(boolean removed) {
        List<Disc> discs = load();
        List<Disc> gone = orphans(discs);
        if (gone.isEmpty()) {
            return new ArrayList<>();
        }
        release(gone, discs);
        save(discs);
        List<File> copies = new ArrayList<>();
        for (Disc d : gone) {
            File dir = copyDir(d);
            if (!dir.isDirectory()) {
                continue;
            }
            if (removed) {
                copies.add(dir);
            } else {
                Log.i(TAG, "copy of " + d.name + " deleted: its row was replaced");
                deleteTree(dir);
            }
        }
        return copies;
    }

    /**
     * Let go of the grants of documents picked but not kept: each one no
     * row reads and no add is waiting on (a disc picked again keeps its
     * grant).
     */
    synchronized void release(List<String> uris) {
        List<String> unkept = new ArrayList<>(uris);
        unkept.removeAll(pending);
        releaseUris(unkept, load());
    }

    // The rows of discs whose URI library.tsv does not name, taken out of
    // discs. None when library.tsv cannot be read, so a failed read lets
    // nothing go.
    private List<Disc> orphans(List<Disc> discs) {
        List<Disc> gone = new ArrayList<>();
        Set<String> named = libraryPaths();
        if (named == null) {
            return gone;
        }
        pending.removeAll(named);
        for (Disc d : discs) {
            if (!named.contains(d.uri) && !pending.contains(d.uri)) {
                gone.add(d);
            }
        }
        discs.removeAll(gone);
        return gone;
    }

    // The paths library.tsv names (its rows' first field), null when it
    // cannot be read; none when there is no file.
    private Set<String> libraryPaths() {
        Set<String> paths = new HashSet<>();
        File lib = new File(context.getFilesDir(), "library.tsv");
        if (!lib.isFile()) {
            return paths;
        }
        try (BufferedReader r = new BufferedReader(new InputStreamReader(
                new FileInputStream(lib), StandardCharsets.UTF_8))) {
            for (String line; (line = r.readLine()) != null; ) {
                int tab = line.indexOf('\t');
                paths.add(tab < 0 ? line : line.substring(0, tab));
            }
        } catch (IOException e) {
            Log.e(TAG, "cannot read " + lib, e);
            return null;
        }
        return paths;
    }

    // Close the descriptors of the documents of gone (each disc's and its
    // .bin files') and let go of their grants, except a document one of the
    // kept rows reads too.
    private void release(List<Disc> gone, List<Disc> kept) {
        List<String> all = new ArrayList<>();
        for (Disc d : gone) {
            all.addAll(uris(d));
        }
        releaseUris(all, kept);
    }

    // release for documents by URI.
    private void releaseUris(List<String> gone, List<Disc> kept) {
        Set<String> used = new HashSet<>();
        for (Disc d : kept) {
            used.addAll(uris(d));
        }
        ContentResolver r = context.getContentResolver();
        for (String u : gone) {
            if (used.contains(u)) {
                continue;
            }
            Integer fd = fds.remove(u);
            if (fd != null) {
                try {
                    ParcelFileDescriptor.adoptFd(fd).close();
                } catch (IOException e) {
                    Log.w(TAG, "cannot close the descriptor of " + u, e);
                }
            }
            try {
                r.releasePersistableUriPermission(Uri.parse(u), Intent.FLAG_GRANT_READ_URI_PERMISSION);
                Log.i(TAG, "grant released: " + u);
            } catch (SecurityException e) {
                Log.w(TAG, "no grant to release for " + u);
            }
        }
    }

    /** The documents disc d reads: its own, then its .bin files'. */
    static List<String> uris(Disc d) {
        List<String> all = new ArrayList<>();
        all.add(d.uri);
        for (String[] e : d.bins) {
            all.add(e[1]);
        }
        return all;
    }

    /** Delete a directory of files (a copy holds no directories). */
    static void deleteTree(File dir) {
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

    /** The bytes a directory's files hold (a copy holds no directories). */
    static long treeSize(File dir) {
        long sum = 0;
        File[] files = dir.listFiles();
        if (files != null) {
            for (File f : files) {
                sum += f.length();
            }
        }
        return sum;
    }

    /** Where disc d's kept copy is, made or not. */
    File copyDir(Disc d) {
        return new File(new File(context.getFilesDir(), "copies"), key(d.uri));
    }

    /** The display name of the document at uri, else its last path segment. */
    String displayName(Uri uri) {
        try (Cursor c = context.getContentResolver().query(uri,
                new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst() && !c.isNull(0)) {
                return c.getString(0);
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "no display name for " + uri, e);
        }
        String last = uri.getLastPathSegment();
        return last == null ? "disc" : last;
    }

    /** The document's size in bytes, -1 when the provider does not say. */
    long size(String uri) {
        try (Cursor c = context.getContentResolver().query(Uri.parse(uri),
                new String[] {OpenableColumns.SIZE}, null, null, null)) {
            if (c != null && c.moveToFirst() && !c.isNull(0)) {
                return c.getLong(0);
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "no size for " + uri, e);
        }
        return -1;
    }

    /**
     * The discs among picked documents (URIs and display names, one order):
     * each cue sheet with the .bin files it names, found among the others by
     * display name, and each other document not one of those. A cue sheet
     * missing one throws, naming it.
     */
    List<Disc> group(List<String> uris, List<String> names) throws IOException {
        List<Disc> discs = new ArrayList<>();
        boolean[] claimed = new boolean[uris.size()];
        for (int i = 0; i < uris.size(); i++) {
            if (!names.get(i).toLowerCase(Locale.ROOT).endsWith(".cue")) {
                continue;
            }
            Disc d = new Disc();
            d.uri = uris.get(i);
            d.name = names.get(i);
            claimed[i] = true;
            for (String file : cueFiles(readText(d.uri))) {
                int at = names.indexOf(file);
                if (at < 0) {
                    throw new IOException(d.name + " needs " + file + ": pick it with the cue sheet.");
                }
                claimed[at] = true;
                d.bins.add(new String[] {file, uris.get(at)});
            }
            discs.add(d);
        }
        for (int i = 0; i < uris.size(); i++) {
            if (!claimed[i]) {
                Disc d = new Disc();
                d.uri = uris.get(i);
                d.name = names.get(i);
                discs.add(d);
            }
        }
        return discs;
    }

    /** Copy a document to file, adding each byte count copied to done[0]. */
    void copy(String uri, File file, long[] done, Runnable progress) throws IOException {
        ContentResolver r = context.getContentResolver();
        try (InputStream in = r.openInputStream(Uri.parse(uri));
                OutputStream out = new FileOutputStream(file)) {
            if (in == null) {
                throw new IOException("cannot open " + uri);
            }
            byte[] buf = new byte[1 << 20];
            for (int n; (n = in.read(buf)) > 0; ) {
                out.write(buf, 0, n);
                done[0] += n;
                progress.run();
            }
        }
    }

    // The path disc d is read by in this process: its copy, its descriptor,
    // or a cue sheet over its .bin files' descriptors. Throws when it cannot
    // be opened. A provider may block on the network: never on the UI thread.
    private String readPath(Disc d) throws IOException {
        File copy = new File(copyDir(d), d.name);
        if (copy.isFile()) {
            return copy.getPath();
        }
        if (d.bins.isEmpty()) {
            return fdPath(d.uri);
        }
        return cueOverFds(d);
    }

    private String fdPath(String uri) throws IOException {
        Integer fd = fds.get(uri);
        if (fd == null) {
            ParcelFileDescriptor pfd = context.getContentResolver().openFileDescriptor(Uri.parse(uri), "r");
            if (pfd == null) {
                throw new IOException("no descriptor for " + uri);
            }
            fd = pfd.detachFd();
            fds.put(uri, fd);
        }
        return "/proc/self/fd/" + fd;
    }

    // Write d's cue sheet with each FILE named by its .bin's descriptor, in
    // the cache, the file kept as it is when that is what it holds already
    // (so its time, which the library goes by, stays the same).
    private String cueOverFds(Disc d) throws IOException {
        StringBuilder b = new StringBuilder();
        for (String line : readText(d.uri).split("\r?\n", -1)) {
            String file = cueFile(line);
            if (file == null) {
                b.append(line).append('\n');
                continue;
            }
            String bin = null;
            for (String[] e : d.bins) {
                if (e[0].equals(file)) {
                    bin = e[1];
                }
            }
            if (bin == null) {
                throw new IOException(d.name + " names " + file + ", not picked with it");
            }
            String type = line.substring(line.lastIndexOf(' ') + 1);
            b.append("FILE \"").append(fdPath(bin)).append("\" ").append(type).append('\n');
        }
        byte[] text = b.toString().getBytes(StandardCharsets.UTF_8);
        File dir = new File(context.getCacheDir(), "documents");
        if (!dir.isDirectory() && !dir.mkdirs()) {
            throw new IOException("cannot make " + dir);
        }
        File cue = new File(dir, key(d.uri) + ".cue");
        if (!Arrays.equals(text, readFile(cue))) {
            try (OutputStream out = new FileOutputStream(cue)) {
                out.write(text);
            }
        }
        return cue.getPath();
    }

    // The files a cue sheet names, in order.
    private static List<String> cueFiles(String text) {
        List<String> files = new ArrayList<>();
        for (String line : text.split("\r?\n")) {
            String f = cueFile(line);
            if (f != null && !files.contains(f)) {
                files.add(f);
            }
        }
        return files;
    }

    // The file a cue sheet's FILE line names, null for another line: quoted,
    // or up to the last space, as core/disc's open_cue reads it.
    private static String cueFile(String line) {
        String l = line.trim();
        if (!l.regionMatches(true, 0, "FILE ", 0, 5)) {
            return null;
        }
        String rest = l.substring(5).trim();
        int q1 = rest.indexOf('"');
        int q2 = rest.lastIndexOf('"');
        if (q1 >= 0 && q2 > q1) {
            return rest.substring(q1 + 1, q2);
        }
        return rest.substring(0, Math.max(rest.lastIndexOf(' '), 0));
    }

    private String readText(String uri) throws IOException {
        try (InputStream in = context.getContentResolver().openInputStream(Uri.parse(uri))) {
            if (in == null) {
                throw new IOException("cannot open " + uri);
            }
            return new String(readAll(in, 1 << 20), StandardCharsets.UTF_8);
        }
    }

    private static byte[] readFile(File f) {
        try (InputStream in = new FileInputStream(f)) {
            return readAll(in, 1 << 20);
        } catch (IOException e) {
            return null;
        }
    }

    // At most limit bytes of in.
    private static byte[] readAll(InputStream in, int limit) throws IOException {
        byte[] buf = new byte[limit];
        int n = 0;
        for (int r; n < limit && (r = in.read(buf, n, limit - n)) > 0; ) {
            n += r;
        }
        return Arrays.copyOf(buf, n);
    }

    // A file-name key for a URI: 16 hex digits of its SHA-256.
    private static String key(String uri) {
        try {
            byte[] h = MessageDigest.getInstance("SHA-256").digest(uri.getBytes(StandardCharsets.UTF_8));
            StringBuilder b = new StringBuilder();
            for (int i = 0; i < 8; i++) {
                b.append(String.format(Locale.ROOT, "%02x", h[i]));
            }
            return b.toString();
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    private List<Disc> load() {
        List<Disc> discs = new ArrayList<>();
        if (!index.isFile()) {
            return discs;
        }
        try (BufferedReader r = new BufferedReader(new InputStreamReader(
                new FileInputStream(index), StandardCharsets.UTF_8))) {
            String line;
            while (discs.size() < MAX_ROWS && (line = r.readLine()) != null) {
                String[] f = line.split("\t", -1);
                if (f.length < 3 || f[0].isEmpty() || (f.length - 3) % 2 != 0 || f.length - 3 > 2 * MAX_BINS) {
                    Log.w(TAG, "documents.tsv: bad row skipped");
                    continue;
                }
                Disc d = new Disc();
                d.uri = f[0];
                d.path = f[1];
                d.name = f[2];
                for (int i = 3; i < f.length; i += 2) {
                    d.bins.add(new String[] {f[i], f[i + 1]});
                }
                discs.add(d);
            }
        } catch (IOException e) {
            Log.e(TAG, "cannot read " + index, e);
        }
        return discs;
    }

    // Write the file whole (tmp + rename). False, after a message, on a failure.
    private boolean save(List<Disc> discs) {
        StringBuilder b = new StringBuilder();
        for (Disc d : discs) {
            b.append(d.uri).append('\t').append(d.path).append('\t').append(clean(d.name));
            for (String[] e : d.bins) {
                b.append('\t').append(clean(e[0])).append('\t').append(e[1]);
            }
            b.append('\n');
        }
        File tmp = new File(index.getPath() + ".tmp");
        try (OutputStream out = new FileOutputStream(tmp)) {
            out.write(b.toString().getBytes(StandardCharsets.UTF_8));
        } catch (IOException e) {
            Log.e(TAG, "cannot write " + tmp, e);
            return false;
        }
        if (!tmp.renameTo(index)) {
            Log.e(TAG, "cannot rename " + tmp);
            return false;
        }
        return true;
    }

    // A name with no tab or line break, which would split its row.
    private static String clean(String name) {
        return name.replaceAll("[\t\r\n]", "_");
    }
}
