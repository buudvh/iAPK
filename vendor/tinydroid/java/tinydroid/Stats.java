package tinydroid;

import android.os.SystemProperties;
import android.util.Log;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.UUID;
import org.json.*;

/**
 * Statistics, unless somebody has turned them off: the home screen says that they are sent, and from then on once a day a few numbers go to PostHog. All that is sent is in `message`, and docs/privacy.md says it in words.
 * Only the packages of this project know where to send it. Any other Tinydroid sends nothing and says nothing about it.
 */
public final class Stats {
    /** The most memory in KiB, pictures, for how many ns they followed each other, crashes: from the host (host/src/tally.rs), which counts only while they are on */
    private static final File TALLY = new File("/data/system/tally");
    /** Where to, the key for it, the version of Tinydroid, the system that it runs on */
    private static String[] to() { return SystemProperties.get("tinydroid.stats", "").split(" "); }
    /** Could this Tinydroid send any? */
    public static boolean can() { return to().length == 4; }
    private static boolean online() { return can() && SystemProperties.get("tinydroid.net", "").equals("true"); }
    public static boolean on() { return Prefs.stats().length() > 1; }
    /** Whoever turns them off is forgotten here, and gets another number if they are ever turned on again. */
    public static void on(boolean yes) {
        if (yes && on()) return;
        Prefs.stats(yes ? UUID.randomUUID().toString() : "0");
        if (!yes) TALLY.delete();
    }
    /** Nobody has been told so far. Whoever said no when an older version asked has been, and they stay off. */
    public static boolean untold() { return online() && Prefs.stats().isEmpty(); }
    /** The home screen is there: what was counted since the last time goes out, once a day. */
    public static void send() {
        String day = Long.toString(System.currentTimeMillis() / 86400000);
        if (!online() || !on() || !TALLY.exists() || Prefs.sent().equals(day)) return;
        new Thread(() -> { try { post(day); } catch (IOException | JSONException | RuntimeException e) { Log.i("Stats", "not sent: " + e); } }, "stats").start();
    }
    private static JSONObject message(String version, String system, String now) throws IOException, JSONException {
        String[] n = new String(Files.readAllBytes(TALLY.toPath()), StandardCharsets.UTF_8).trim().split(" ");
        long kb = Long.parseLong(n[0]), pictures = Long.parseLong(n[1]), ns = Long.parseLong(n[2]);
        JSONObject p = new JSONObject().put("version", version).put("system", system).put("ram_mb", (kb + 512) / 1024).put("crashes", Long.parseLong(n[3])).put("$ip", "0.0.0.0").put("$geoip_disable", true);
        // (PostHog keeps the address that a message names, and that of the sender only if there is none)
        if (ns > 0) p.put("fps", Math.round(pictures * 1e9 / ns));
        // a number for this message, made of the time and of chance (UUID version 7)
        UUID r = UUID.randomUUID(), u = new UUID(System.currentTimeMillis() << 16 | 0x7000 | r.getMostSignificantBits() & 0xfff, r.getLeastSignificantBits());
        JSONObject e = new JSONObject().put("event", "day").put("uuid", u.toString()).put("distinct_id", Prefs.stats()).put("timestamp", now).put("options", new JSONObject().put("process_person_profile", false)).put("properties", p);
        return new JSONObject().put("created_at", now).put("batch", new JSONArray().put(e));
    }
    private static void post(String day) throws IOException, JSONException {
        String[] to = to();
        String now = java.time.Instant.now().toString(), m = message(to[2], to[3], now).toString();
        byte[] b = m.getBytes(StandardCharsets.UTF_8);
        HttpURLConnection c = (HttpURLConnection) new URL(to[0] + "/i/v1/analytics/events").openConnection();
        try {
            c.setConnectTimeout(20000); c.setReadTimeout(20000);
            c.setDoOutput(true); c.setFixedLengthStreamingMode(b.length);
            // (without a User-Agent the library would write one that tells more)
            String[] h = { "Authorization", "Bearer " + to[1], "Content-Type", "application/json", "User-Agent", "tinydroid/" + to[2], "PostHog-Sdk-Info", "tinydroid/" + to[2], "PostHog-Request-Id", UUID.randomUUID().toString(), "PostHog-Attempt", "1", "PostHog-Request-Timestamp", now };
            for (int i = 0; i < h.length; i += 2) c.setRequestProperty(h[i], h[i + 1]);
            try (OutputStream o = c.getOutputStream()) { o.write(b); }
            int r = c.getResponseCode();
            Log.i("Stats", "answer " + r + " to " + m);
            // what is wrong today is wrong for the whole day; if only the server is busy, the next home screen tries again
            if (r == 408 || r == 429 || r >= 500) return;
            Prefs.sent(day);
            if (r == 200) TALLY.delete();
        } finally { c.disconnect(); }
    }
}
