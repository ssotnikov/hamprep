package ru.radiobook.hamexam;

import android.content.Context;
import android.content.SharedPreferences;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;

import java.io.IOException;
import java.net.URL;
import java.time.LocalDate;
import java.time.ZoneId;

import javax.net.ssl.HttpsURLConnection;

final class DailyLaunchCount {
    private static final String ENDPOINT = "https://hamprep.ssotnikov.pro/__visits/android";
    private static final String PREFERENCES = "daily_launch_count";
    private static final String LAST_ATTEMPT = "last_attempt";
    private static final ZoneId MOSCOW = ZoneId.of("Europe/Moscow");
    private static final int TIMEOUT_MS = 2500;

    private DailyLaunchCount() {}

    static void record(Context activity) {
        Context context = activity.getApplicationContext();
        new Thread(() -> recordInBackground(context), "daily-launch-count").start();
    }

    private static void recordInBackground(Context context) {
        try {
            ConnectivityManager connectivity = context.getSystemService(ConnectivityManager.class);
            if (connectivity == null) return;
            Network network = connectivity.getActiveNetwork();
            if (network == null) return;
            NetworkCapabilities capabilities = connectivity.getNetworkCapabilities(network);
            if (capabilities == null
                    || !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) return;

            long day = LocalDate.now(MOSCOW).toEpochDay();
            SharedPreferences preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE);
            if (claimDay(preferences, day)) send(network);
        } catch (IOException | RuntimeException ignored) {
            // Counting is best effort. A failure never affects the handbook.
        }
    }

    private static synchronized boolean claimDay(SharedPreferences preferences, long day) {
        if (preferences.getLong(LAST_ATTEMPT, Long.MIN_VALUE) >= day) return false;
        return preferences.edit().putLong(LAST_ATTEMPT, day).commit();
    }

    private static void send(Network network) throws IOException {
        HttpsURLConnection request = (HttpsURLConnection) network.openConnection(new URL(ENDPOINT));
        try {
            request.setInstanceFollowRedirects(false);
            request.setUseCaches(false);
            request.setConnectTimeout(TIMEOUT_MS);
            request.setReadTimeout(TIMEOUT_MS);
            request.setRequestMethod("POST");
            request.setRequestProperty("User-Agent", "RadioExam");
            request.setDoOutput(true);
            request.setFixedLengthStreamingMode(0);
            request.getOutputStream().close();
            request.getResponseCode();
        } finally {
            request.disconnect();
        }
    }
}
