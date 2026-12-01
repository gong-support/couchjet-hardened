package dev.couchjet.android

import java.text.NumberFormat
import java.util.Locale
import kotlin.math.roundToInt
import uniffi.rp_ffi.EngineStats

/** What the engine measured over the last second, as the stream readout shows it. */
data class StreamStats(
    /** The engine reports an unknown round trip as 0. */
    val rttMs: Double = 0.0,
    /** Frames that reach the screen per second. */
    val fps: Int = 0,
    val mbps: Double = 0.0,
    /** Frames arriving from the console per second. */
    val fpsNet: Int = 0,
    /** Of [fps], the frames made between real ones (smoother motion); 0 when it is off. */
    val fpsGenerated: Int = 0,
    val lossPct: Double = 0.0,
    /** Since the stream started. */
    val framesDropped: Long = 0,
    /** Per-frame averages: collecting a frame's packets, decoding it, decoded to on screen. */
    val receiveMs: Double = 0.0,
    val decodeMs: Double = 0.0,
    val displayMs: Double = 0.0,
) {
    /** A dash stands in until the first report lands, so a zero never passes for a reading. */
    val measured: Boolean get() = fps > 0 && rttMs.isFinite()

    companion object {
        /** A rate that isn't a finite number reads as 0, which shows as a dash. */
        private fun rate(v: Float) = if (v.isFinite()) v.roundToInt() else 0

        fun of(s: EngineStats) = StreamStats(
            rttMs = s.rttMs.toDouble(),
            fps = rate(s.fpsPresented),
            mbps = s.mbps.toDouble(),
            fpsNet = rate(s.fpsNet),
            fpsGenerated = rate(s.fpsGenerated),
            lossPct = s.lossPct.toDouble(),
            framesDropped = s.framesDropped.toLong(),
            receiveMs = s.assemblyMs.toDouble(),
            decodeMs = s.decodeMs.toDouble(),
            displayMs = s.glassMs.toDouble(),
        )
    }
}

/** One of the three figures worth reading from the couch. */
data class Headline(val label: String, val value: String, val unit: String)

/** One of the three stages of a frame. */
data class Stage(val name: String, val ms: Double, val text: String)

/** The readout as words, in the Mac and iPad app's wording for the figures it shares with them. Pure, so the "measured" rules can be tested. */
class Readout(
    private val s: StreamStats,
    private val locale: Locale = Locale.getDefault(),
    /** The controller's charge as words, when a pad is connected and can say. */
    private val controller: String? = null,
) {
    /** A figure once measured, with [unit] after it; a dash before that, or when it isn't a finite number. */
    private fun figure(v: Double, places: Int, unit: String = "") =
        if (s.measured && v.isFinite()) String.format(locale, "%.${places}f", v) + unit else DASH

    val headlines: List<Headline>
        get() = listOf(
            Headline("Frame rate", if (s.fps > 0) s.fps.toString() else DASH, "fps"),
            Headline("Delay", if (s.rttMs.isFinite() && s.rttMs > 0) String.format(locale, "%.0f", s.rttMs) else DASH, "ms"),
            Headline("Data", figure(s.mbps, 1), "Mbps"),
        )

    /** Receive, Prepare, Display. No total: time spent waiting for the decoder isn't measured, so a sum would read low exactly when things lag. */
    val stages: List<Stage>
        get() = listOf("Receive" to s.receiveMs, "Prepare" to s.decodeMs, "Display" to s.displayMs)
            .map { (name, ms) -> Stage(name, ms, figure(ms, 1, " ms")) }

    /** The share of the bar each stage takes; empty until measured, or when a stage isn't a finite number. */
    val shares: List<Float>
        get() {
            val total = stages.sumOf { it.ms }
            val ok = s.measured && total.isFinite() && total > 0 && stages.all { it.ms >= 0 }
            return if (ok) stages.map { (it.ms / total).toFloat() } else emptyList()
        }

    /** "Made smoother" only shows when the engine makes extra frames. */
    val rows: List<Pair<String, String>>
        get() = buildList {
            add("Sent by console" to if (s.measured) "${s.fpsNet} fps" else DASH)
            if (s.measured && s.fpsGenerated > 0) add("Made smoother" to "${s.fpsGenerated} fps")
            add("Data lost" to figure(s.lossPct, 1, "%"))
            add("Frames not shown" to if (s.measured) NumberFormat.getIntegerInstance(locale).format(s.framesDropped) else DASH)
            controller?.let { add("Controller" to it) }
        }

    companion object {
        const val DASH = "–"
    }
}
