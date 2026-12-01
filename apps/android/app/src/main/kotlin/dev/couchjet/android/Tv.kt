package dev.couchjet.android

import android.content.Context
import android.content.pm.PackageManager

private var tv: Boolean? = null

/**
 * Android TV or Google TV: no touchscreen, a d-pad remote, a screen across the room. Android's
 * TV guide detects it by the leanback feature. Asked once: it can't change while the app runs.
 */
val Context.isTv: Boolean
    get() = tv ?: packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK).also { tv = it }

/** What the copy calls this device. */
val Context.thisDevice: String get() = if (isTv) "this TV" else "this phone"
