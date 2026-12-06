// Android's own decoder for "Transcribe a file…" (the Windows and Apple decoders' counterpart, reached
// through the meeting_recorder/decode channel): any audio file Android can play becomes raw 16 kHz
// mono 16-bit little-endian samples. MediaCodec gives the file's own rate and channels; they are
// mixed to mono and resampled with a windowed-sinc filter, streaming, so a 3-hour recording never
// sits in memory.
package com.alexkohanim.meeting_recorder

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.BufferedOutputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

object AudioDecode {
    private const val OUT_RATE = 16000

    /** Decode [source] into [out]; throws with a readable message when Android cannot read it. */
    fun decode(source: String, out: String) {
        val ex = MediaExtractor()
        ex.setDataSource(source)
        val track = (0 until ex.trackCount).firstOrNull {
            ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
        } ?: throw IllegalArgumentException("no sound in this file")
        ex.selectTrack(track)
        val format = ex.getTrackFormat(track)
        val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(format, null, null, 0)
        codec.start()
        var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var encoding = AudioFormat.ENCODING_PCM_16BIT
        var resampler: Resampler? = null
        val writer = SampleWriter(out)
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        try {
            while (true) {
                if (!inputDone) {
                    val i = codec.dequeueInputBuffer(10_000)
                    if (i >= 0) {
                        val n = ex.readSampleData(codec.getInputBuffer(i)!!, 0)
                        if (n < 0) {
                            codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(i, 0, n, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }
                val o = codec.dequeueOutputBuffer(info, 10_000)
                if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val f = codec.outputFormat
                    rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    if (f.containsKey(MediaFormat.KEY_PCM_ENCODING)) encoding = f.getInteger(MediaFormat.KEY_PCM_ENCODING)
                    resampler = null
                } else if (o >= 0) {
                    val buf = codec.getOutputBuffer(o)!!
                    if (info.size > 0) {
                        buf.position(info.offset).limit(info.offset + info.size)
                        val mono = toMono(buf.slice().order(ByteOrder.nativeOrder()), channels, encoding)
                        val r = resampler ?: Resampler(rate, OUT_RATE, writer).also { resampler = it }
                        r.push(mono)
                    }
                    codec.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
            }
            resampler?.finish()
        } finally {
            writer.close()
            codec.stop()
            codec.release()
            ex.release()
        }
    }

    private fun toMono(b: ByteBuffer, channels: Int, encoding: Int): FloatArray {
        val c = maxOf(channels, 1)
        return if (encoding == AudioFormat.ENCODING_PCM_FLOAT) {
            val f = b.asFloatBuffer()
            FloatArray(f.remaining() / c) { i -> var s = 0f; for (k in 0 until c) s += f.get(i * c + k); s / c }
        } else {
            val s16 = b.asShortBuffer()
            FloatArray(s16.remaining() / c) { i -> var s = 0f; for (k in 0 until c) s += s16.get(i * c + k); s / c / 32768f }
        }
    }

    private class SampleWriter(path: String) {
        private val out = BufferedOutputStream(FileOutputStream(path), 1 shl 16)
        private val two = ByteArray(2)
        fun write(x: Float) {
            val v = (x * 32768f).roundToInt().coerceIn(-32768, 32767)
            two[0] = (v and 0xFF).toByte()
            two[1] = ((v shr 8) and 0xFF).toByte()
            out.write(two)
        }
        fun close() = out.close()
    }

    /**
     * Streaming windowed-sinc (Blackman) resampler. Output sample n sits at input position
     * n * inRate / outRate, tracked in whole numbers so it never drifts; each fractional position
     * has its own precomputed filter (exact for rational rates such as 44.1 kHz and 48 kHz).
     */
    private class Resampler(private val inRate: Int, private val outRate: Int, private val writer: SampleWriter) {
        private val g = gcd(inRate, outRate)
        private val phases = min(outRate / g, 1024)
        private val cutoff = min(1.0, outRate.toDouble() / inRate) * 0.92
        private val half = (16 / cutoff).toInt() + 1
        private val taps = Array(phases) { ph ->
            val frac = ph.toDouble() / phases
            FloatArray(2 * half) { k ->
                val d = (k - half + 1) - frac
                val w = 0.42 + 0.5 * cos(PI * d / half) + 0.08 * cos(2 * PI * d / half)
                val x = PI * cutoff * d
                (cutoff * (if (d == 0.0) 1.0 else sin(x) / x) * (if (kotlin.math.abs(d) >= half) 0.0 else w)).toFloat()
            }
        }
        private var buf = FloatArray(1 shl 16)
        private var len = 0
        private var base = 0L // input index of buf[0]
        private var seen = 0L // input samples so far
        private var n = 0L // next output sample

        init { // half zeros before the start, so the first outputs have their left side
            len = half
        }

        fun push(x: FloatArray, now: Boolean = true) {
            if (len + x.size > buf.size) {
                buf = buf.copyOf(maxOf(buf.size * 2, len + x.size))
            }
            System.arraycopy(x, 0, buf, len, x.size)
            len += x.size
            seen += x.size
            if (now) drain(false)
        }

        fun finish() { // zeros after the end for the last outputs' right side; not counted as input
            push(FloatArray(half + 1), now = false)
            seen -= half + 1
            drain(true)
        }

        private fun drain(last: Boolean) {
            val total = (seen * outRate + inRate - 1) / inRate // outputs a file this long should have
            while (true) {
                if (last && n >= total) break
                val pos = n * inRate
                val i = pos / outRate // input sample at or before the output time
                val ph = ((pos % outRate) * phases / outRate).toInt()
                val first = i - half + 1 + half // + half: the zeros put before the start
                if (first + 2 * half > base + len) break
                val t = taps[ph]
                var s = 0f
                val o = (first - base).toInt()
                for (k in 0 until 2 * half) s += buf[o + k] * t[k]
                writer.write(s)
                n++
            }
            val keep = (n * inRate / outRate) - half + 1 + half - base
            if (keep > 4096) {
                val drop = keep.toInt() - 1
                System.arraycopy(buf, drop, buf, 0, len - drop)
                len -= drop
                base += drop
            }
        }

        private fun gcd(a: Int, b: Int): Int = if (b == 0) a else gcd(b, a % b)
    }
}
