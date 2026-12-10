package ru.radiobook.hamexam;

import android.app.Activity;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Build;
import android.util.Log;
import android.widget.Toast;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;

import ru.rustore.sdk.appupdate.listener.InstallStateUpdateListener;
import ru.rustore.sdk.appupdate.errors.RuStoreInstallException;
import ru.rustore.sdk.appupdate.manager.RuStoreAppUpdateManager;
import ru.rustore.sdk.appupdate.manager.factory.RuStoreAppUpdateManagerFactory;
import ru.rustore.sdk.appupdate.model.AppUpdateInfo;
import ru.rustore.sdk.appupdate.model.AppUpdateOptions;
import ru.rustore.sdk.appupdate.model.AppUpdateType;
import ru.rustore.sdk.appupdate.model.InstallStatus;
import ru.rustore.sdk.appupdate.model.UpdateAvailability;
import ru.vk.store.sdk.lib.errors.InstallErrorCode;

final class RuStoreUpdates implements MainActivity.HandbookExtension {
    private static final String TAG = "RuStoreUpdates";
    private static final String ACTION_PATH = "/__rustore-update/";
    private static final long REMINDER_DELAY = TimeUnit.HOURS.toMillis(24);
    private static final AppUpdateOptions OPTIONS = new AppUpdateOptions.Builder()
            .appUpdateType(AppUpdateType.FLEXIBLE).build();

    private enum Offer { NONE, AVAILABLE, READY }
    private enum Action { NONE, DOWNLOAD, INSTALL }

    private final MainActivity activity;
    private final SharedPreferences preferences;
    private final long installedVersion;
    private final ConnectivityManager connectivity;
    private final InstallStateUpdateListener stateListener;
    private final ConnectivityManager.NetworkCallback networkListener;
    private RuStoreAppUpdateManager manager;
    private String script;
    private Offer offer = Offer.NONE;
    private Action action = Action.NONE;
    private boolean foreground;
    private boolean ready;
    private boolean destroyed;
    private boolean checked;
    private boolean checking;
    private boolean observing;
    private boolean listeningForNetwork;
    private boolean needsRefresh;
    private boolean attemptedDownload;
    private String feedback;

    RuStoreUpdates(MainActivity activity) {
        this.activity = activity;
        preferences = activity.getSharedPreferences("rustore_updates", Activity.MODE_PRIVATE);
        installedVersion = installedVersion(activity);
        connectivity = activity.getSystemService(ConnectivityManager.class);
        stateListener = state -> activity.runOnUiThread(() -> onInstallState(state.getInstallStatus()));
        networkListener = new ConnectivityManager.NetworkCallback() {
            @Override
            public void onCapabilitiesChanged(Network network, NetworkCapabilities capabilities) {
                if (capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                    activity.runOnUiThread(RuStoreUpdates.this::checkWhenAvailable);
                }
            }
        };
        try (InputStream input = activity.getAssets().open("rustore-update.js")) {
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            byte[] buffer = new byte[4096];
            int count;
            while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
            script = new String(output.toByteArray(), StandardCharsets.UTF_8);
        } catch (IOException error) {
            Log.w(TAG, "Could not read the update UI", error);
        }
    }

    @SuppressWarnings("deprecation")
    private static long installedVersion(Activity activity) {
        try {
            PackageInfo app = activity.getPackageManager().getPackageInfo(activity.getPackageName(), 0);
            return Build.VERSION.SDK_INT >= 28 ? app.getLongVersionCode() : app.versionCode;
        } catch (PackageManager.NameNotFoundException error) {
            return -1;
        }
    }

    @Override
    public void pageReady() {
        if (script == null) return;
        ready = true;
        activity.evaluateHandbook(script, ignored -> render());
        checkWhenAvailable();
    }

    @Override
    public void resume() {
        foreground = true;
        if (manager != null && (attemptedDownload || action != Action.NONE)) {
            observe();
            needsRefresh = true;
        }
        if (feedback != null) {
            Toast.makeText(activity, feedback, Toast.LENGTH_SHORT).show();
            feedback = null;
        }
        checkWhenAvailable();
    }

    @Override
    public void pause() {
        foreground = false;
        stopListeningForNetwork();
        stopObserving();
    }

    @Override
    public void destroy() {
        destroyed = true;
        pause();
    }

    @Override
    public boolean handleCommand(String path) {
        if (path == null || !path.startsWith(ACTION_PATH)) return false;
        String command = path.substring(ACTION_PATH.length());
        if (!foreground || action != Action.NONE || offer == Offer.NONE || isDeferred()) return true;
        Offer displayed = offer;
        activity.evaluateHandbook("window.rustoreUpdate && window.rustoreUpdate.canAct()", allowed -> {
            if (!"true".equals(allowed) || !foreground || destroyed || displayed != offer
                    || action != Action.NONE || isDeferred()) return;
            if ("later".equals(command)) {
                defer();
            } else if (("download".equals(command) && offer == Offer.AVAILABLE)
                    || ("install".equals(command) && offer == Offer.READY)) {
                beginAction(offer == Offer.READY ? Action.INSTALL : Action.DOWNLOAD);
            }
        });
        return true;
    }

    private void checkWhenAvailable() {
        if (!foreground || !ready || destroyed || checking || action != Action.NONE
                || (checked && !needsRefresh)) return;
        if (!online()) {
            if (!listeningForNetwork && connectivity != null) {
                try {
                    connectivity.registerDefaultNetworkCallback(networkListener);
                    listeningForNetwork = true;
                } catch (RuntimeException error) {
                    Log.d(TAG, "Network monitoring unavailable", error);
                }
            }
            return;
        }
        stopListeningForNetwork();
        checked = true;
        checking = true;
        needsRefresh = false;
        try {
            if (manager == null) manager = RuStoreAppUpdateManagerFactory.INSTANCE.create(activity);
            manager.getAppUpdateInfo()
                    .addOnSuccessListener(info -> activity.runOnUiThread(() -> {
                        checking = false;
                        if (!destroyed && action == Action.NONE) applyInfo(info);
                    }))
                    .addOnFailureListener(error -> activity.runOnUiThread(() -> {
                        checking = false;
                        Log.d(TAG, "Update check unavailable", error);
                    }));
        } catch (RuntimeException error) {
            checking = false;
            Log.d(TAG, "Update check could not start", error);
        }
    }

    private boolean online() {
        if (connectivity == null) return false;
        NetworkCapabilities capabilities = connectivity.getNetworkCapabilities(connectivity.getActiveNetwork());
        return capabilities != null && capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
    }

    private void stopListeningForNetwork() {
        if (!listeningForNetwork) return;
        connectivity.unregisterNetworkCallback(networkListener);
        listeningForNetwork = false;
    }

    private void observe() {
        if (observing || !foreground) return;
        manager.registerListener(stateListener);
        observing = true;
    }

    private void stopObserving() {
        if (!observing) return;
        observing = false;
        manager.unregisterListener(stateListener);
    }

    private void applyInfo(AppUpdateInfo info) {
        int status = info.getInstallStatus();
        int availability = info.getUpdateAvailability();
        if (status == InstallStatus.DOWNLOADED) {
            offer = Offer.READY;
        } else if (status == InstallStatus.DOWNLOADING || status == InstallStatus.PENDING
                || status == InstallStatus.INSTALLING
                || availability == UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS) {
            attemptedDownload = true;
            offer = Offer.NONE;
            observe();
        } else {
            offer = availability == UpdateAvailability.UPDATE_AVAILABLE ? Offer.AVAILABLE : Offer.NONE;
        }
        render();
    }

    private void onInstallState(int status) {
        if (destroyed || !foreground) return;
        if (status == InstallStatus.DOWNLOADED) {
            offer = Offer.READY;
        } else if (status == InstallStatus.DOWNLOADING || status == InstallStatus.PENDING
                || status == InstallStatus.INSTALLING) {
            offer = Offer.NONE;
        } else if (attemptedDownload && action == Action.NONE) {
            needsRefresh = true;
            checkWhenAvailable();
        }
        render();
    }

    private void beginAction(Action requested) {
        action = requested;
        render();
        try {
            manager.getAppUpdateInfo()
                    .addOnSuccessListener(info -> activity.runOnUiThread(() -> startIfStillSafe(requested, info)))
                    .addOnFailureListener(error -> activity.runOnUiThread(() -> actionFailed(requested, error)));
        } catch (RuntimeException error) {
            actionFailed(requested, error);
        }
    }

    private void startIfStillSafe(Action requested, AppUpdateInfo info) {
        if (destroyed || action != requested) return;
        activity.evaluateHandbook("window.rustoreUpdate && window.rustoreUpdate.canAct()", allowed -> {
            if (destroyed || action != requested) return;
            if (!foreground || !"true".equals(allowed)) {
                action = Action.NONE;
                applyInfo(info);
                return;
            }
            try {
                if (requested == Action.INSTALL && info.getInstallStatus() == InstallStatus.DOWNLOADED) {
                    manager.completeUpdate(OPTIONS)
                            .addOnSuccessListener(unused -> activity.runOnUiThread(() -> finishAction(requested)))
                            .addOnFailureListener(error -> activity.runOnUiThread(() -> actionFailed(requested, error)));
                } else if (requested == Action.DOWNLOAD && info.getInstallStatus() != InstallStatus.DOWNLOADED
                        && info.getUpdateAvailability() == UpdateAvailability.UPDATE_AVAILABLE) {
                    observe();
                    manager.startUpdateFlow(info, OPTIONS)
                            .addOnSuccessListener(result -> activity.runOnUiThread(() -> {
                                if (destroyed || action != requested) return;
                                attemptedDownload = result == Activity.RESULT_OK;
                                if (result == Activity.RESULT_CANCELED) defer();
                                finishAction(requested);
                            }))
                            .addOnFailureListener(error -> activity.runOnUiThread(() -> actionFailed(requested, error)));
                } else {
                    action = Action.NONE;
                    applyInfo(info);
                }
            } catch (RuntimeException error) {
                actionFailed(requested, error);
            }
        });
    }

    private void finishAction(Action requested) {
        if (destroyed || action != requested) return;
        action = Action.NONE;
        if (offer != Offer.READY || requested == Action.INSTALL) offer = Offer.NONE;
        needsRefresh = true;
        render();
        checkWhenAvailable();
    }

    private void actionFailed(Action requested, Throwable error) {
        if (destroyed || action != requested) return;
        action = Action.NONE;
        if (error instanceof RuStoreInstallException
                && ((RuStoreInstallException) error).getCode() == InstallErrorCode.ERROR_ABORTED) {
            defer();
            needsRefresh = true;
            checkWhenAvailable();
            return;
        }
        Log.d(TAG, "Update action failed", error);
        String message = requested == Action.INSTALL
                ? "Не удалось установить обновление" : "Не удалось начать обновление";
        if (foreground) Toast.makeText(activity, message, Toast.LENGTH_SHORT).show();
        else feedback = message;
        render();
    }

    private void defer() {
        long nextReminder = System.currentTimeMillis() + REMINDER_DELAY;
        preferences.edit().putLong("installed_version", installedVersion)
                .putLong("remind_after", nextReminder).apply();
        render();
    }

    private boolean isDeferred() {
        long now = System.currentTimeMillis();
        long until = installedVersion == preferences.getLong("installed_version", -1)
                ? preferences.getLong("remind_after", 0) : 0;
        return until > now && until - now <= REMINDER_DELAY;
    }

    private void render() {
        if (!ready || destroyed) return;
        String state = !isDeferred() && offer != Offer.NONE
                ? (offer == Offer.READY ? "ready" : "available") : "hidden";
        activity.evaluateHandbook("window.rustoreUpdate && window.rustoreUpdate.render('"
                + state + "', " + (action != Action.NONE) + ")", null);
    }
}
