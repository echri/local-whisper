package info.gabrimatic.localwhisper

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/** One capture per start/resume. The decoder drains it before a new capture can start. */
internal class LiveCapture(val openAI: Boolean, val processing: Map<String, Any>?) {
    @Volatile var stopping = false
    @Volatile var ended = false
    @Volatile var error: String? = null
    private val frames = ArrayDeque<AudioPacket>()
    private var buffered = 0

    @Synchronized fun append(data: AudioPacket) {
        // Never silently drop words or grow memory indefinitely on a slow device.
        if (buffered + data.audio.size > 32000 * 60) {
            error = "Recognition fell a minute behind. Recording stopped. Try streaming or a longer preview interval."
            stopping = true
            return
        }
        frames.addLast(data)
        buffered += data.audio.size
    }

    @Synchronized fun read(): Map<String, Any?> {
        // One decision per packet, even when the decoder is catching up.
        val next = frames.removeFirstOrNull()
        buffered -= next?.audio?.size ?: 0
        return mapOf("audio" to (next?.audio ?: ByteArray(0)), "pending" to buffered,
            "original" to next?.original, "meter" to next?.meter,
            "done" to (ended && frames.isEmpty()), "error" to error, "stopping" to stopping)
    }
}

class LiveMicrophoneService : Service() {
    companion object {
        private const val CHANNEL = "live_microphone"
        private const val STOP = "info.gabrimatic.localwhisper.STOP_LIVE"
        private const val NOTIFICATION = 4420
        @Volatile private var current: LiveCapture? = null

        fun start(context: Context, openAI: Boolean, processing: Map<String, Any>?) {
            check(current == null)
            val capture = LiveCapture(openAI, processing)
            current = capture
            try {
                ContextCompat.startForegroundService(context, Intent(context, LiveMicrophoneService::class.java))
            } catch (error: Exception) {
                current = null
                throw error
            }
        }

        fun finish() { current?.stopping = true }
        fun discard() {
            finish()
            current = null
        }
        fun read(): Map<String, Any?> {
            val capture = checkNotNull(current)
            val result = capture.read()
            if (result["done"] == true) current = null
            return result
        }
    }

    private var active: LiveCapture? = null
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) {
            finish()
            if (active == null) stopSelf()
            return START_NOT_STICKY
        }
        val capture = current
        if (capture == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        active = capture
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                getSystemService(NotificationManager::class.java).createNotificationChannel(
                    NotificationChannel(CHANNEL, "Live captions", NotificationManager.IMPORTANCE_LOW),
                )
            }
            val open = PendingIntent.getActivity(this, 0,
                Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE)
            val stop = PendingIntent.getService(this, 0,
                Intent(this, LiveMicrophoneService::class.java).setAction(STOP),
                PendingIntent.FLAG_IMMUTABLE)
            val notification = NotificationCompat.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_transcription)
                .setContentTitle("Local Whisper is listening")
                .setContentText(if (capture.openAI) "Streaming audio to OpenAI" else "Live captions on this device")
                .setContentIntent(open).setOngoing(true)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .addAction(0, "Stop", stop).build()
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIFICATION, notification)
            }
            Thread({ record(capture) }, "live-microphone").start()
        } catch (_: Exception) {
            capture.error = "Open Local Whisper and allow microphone access before starting Live."
            capture.ended = true
            stopSelf()
        }
        return START_NOT_STICKY
    }

    @Suppress("MissingPermission", "WakelockTimeout")
    private fun record(capture: LiveCapture) {
        var recorder: AudioRecord? = null
        var wake: PowerManager.WakeLock? = null
        try {
            wake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "LocalWhisper:Live")
            wake.acquire()
            val mono = AudioFormat.CHANNEL_IN_MONO
            val pcm = AudioFormat.ENCODING_PCM_16BIT
            val size = AudioRecord.getMinBufferSize(16000, mono, pcm)
            check(size > 0)
            recorder = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, 16000, mono, pcm, maxOf(size * 2, 16000))
            recorder.startRecording()
            check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            val samples = ShortArray(1600)
            MicProcessor(capture.processing).use { processor ->
                while (!capture.stopping) {
                    val read = recorder.read(samples, 0, samples.size)
                    check(read > 0)
                    if (Build.VERSION.SDK_INT >= 29 && recorder.activeRecordingConfiguration?.isClientSilenced == true) {
                        capture.error = "Another app took the microphone. Live stopped."
                        break
                    }
                    capture.append(processor.packet(samples, read))
                }
            }
        } catch (_: LinkageError) {
            capture.error = "Audio processing is unavailable. Select Original in Audio processing."
        } catch (_: Exception) {
            capture.error = "The microphone stopped. Check microphone access and try again."
        } finally {
            runCatching { recorder?.release() }
            if (wake?.isHeld == true) wake.release()
            mainExecutorCompat {
                if (active === capture) {
                    active = null
                    stopSelf()
                }
                capture.ended = true
            }
        }
    }

    private fun mainExecutorCompat(block: () -> Unit) {
        android.os.Handler(mainLooper).post { block() }
    }

    override fun onDestroy() {
        active?.stopping = true
        super.onDestroy()
    }
}
