/*
 * Tiny HTTPS downloader for root module scripts, run with Android's own app_process:
 *   CLASSPATH=/path/dl.jar app_process /system/bin najip.dl.Main <https-url> <out-file> [accept-header] [bearer-token]
 * Stock Android has no curl or wget for shell scripts. This uses the phone's own HTTPS stack (system certificates,
 * TLS, redirects), so nothing third-party is bundled. Written from scratch for these modules.
 * Only https is allowed, also for every redirect. The file is written to <out-file>.part and renamed when complete.
 * An optional bearer token (for a private GitHub API download) is sent only while the redirect stays on the first
 * request's host, so it is never forwarded to GitHub's signed asset host.
 * Exit codes: 0 ok, 2 usage, 3 HTTP error, 4 network or file error, 5 too large.
 */
package najip.dl;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;

public final class Main {
    private static final int MAX_REDIRECTS = 8;
    private static final long MAX_BYTES = 128L * 1024 * 1024;

    public static void main(String[] args) {
        if (args.length < 2) {
            System.err.println("usage: najip.dl.Main <https-url> <out-file> [accept]");
            System.exit(2);
        }
        String accept = args.length > 2 ? args[2] : "*/*";
        String token = args.length > 3 ? args[3] : null;
        File out = new File(args[1]);
        File part = new File(args[1] + ".part");
        try {
            URL url = new URL(args[0]);
            String originHost = url.getHost();
            HttpURLConnection c = null;
            for (int hop = 0; ; hop++) {
                if (!"https".equals(url.getProtocol())) { System.err.println("only https: " + url.getProtocol()); System.exit(2); }
                c = (HttpURLConnection) url.openConnection();
                c.setInstanceFollowRedirects(false);
                c.setConnectTimeout(15000);
                c.setReadTimeout(60000);
                c.setRequestProperty("User-Agent", "najip-dl/1");
                c.setRequestProperty("Accept", accept);
                // Send the token only while still on the first host (GitHub's redirect to its
                // signed asset host needs no auth, and must not receive the token).
                if (token != null && !token.isEmpty() && url.getHost().equals(originHost)) {
                    c.setRequestProperty("Authorization", "Bearer " + token);
                }
                int code = c.getResponseCode();
                if (code >= 300 && code < 400) {
                    String loc = c.getHeaderField("Location");
                    c.disconnect();
                    if (loc == null || hop >= MAX_REDIRECTS) { System.err.println("bad redirect"); System.exit(3); }
                    url = new URL(url, loc);
                    continue;
                }
                if (code != 200) { System.err.println("HTTP " + code); c.disconnect(); System.exit(3); }
                break;
            }
            long total = 0;
            byte[] buf = new byte[65536];
            InputStream in = c.getInputStream();
            OutputStream os = new FileOutputStream(part);
            try {
                int n;
                while ((n = in.read(buf)) > 0) {
                    total += n;
                    if (total > MAX_BYTES) { os.close(); part.delete(); System.err.println("too large"); System.exit(5); }
                    os.write(buf, 0, n);
                }
            } finally {
                os.close();
                in.close();
                c.disconnect();
            }
            if (total == 0) { part.delete(); System.err.println("empty"); System.exit(4); }
            if (out.exists() && !out.delete()) { part.delete(); System.err.println("cannot replace " + out); System.exit(4); }
            if (!part.renameTo(out)) { part.delete(); System.err.println("cannot rename"); System.exit(4); }
            System.out.println("DL_OK " + total);
            System.exit(0);
        } catch (Exception e) {
            part.delete();
            System.err.println(e.getClass().getSimpleName() + ": " + e.getMessage());
            System.exit(4);
        }
    }
}
