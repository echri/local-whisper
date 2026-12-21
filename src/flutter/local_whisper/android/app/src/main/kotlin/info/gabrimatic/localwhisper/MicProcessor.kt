package info.gabrimatic.localwhisper

import androidx.annotation.Keep
import java.io.Closeable
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.log10

internal data class AudioPacket(
    val audio: ByteArray,
    val original: ByteArray?,
    val meter: Map<String, Any>,
)

/** Owned by one capture thread. Each packet holds up to ten 10 ms DSP frames. */
@Keep
internal class MicProcessor(settings: Map<String, Any>?) : Closeable {
    private external fun create(config: IntArray): Long
    private external fun process(handle: Long, data: ShortArray, count: Int, meter: FloatArray)
    private external fun destroy(handle: Long)

    private val values = FloatArray(5)
    private var handle = 0L
    private val keepOriginal = settings?.get("originalWav") == true
    val detectSpeech = settings?.get("enabled") == true && settings["vad"] == true

    init {
        if (settings?.get("enabled") == true) {
            fun number(key: String) = (settings.getValue(key) as Number).toInt()
            fun flag(key: String) = if (settings[key] == true) 1 else 0
            System.loadLibrary("whisper_audio")
            handle = create(intArrayOf(
                number("suppression"), flag("highPass"), flag("automatic"), flag("vad"),
                number("maxGain"), number("initialGain"), number("gainSpeed"),
                number("noiseLimit"), number("headroom"), number("manualGain"),
            ))
            check(handle != 0L)
        }
    }

    private fun pcm(data: ShortArray, count: Int): ByteArray {
        val bytes = ByteArray(count * 2)
        ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().put(data, 0, count)
        return bytes
    }

    fun packet(samples: ShortArray, count: Int): AudioPacket {
        require(count in 1..1600 && count <= samples.size)
        val original = if (keepOriginal && handle != 0L) pcm(samples, count) else null
        if (handle != 0L) {
            process(handle, samples, count, values)
        } else {
            // Original bypasses the native library, including the limiter.
            var power = 0.0
            for (i in 0 until count) power += samples[i].toDouble() * samples[i]
            values[0] = (10 * log10((power / count / (32768.0 * 32768.0)).coerceAtLeast(1e-10))).toFloat()
            values[1] = values[0]
        }
        val meter = mutableMapOf<String, Any>(
            "input" to values[0].toDouble(),
            "output" to values[1].toDouble(),
            "gain" to values[2].toDouble(),
        )
        if (detectSpeech) {
            meter["speech"] = values[4] > 0f
            if (values[3] > -100f) meter["noise"] = values[3].toDouble()
        }
        return AudioPacket(pcm(samples, count), original, meter)
    }

    override fun close() {
        if (handle != 0L) destroy(handle)
        handle = 0L
    }
}
