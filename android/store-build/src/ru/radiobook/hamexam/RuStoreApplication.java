package ru.radiobook.hamexam;

import android.app.Application;

public final class RuStoreApplication extends Application implements MainActivity.HandbookExtension.Factory {
    @Override
    public MainActivity.HandbookExtension create(MainActivity activity) {
        return new RuStoreUpdates(activity);
    }
}
