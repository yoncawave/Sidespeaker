package com.sidespeaker.app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView

class MainActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var statusView: TextView

    private val tick = object : Runnable {
        override fun run() {
            statusView.text = AudioService.status
            handler.postDelayed(this, 500)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }

        fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

        val pad = dp(24)
        val title = TextView(this).apply {
            text = "Sidespeaker"
            textSize = 32f
            gravity = Gravity.CENTER
        }
        statusView = TextView(this).apply {
            textSize = 16f
            gravity = Gravity.CENTER
            setPadding(0, pad, 0, pad)
        }

        fun modeButton(label: Int) = RadioButton(this).apply {
            id = View.generateViewId()
            setText(label)
            minHeight = dp(48)
            minWidth = dp(80)
            setPadding(dp(8), 0, dp(12), 0)
        }

        val preferences = PlaybackMode.preferences(this)
        val initialMode = PlaybackMode.read(preferences)
        val normalButton = modeButton(R.string.mode_normal)
        val fastButton = modeButton(R.string.mode_fast)
        val modes = RadioGroup(this).apply {
            id = View.generateViewId()
            orientation = RadioGroup.HORIZONTAL
            addView(normalButton, RadioGroup.LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply {
                marginEnd = dp(8)
            })
            addView(fastButton, RadioGroup.LayoutParams(WRAP_CONTENT, WRAP_CONTENT))
            check(if (initialMode == PlaybackMode.NORMAL) normalButton.id else fastButton.id)
        }

        val label = TextView(this).apply {
            setText(R.string.latency_mode)
            setTextAppearance(android.R.style.TextAppearance_Material_Subhead)
            gravity = Gravity.CENTER
            labelFor = modes.id
        }
        fun modeDescription(mode: PlaybackMode): Int = when (mode) {
            PlaybackMode.NORMAL -> R.string.mode_normal_description
            PlaybackMode.FAST -> R.string.mode_fast_description
        }

        val description = TextView(this).apply {
            setText(modeDescription(initialMode))
            setTextAppearance(android.R.style.TextAppearance_Material_Body1)
            gravity = Gravity.CENTER
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        modes.setOnCheckedChangeListener { _, checkedId ->
            if (checkedId == View.NO_ID) return@setOnCheckedChangeListener
            val selected = if (checkedId == normalButton.id) PlaybackMode.NORMAL else PlaybackMode.FAST
            preferences.edit().putString(PlaybackMode.KEY, selected.value).apply()
            description.setText(modeDescription(selected))
        }

        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(pad, pad, pad, pad)
            addView(title)
            addView(statusView)
            addView(label, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            addView(modes, LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT))
            addView(description, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        setContentView(ScrollView(this).apply {
            isFillViewport = true
            addView(content, MATCH_PARENT, WRAP_CONTENT)
        })

        if (!AudioService.running) startForegroundService(Intent(this, AudioService::class.java))
    }

    override fun onResume() {
        super.onResume()
        handler.post(tick)
    }

    override fun onPause() {
        handler.removeCallbacks(tick)
        super.onPause()
    }

    override fun onDestroy() {
        if (isFinishing) stopService(Intent(this, AudioService::class.java))
        super.onDestroy()
    }
}
