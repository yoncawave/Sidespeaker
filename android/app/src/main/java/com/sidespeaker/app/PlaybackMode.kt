package com.sidespeaker.app

import android.content.Context
import android.content.SharedPreferences

internal enum class PlaybackMode(val value: String) {
    NORMAL("normal"),
    FAST("fast");

    companion object {
        const val KEY = "latencyMode"

        fun preferences(context: Context): SharedPreferences =
            context.getSharedPreferences("playback", Context.MODE_PRIVATE)

        fun read(preferences: SharedPreferences): PlaybackMode =
            if (preferences.getString(KEY, null) == NORMAL.value) NORMAL else FAST
    }
}
