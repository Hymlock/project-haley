package com.local.haley.agent;

import android.content.Context;
import android.media.AudioFormat;
import android.media.MediaCodec;
import android.media.MediaExtractor;
import android.media.MediaFormat;

import java.io.File;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.ShortBuffer;

import com.k2fsa.sherpa.onnx.*;

/**
 * Transcribes a recording on the phone with Haley's own speech recogniser (the
 * same sherpa-onnx model as the voice conversation, assets voice/asr/). The audio
 * is decoded with Android's MediaCodec (any format the phone plays), mixed to
 * mono, resampled to 16 kHz and fed in pieces; each pause ends a sentence. Nothing
 * leaves the phone. Reached by name from HaleyRecordingNotesChannel, so builds
 * without the voice bundle simply report that it is not available.
 */
public final class HaleyRecordingTranscriber {
    private static final int RATE = 16000;
    private static final long MAX_US = 3L * 3600 * 1_000_000; // three hours
    private static volatile boolean cancelled;
    private static volatile float progress;

    private HaleyRecordingTranscriber() {}

    // An over-limit recording is not a complete transcript. Check metadata
    // when available and actual sample times when the duration is unknown.
    static void requireWholeRecording(long positionUs) throws IOException {
        if (positionUs > MAX_US) {
            throw new IOException("This recording is longer than three hours. Haley cannot transcribe it in one pass.");
        }
    }

    public static void cancel() { cancelled = true; }
    public static float progress() { return progress; }

    private static OnlineRecognizer recognizer(Context app) {
        OnlineModelConfig m = new OnlineModelConfig();
        m.getTransducer().setEncoder("voice/asr/encoder.onnx");
        m.getTransducer().setDecoder("voice/asr/decoder.onnx");
        m.getTransducer().setJoiner("voice/asr/joiner.onnx");
        m.setTokens("voice/asr/tokens.txt");
        m.setNumThreads(Math.max(2, Math.min(4, Runtime.getRuntime().availableProcessors() / 2)));
        m.setProvider("cpu");
        OnlineRecognizerConfig c = new OnlineRecognizerConfig();
        c.setModelConfig(m);
        c.setEnableEndpoint(true);
        return new OnlineRecognizer(app.getAssets(), c);
    }

    /** The words spoken in the recording at [path], one sentence per line. */
    public static String transcribe(Context context, String path) throws IOException {
        File f = new File(path);
        if (!f.isFile()) throw new IOException("That recording is not on the phone any more.");
        cancelled = false;
        progress = 0f;
        MediaExtractor ex = new MediaExtractor();
        MediaCodec codec = null;
        OnlineRecognizer rec = null;
        OnlineStream stream = null;
        StringBuilder out = new StringBuilder();
        try {
            ex.setDataSource(f.getPath());
            int track = -1;
            MediaFormat format = null;
            for (int i = 0; i < ex.getTrackCount(); i++) {
                MediaFormat tf = ex.getTrackFormat(i);
                String mime = tf.getString(MediaFormat.KEY_MIME);
                if (mime != null && mime.startsWith("audio/")) { track = i; format = tf; break; }
            }
            if (track < 0) throw new IOException("That file has no sound to transcribe.");
            ex.selectTrack(track);
            long duration = format.containsKey(MediaFormat.KEY_DURATION) ? format.getLong(MediaFormat.KEY_DURATION) : 0;
            requireWholeRecording(duration);
            codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME));
            codec.configure(format, null, null, 0);
            codec.start();
            rec = recognizer(context.getApplicationContext());
            stream = rec.createStream("");
            int inRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE);
            int channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
            boolean floatPcm = false;
            double carry = 0; // resampler position between buffers
            float last = 0f;
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            boolean inputDone = false, outputDone = false;
            while (!outputDone) {
                if (cancelled) throw new IOException("Stopped.");
                if (!inputDone) {
                    int in = codec.dequeueInputBuffer(10_000);
                    if (in >= 0) {
                        ByteBuffer buf = codec.getInputBuffer(in);
                        if (buf == null) throw new IOException("The audio decoder stopped before the end of the recording.");
                        int n = ex.readSampleData(buf, 0);
                        final long sampleUs = ex.getSampleTime();
                        if (n < 0) {
                            codec.queueInputBuffer(in, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                            inputDone = true;
                        } else {
                            requireWholeRecording(sampleUs);
                            codec.queueInputBuffer(in, 0, n, sampleUs, 0);
                            ex.advance();
                        }
                    }
                }
                int o = codec.dequeueOutputBuffer(info, 10_000);
                if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    MediaFormat of = codec.getOutputFormat();
                    inRate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE);
                    channels = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
                    floatPcm = of.containsKey(MediaFormat.KEY_PCM_ENCODING)
                            && of.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT;
                } else if (o >= 0) {
                    ByteBuffer ob = codec.getOutputBuffer(o);
                    if (ob != null && info.size > 0) {
                        ob.position(info.offset).limit(info.offset + info.size);
                        ByteBuffer le = ob.slice().order(ByteOrder.LITTLE_ENDIAN);
                        int frames = info.size / ((floatPcm ? 4 : 2) * Math.max(1, channels));
                        float[] mono = new float[frames];
                        if (floatPcm) {
                            for (int i = 0; i < frames; i++) {
                                float s = 0;
                                for (int c = 0; c < channels; c++) s += le.getFloat((i * channels + c) * 4);
                                mono[i] = s / channels;
                            }
                        } else {
                            ShortBuffer sb = le.asShortBuffer();
                            for (int i = 0; i < frames; i++) {
                                float s = 0;
                                for (int c = 0; c < channels; c++) s += sb.get(i * channels + c) / 32768f;
                                mono[i] = s / channels;
                            }
                        }
                        // Linear resample to 16 kHz.
                        double step = (double) inRate / RATE;
                        int count = (int) Math.max(0, Math.floor((frames - carry) / step));
                        float[] pcm = new float[count];
                        for (int k = 0; k < count; k++) {
                            double pos = carry + k * step;
                            int i0 = (int) Math.floor(pos);
                            double frac = pos - i0;
                            float a = i0 < 0 ? last : mono[Math.min(i0, frames - 1)];
                            float b = mono[Math.min(i0 + 1, frames - 1)];
                            pcm[k] = (float) (a + (b - a) * frac);
                        }
                        carry = carry + count * step - frames;
                        if (frames > 0) last = mono[frames - 1];
                        stream.acceptWaveform(pcm, RATE);
                        while (rec.isReady(stream)) rec.decode(stream);
                        if (rec.isEndpoint(stream)) {
                            String text = rec.getResult(stream).getText().trim();
                            if (!text.isEmpty()) out.append(text).append('\n');
                            rec.reset(stream);
                        }
                        if (duration > 0) progress = Math.min(0.99f, (float) info.presentationTimeUs / duration);
                    }
                    codec.releaseOutputBuffer(o, false);
                    if ((info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outputDone = true;
                }
            }
            stream.acceptWaveform(new float[RATE / 2], RATE);
            stream.inputFinished();
            while (rec.isReady(stream)) rec.decode(stream);
            String tail = rec.getResult(stream).getText().trim();
            if (!tail.isEmpty()) out.append(tail).append('\n');
            progress = 1f;
            return out.toString().trim();
        } finally {
            if (stream != null) stream.release();
            if (rec != null) rec.release();
            if (codec != null) { try { codec.stop(); } catch (RuntimeException ignored) {} codec.release(); }
            ex.release();
        }
    }
}
