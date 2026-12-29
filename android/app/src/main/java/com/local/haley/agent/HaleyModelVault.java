package com.local.haley.agent;

import android.app.Activity;
import android.app.DownloadManager;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.provider.OpenableColumns;
import android.provider.Settings;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Model Vault: puts Haley's large offline model files in place without the owner copying anything.
 *
 * Downloads go through Android's DownloadManager (it keeps going when Haley is closed, resumes after
 * a dropped connection and shows its own notification). Each file has a main address and a
 * revision-pinned fallback; any address is accepted only when the size and SHA-256 match the
 * published file. Nothing reaches the network unless the owner's "Online features" switch is on.
 *
 * Files already on the phone (Download, Documents, ...) are found by name or exact size and are
 * copied or moved in only after the owner confirms on screen. Every placed file is hashed first,
 * lands under a temporary name, and is renamed into the folder ChatModel reads only when it matches.
 */
public final class HaleyModelVault {
    static final String CHANNEL = "com.local.haley/model_vault";
    public static final int PICK_REQUEST = 7352;
    private static final long MARGIN = 256L * 1024 * 1024;

    record Item(String id, String title, String purpose, String dir, String file, long size, String hash, String[] urls) {}

    private static String hf(String repo, String revision, String file) {
        return "https://huggingface.co/" + repo + "/resolve/" + revision + "/" + file;
    }

    private static Item of(ChatModel.Known k, String id, String title, String purpose, String repo, String pin) {
        return new Item(id, title, purpose, k.dir(), k.file(), k.size(), k.hash(),
            new String[] {hf(repo, "main", k.file()), hf(repo, pin, k.file())});
    }

    /** A file kept under models/[folder] as [file], published at [path] in a Hugging Face repo. */
    private static Item at(String id, String title, String purpose, String folder, String file, long size, String hash,
            String repo, String pin, String path) {
        return new Item(id, title, purpose, "models/" + folder, file, size, hash, new String[] {hf(repo, pin, path), hf(repo, "main", path)});
    }

    /** A file kept in the owner's own release (github.com/Hymlock/haley-models, v1) under [asset]. */
    private static Item ours(String id, String title, String purpose, String folder, String file, long size, String hash, String asset) {
        return new Item(id, title, purpose, "models/" + folder, file, size, hash,
            new String[] {"https://github.com/Hymlock/haley-models/releases/download/v1/" + asset});
    }

    private static final String SPEECH_REPO = "csukuangfj2/sherpa-onnx-nemotron-speech-streaming-en-0.6b-160ms-int8-2026-04-25",
            SPEECH_PIN = "237e551abd7a411ef92d3595454d9f6ab5fe7d6c",
            M2M_REPO = "Xenova/m2m100_418M", M2M_PIN = "9c374f0b7aca709787cea97b047bfbbd1559d177";
    private static final String GEMMA_REPO = "ggml-org/gemma-4-E4B-it-GGUF";
    private static final String GEMMA_PIN = "8903cb408c7df39cde2ed15fac397e6d7be92951";
    private static final String VISION_FILE = "mmproj-gemma-4-E4B-it-Q8_0.gguf";

    // ACE-Step 1.5 song files, each compared with the publisher's copy (size and hash) on Dec 10, 2026.
    private static final String SONG_REPO = "Serveurperso/ACE-Step-1.5-GGUF", SONG_PIN = "666ac70204440867d8c01ba4b119cc79c95b370a";

    static final List<Item> ITEMS = List.of(
        of(ChatModel.KNOWN.get(0), "nemotron", "Nemotron 3.5 Bolt", "Agent brain: planning and tool steps",
            "nvidia/NVIDIA-Nemotron-3.5-Bolt-E4B-4GB", "f42033d1f1cbbb6c01610ee05d33644e7a611f49"),
        of(ChatModel.KNOWN.get(1), "gemma", "Gemma 4 E4B", "Conversation brain; also reads pictures",
            GEMMA_REPO, GEMMA_PIN),
        new Item("gemma-vision", "Gemma 4 picture reader", "Lets Gemma describe pictures (needs Gemma 4 E4B)",
            "models/gemma-4-e4b", VISION_FILE, 559_874_848L,
            "9257f21a0f5358204b4a612cff83fad2e56412f4f607f0049331ce60c0cf9d34",
            new String[] {hf(GEMMA_REPO, "main", VISION_FILE), hf(GEMMA_REPO, GEMMA_PIN, VISION_FILE)}),
        // Each file below was compared with its publisher's copy (size and hash) on Dec 6, 2026.
        at("flux", "FLUX.2 klein 4B", "Makes and changes pictures (1 of 3)", "flux2-klein-4b", "flux-2-klein-4b-Q4_0.gguf", 2_460_378_560L,
            "d1023499ef3f2f82ff7c50e6778495195c1b6cc34835741778868428111f9ff4",
            "leejet/FLUX.2-klein-4B-GGUF", "3b1f5a9dc3abb32238b053aeb3d823c30afdacbd", "flux-2-klein-4b-Q4_0.gguf"),
        at("flux-text", "FLUX.2 text reader (Qwen3 4B)", "Reads the request for FLUX (2 of 3)", "flux2-klein-4b", "Qwen3-4B-Q4_K_M.gguf", 2_497_281_312L,
            "f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a",
            "unsloth/Qwen3-4B-GGUF", "22c9fc8a8c7700b76a1789366280a6a5a1ad1120", "Qwen3-4B-Q4_K_M.gguf"),
        at("flux-vae", "FLUX.2 picture decoder", "Turns FLUX's result into a picture (3 of 3)", "flux2-klein-4b", "flux2-vae.safetensors", 336_213_556L,
            "d64f3a68e1cc4f9f4e29b6e0da38a0204fe9a49f2d4053f0ec1fa1ca02f9c4b5",
            "unsloth/FLUX.2-VAE", "bda21a63a9d498e7e718221c75f0a7fed443369f", "split_files/vae/flux2-vae.safetensors"),
        at("speech", "Nemotron Speech 0.6B", "Hears you while you speak (1 of 4)", "nemotron-speech-0.6b", "encoder.int8.onnx", 652_916_849L,
            "71111f61b18e1e65e01e369434a5c0434868d2f44892742ae54240600c681209", SPEECH_REPO, SPEECH_PIN, "encoder.int8.onnx"),
        at("speech-decoder", "Nemotron Speech decoder", "Part of hearing (2 of 4)", "nemotron-speech-0.6b", "decoder.int8.onnx", 7_257_753L,
            "0be9702c2f427a2b6bb241d298e0d3836a558de1f5b9fd3018f1cce6e2b3fa98", SPEECH_REPO, SPEECH_PIN, "decoder.int8.onnx"),
        at("speech-joiner", "Nemotron Speech joiner", "Part of hearing (3 of 4)", "nemotron-speech-0.6b", "joiner.int8.onnx", 1_735_862L,
            "a35eac38a22ebceb04d230ed7afe0d68f446ba6914a036b97f14fece95967e23", SPEECH_REPO, SPEECH_PIN, "joiner.int8.onnx"),
        at("speech-tokens", "Nemotron Speech word list", "Part of hearing (4 of 4)", "nemotron-speech-0.6b", "tokens.txt", 8_952L,
            "dc0b4584ab2e4ddbf888425c076c61b736e7356a015250db7d307e6f1a8188ff", SPEECH_REPO, SPEECH_PIN, "tokens.txt"),
        at("translate-encoder", "M2M100 translation", "Offline translation (1 of 4)", "m2m100-418m", "encoder_model_quantized.onnx", 287_856_370L,
            "13a94e354a9140764eb81102d77d3ec6952d796e6f113c651eeb3c3443da0386", M2M_REPO, M2M_PIN, "onnx/encoder_model_quantized.onnx"),
        at("translate-decoder", "M2M100 translation writer", "Offline translation (2 of 4)", "m2m100-418m", "decoder_model_merged_quantized.onnx", 344_128_178L,
            "007654bcabb6cea6fd3bde34ce933137b431330b3755781145d7b6906270b45a", M2M_REPO, M2M_PIN, "onnx/decoder_model_merged_quantized.onnx"),
        at("translate-pieces", "M2M100 word pieces", "Offline translation (3 of 4)", "m2m100-418m", "sentencepiece.bpe.model", 2_423_393L,
            "d8f7c76ed2a5e0822be39f0a4f95a55eb19c78f4593ce609e2edbc2aea4d380a", M2M_REPO, M2M_PIN, "sentencepiece.bpe.model"),
        at("translate-tokens", "M2M100 word list", "Offline translation (4 of 4)", "m2m100-418m", "tokenizer.json", 7_988_527L,
            "03d9e111731c2d71f39a2c2a88499743e4c251385d07f0384b4349a23ba54363", M2M_REPO, M2M_PIN, "tokenizer.json"),
        // OpenAI's Whisper (MIT), in the form the speech engine reads; compared with the publisher's copy on Dec 14, 2026.
        at("languages-turbo", "Whisper large v3 turbo", "The interpreter hears other languages (1 of 3)", "whisper-turbo", "turbo-encoder.int8.onnx", 674_716_297L,
            "b02dcdf54f348741e93fe732b67d933c8dcb6735655f710640143081db38878b", "csukuangfj/sherpa-onnx-whisper-turbo", "2ca6ff69fc878651b770880507669577ac41c2ff", "turbo-encoder.int8.onnx"),
        at("languages-turbo-decoder", "Whisper turbo writer", "The interpreter hears other languages (2 of 3)", "whisper-turbo", "turbo-decoder.int8.onnx", 361_080_764L,
            "20accd02388482eb3a46bd615631adfdc85e1eb2c7db9ea3f02a40ffe6b81547", "csukuangfj/sherpa-onnx-whisper-turbo", "2ca6ff69fc878651b770880507669577ac41c2ff", "turbo-decoder.int8.onnx"),
        at("languages-turbo-tokens", "Whisper turbo word list", "The interpreter hears other languages (3 of 3)", "whisper-turbo", "turbo-tokens.txt", 816_730L,
            "b34b360dbb493e781e479794586d661700670d65564001f23024971d1f2fa126", "csukuangfj/sherpa-onnx-whisper-turbo", "2ca6ff69fc878651b770880507669577ac41c2ff", "turbo-tokens.txt"),
        at("languages-base", "Whisper base", "The interpreter hears other languages, small (1 of 3)", "whisper-base", "base-encoder.int8.onnx", 29_120_534L,
            "0b8fb1304b6109976038efff5ace81720e00386f3ff6b54ee8c75291ca0a1e11", "csukuangfj/sherpa-onnx-whisper-base", "bb53ee204431c90d314c1cc08d28d23e5b7927cc", "base-encoder.int8.onnx"),
        at("languages-base-decoder", "Whisper base writer", "The interpreter hears other languages, small (2 of 3)", "whisper-base", "base-decoder.int8.onnx", 130_672_026L,
            "9759d217388a01b3a4c7c15533201067b48ae819c4daafc8624e64b9409dc02d", "csukuangfj/sherpa-onnx-whisper-base", "bb53ee204431c90d314c1cc08d28d23e5b7927cc", "base-decoder.int8.onnx"),
        at("languages-base-tokens", "Whisper base word list", "The interpreter hears other languages, small (3 of 3)", "whisper-base", "base-tokens.txt", 816_730L,
            "b34b360dbb493e781e479794586d661700670d65564001f23024971d1f2fa126", "csukuangfj/sherpa-onnx-whisper-base", "bb53ee204431c90d314c1cc08d28d23e5b7927cc", "base-tokens.txt"),
        // 3D-Speaker's CAM++ (Apache 2.0) from the speech engine's own release, Dec 14, 2026.
        new Item("voice-id", "Voice ID", "Tells your voice from somebody else's, for Know my voice in Permissions", "models/voice-id",
            "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx", 29_596_979L, "98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5",
            new String[] {"https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"}),
        at("search", "MiniLM L6 memory search", "Finds the memories that matter to a request", "minilm-l6-v2", "model_qint8_arm64.onnx", 23_026_053L,
            "4278337fd0ff3c68bfb6291042cad8ab363e1d9fbc43dcb499fe91c871902474",
            "sentence-transformers/all-MiniLM-L6-v2", "1110a243fdf4706b3f48f1d95db1a4f5529b4d41", "onnx/model_qint8_arm64.onnx"),
        // Stable Audio: the publisher's own files (compared Dec 6, 2026). The rest have no single-file
        // public address, so the exact files Haley uses are kept in the owner's release with their licences.
        ours("sdxs", "SDXS small picture model", "A simpler picture in about ten seconds", "sdxs", "haley-sdxs-q4_0.gguf", 576_414_176L,
            "ff3c38e90d09fcd76b55b3205a9959887ee11fcd78d48d7678d031d5c8124947", "haley-sdxs-q4_0.gguf"),
        ours("wake-bpe", "Wake word spotter: bpe.model", "Listens only for the wake phrase", "wake-zipformer", "bpe.model", 244_837L,
            "c8a2a0129c4ab8e463164c142f82d25649661b122c8cd0b7aab5c9e80b90ad24", "wake-bpe.model"),
        ours("wake-decoder", "Wake word spotter: decoder.onnx", "Listens only for the wake phrase", "wake-zipformer", "decoder.onnx", 277_985L,
            "e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a", "wake-decoder.onnx"),
        ours("wake-encoder", "Wake word spotter: encoder.onnx", "Listens only for the wake phrase", "wake-zipformer", "encoder.onnx", 4_807_159L,
            "1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678", "wake-encoder.onnx"),
        ours("wake-joiner", "Wake word spotter: joiner.onnx", "Listens only for the wake phrase", "wake-zipformer", "joiner.onnx", 163_380L,
            "eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c", "wake-joiner.onnx"),
        ours("wake-keywords-custom-base", "Wake word spotter: keywords_custom_base.txt", "Listens only for the wake phrase", "wake-zipformer", "keywords_custom_base.txt", 32L,
            "512318bad335a57e43b1a9569815f4ef350ffa704621e3512917140bf92f117e", "wake-keywords_custom_base.txt"),
        ours("wake-keywords-haley-default", "Wake word spotter: keywords_haley_default.txt", "Listens only for the wake phrase", "wake-zipformer", "keywords_haley_default.txt", 99L,
            "8399659f5e657efd14c4efbf939174b01b231628c2defa1a57b5ef4619daf54e", "wake-keywords_haley_default.txt"),
        ours("wake-tokens", "Wake word spotter: tokens.txt", "Listens only for the wake phrase", "wake-zipformer", "tokens.txt", 5_006L,
            "fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53", "wake-tokens.txt"),
        ours("small-bpe", "Small recogniser: bpe.vocab", "The fallback for hearing you", "voice-zipformer-small", "bpe.vocab", 5_541L,
            "11c2591f001c3c7031d517176ab7e45bb54f2fa751b351fdce2c2b95629f55bb", "small-bpe.vocab"),
        ours("small-decoder", "Small recogniser: decoder.onnx", "The fallback for hearing you", "voice-zipformer-small", "decoder.onnx", 540_688L,
            "780c63ee94c7cfa314211172e5d09b406c0da2beab5c40ea2f54cc95670b76a5", "small-decoder.onnx"),
        ours("small-encoder", "Small recogniser: encoder.onnx", "The fallback for hearing you", "voice-zipformer-small", "encoder.onnx", 70_108_816L,
            "5022b2eca5b19d1bc104fcf33e26bc32604b7df553cd2e1f62e31dc7b05e9c87", "small-encoder.onnx"),
        ours("small-joiner", "Small recogniser: joiner.onnx", "The fallback for hearing you", "voice-zipformer-small", "joiner.onnx", 259_416L,
            "abd5e30f3f16fc510605c6029dba33f10e4386bd75c5bdc30cf94076864db10d", "small-joiner.onnx"),
        ours("small-silero-vad", "Small recogniser: silero_vad.onnx", "The fallback for hearing you", "voice-zipformer-small", "silero_vad.onnx", 643_854L,
            "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6", "small-silero_vad.onnx"),
        ours("small-tokens", "Small recogniser: tokens.txt", "The fallback for hearing you", "voice-zipformer-small", "tokens.txt", 5_048L,
            "49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb", "small-tokens.txt"),
        // Opus-MT language packs (Helsinki-NLP, Apache 2.0), int8 ONNX by Xenova, kept in the owner's release (Dec 19, 2026).
        ours("pack-en-es-encoder", "English to Spanish pack: encoder_model_quantized.onnx", "Translates English to Spanish on the phone (1 of 5)", "opus-mt-en-es", "encoder_model_quantized.onnx", 52_899_742L,
            "03434edd1147e6c49e22066e9dc5888235e99cc35a6711d1c4ea5b06455d5da9", "opus-en-es-encoder_model_quantized.onnx"),
        ours("pack-en-es-decoder", "English to Spanish pack: decoder_model_merged_quantized.onnx", "Translates English to Spanish on the phone (2 of 5)", "opus-mt-en-es", "decoder_model_merged_quantized.onnx", 60_212_804L,
            "58ee5ddd6e22d1693d8722b90c1486afb93700a4376cf28fd74175052ad530ae", "opus-en-es-decoder_model_merged_quantized.onnx"),
        ours("pack-en-es-source", "English to Spanish pack: source.spm", "Translates English to Spanish on the phone (3 of 5)", "opus-mt-en-es", "source.spm", 801_636L,
            "4dd547c24816a335e7b0b2e63376a8f1b3cbfc671eda5ab808dd44fdadaa8791", "opus-en-es-source.spm"),
        ours("pack-en-es-target", "English to Spanish pack: target.spm", "Translates English to Spanish on the phone (4 of 5)", "opus-mt-en-es", "target.spm", 825_924L,
            "e236ee6d866b635c0142114f8647f39831f9d92534aa2aad75c942f6a78ad0e3", "opus-en-es-target.spm"),
        ours("pack-en-es-vocab", "English to Spanish pack: vocab.json", "Translates English to Spanish on the phone (5 of 5)", "opus-mt-en-es", "vocab.json", 1_720_044L,
            "b074b4cca0036ade5a39ea97faabd534e1015482c480fc2cb02c6481983eb163", "opus-en-es-vocab.json"),
        ours("pack-es-en-encoder", "Spanish to English pack: encoder_model_quantized.onnx", "Translates Spanish to English on the phone (1 of 5)", "opus-mt-es-en", "encoder_model_quantized.onnx", 52_899_742L,
            "c01e70f8455efc350831aa2af7ed187b16829241f0018ba07d1ba643a391bc18", "opus-es-en-encoder_model_quantized.onnx"),
        ours("pack-es-en-decoder", "Spanish to English pack: decoder_model_merged_quantized.onnx", "Translates Spanish to English on the phone (2 of 5)", "opus-mt-es-en", "decoder_model_merged_quantized.onnx", 60_212_804L,
            "4cd91ab30240d295ce907b5100826031838c672005e57e524d711122d75605fa", "opus-es-en-decoder_model_merged_quantized.onnx"),
        ours("pack-es-en-source", "Spanish to English pack: source.spm", "Translates Spanish to English on the phone (3 of 5)", "opus-mt-es-en", "source.spm", 825_924L,
            "e236ee6d866b635c0142114f8647f39831f9d92534aa2aad75c942f6a78ad0e3", "opus-es-en-source.spm"),
        ours("pack-es-en-target", "Spanish to English pack: target.spm", "Translates Spanish to English on the phone (4 of 5)", "opus-mt-es-en", "target.spm", 801_636L,
            "4dd547c24816a335e7b0b2e63376a8f1b3cbfc671eda5ab808dd44fdadaa8791", "opus-es-en-target.spm"),
        ours("pack-es-en-vocab", "Spanish to English pack: vocab.json", "Translates Spanish to English on the phone (5 of 5)", "opus-mt-es-en", "vocab.json", 1_720_044L,
            "b074b4cca0036ade5a39ea97faabd534e1015482c480fc2cb02c6481983eb163", "opus-es-en-vocab.json"),
        at("song-planner-4b", "ACE-Step song planner, large (4B)", "Writes the lyrics and plans the song (large)", "ace-step-1.5", "acestep-5Hz-lm-4B-Q8_0.gguf", 4_457_323_648L,
            "972f91147a167f0c041f1b158d67985a82c0f6a852e68cdf70e46030cf08b1bc", SONG_REPO, SONG_PIN, "acestep-5Hz-lm-4B-Q8_0.gguf"),
        at("song-planner-1.7b", "ACE-Step song planner, medium (1.7B)", "Writes the lyrics and plans the song (medium)", "ace-step-1.5", "acestep-5Hz-lm-1.7B-Q8_0.gguf", 1_975_837_568L,
            "726f99a82f050b32ebc5c5e36acaa9d7acd06bfe5e579a62b00e0d0d6d0b7ec6", SONG_REPO, SONG_PIN, "acestep-5Hz-lm-1.7B-Q8_0.gguf"),
        at("song-renderer", "ACE-Step song renderer", "Sings and plays the song", "ace-step-1.5", "acestep-v15-turbo-Q4_K_M.gguf", 1_445_710_272L,
            "55b4d8514850f3d0f82536f37e99673aaf48df802b5ae5b153eea32a2e2daa5e", SONG_REPO, SONG_PIN, "acestep-v15-turbo-Q4_K_M.gguf"),
        at("song-text", "ACE-Step text reader", "Reads the style and the words for the song", "ace-step-1.5", "Qwen3-Embedding-0.6B-Q8_0.gguf", 784_144_960L,
            "972f23255e46adfe744a0eb9a0039f3c63988f65753b0968d776e8b27168c321", SONG_REPO, SONG_PIN, "Qwen3-Embedding-0.6B-Q8_0.gguf"),
        at("song-decoder", "ACE-Step sound decoder", "Turns the song into sound", "ace-step-1.5", "vae-BF16.gguf", 337_420_928L,
            "0599862ac5d15cd308e1d2e368373aea6c02e25ebd1737ad4a4562a0901b0ef8", SONG_REPO, SONG_PIN, "vae-BF16.gguf"),
        at("sound-dit", "Stable Audio Open Small", "Sound effects and short clips (1 of 3)", "stable-audio-open-small-q4", "stable-audio-open-small-dit-0.3B-v1.0-Q4_K_M.gguf", 232_533_984L,
            "540c8c5654859f8300ffce5c60d422e3977ee7344816602bde6e2469997568d5", "thepatch/stable-audio-open-small-GGUF", "4b5c61c9e516785d96613b6c37f796f89c507b5d", "stable-audio-open-small-dit-0.3B-v1.0-Q4_K_M.gguf"),
        at("sound-decoder", "Stable Audio Open Small", "Sound effects and short clips (2 of 3)", "stable-audio-open-small-q4", "stable-audio-open-small-oobleck-v1.0-Q4_K_M.gguf", 94_141_888L,
            "14e7b5bd7952187da899054af5ffe56e3eb96cd543e1b99307968f5896ba333c", "thepatch/stable-audio-open-small-GGUF", "4b5c61c9e516785d96613b6c37f796f89c507b5d", "stable-audio-open-small-oobleck-v1.0-Q4_K_M.gguf"),
        at("sound-text", "Stable Audio Open Small", "Sound effects and short clips (3 of 3)", "stable-audio-open-small-q4", "t5-base-encoder-0.1B-v1.0-Q4_K_M.gguf", 70_578_016L,
            "790560686146d2a74f3deb233e2b630cdfd7ea47819f801ca39687d66ffde4b9", "thepatch/stable-audio-open-small-GGUF", "4b5c61c9e516785d96613b6c37f796f89c507b5d", "t5-base-encoder-0.1B-v1.0-Q4_K_M.gguf"));

    /** A copy, move or check running in the background. */
    static final class Job {
        volatile String phase;
        volatile long done, total;
        volatile String message = "";
        volatile boolean cancel;
        Job(String phase, long total) { this.phase = phase; this.total = total; }
    }

    private static final Map<String, Job> JOBS = new ConcurrentHashMap<>();
    private static MethodChannel.Result pendingPick;

    private HaleyModelVault() {}

    /** True while a file of [e] is downloading, being copied or being checked. */
    static boolean settling(Context c, HaleyModelCatalog.Entry e) {
        for (String[] f : e.fileKeys()) {
            for (Item i : ITEMS) {
                if (!i.dir().equals(f[0]) || !i.file().equals(f[1])) continue;
                Job job = JOBS.get(i.id());
                if (job != null && !"failed".equals(job.phase) && !"done".equals(job.phase)) return true;
                if (prefs(c).getLong("dl." + i.id(), -1) >= 0) return true;
            }
        }
        return false;
    }

    static Item item(String id) {
        for (Item i : ITEMS) if (i.id().equals(id)) return i;
        HaleyOwnModels.Own own = HaleyOwnModels.find(id);
        return own == null ? null : own.item();
    }

    /** Haley's own files, then the models the owner added. */
    static List<Item> items(Context c) {
        List<Item> out = new ArrayList<>(ITEMS);
        for (HaleyOwnModels.Own o : HaleyOwnModels.all(c)) out.add(o.item());
        return out;
    }

    /** Where to fetch it: a place found or given after its own addresses stopped working, then those. */
    private static List<String> addresses(Context c, Item i) {
        List<String> out = new ArrayList<>();
        String found = prefs(c).getString("at." + i.id(), "");
        if (!found.isEmpty()) out.add(found);
        for (String u : i.urls()) if (!out.contains(u)) out.add(u);
        return out;
    }

    /** Null when kept. Whatever comes from there still has to match the published file exactly. */
    static String setAddress(Context c, Item i, String url) {
        if (url == null || !url.startsWith("https://")) return "That is not a web address Haley can use.";
        prefs(c).edit().putString("at." + i.id(), url).remove("msg." + i.id()).apply();
        return null;
    }

    static File target(Context c, Item i) {
        File base = c.getExternalFilesDir(null);
        return base == null ? null : new File(new File(base, i.dir()), i.file());
    }

    private static File temp(Context c, Item i, String suffix) {
        File t = target(c, i);
        return t == null ? null : new File(t.getParentFile(), i.file() + suffix);
    }

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("haley_model_vault", Context.MODE_PRIVATE);
    }

    /** The owner's "Online features" switch, as Flutter's SettingsService stores it. */
    static boolean onlineAllowed(Context c) {
        return c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getBoolean("flutter.haley_online_allowed", false);
    }

    static boolean verified(Context c, Item i) {
        File f = target(c, i);
        File stamp = ChatModel.stampFile(c, i.file());
        if (f == null || !f.isFile() || f.length() != i.size() || !stamp.isFile()) return false;
        try {
            return ChatModel.stampFor(f).equals(new String(Files.readAllBytes(stamp.toPath()), StandardCharsets.UTF_8));
        } catch (IOException e) {
            return false;
        }
    }

    private static long free(Context c) {
        File base = c.getExternalFilesDir(null);
        return base == null ? 0 : base.getUsableSpace();
    }

    static boolean allFilesAccess(Context c) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) return Environment.isExternalStorageManager();
        return c.checkSelfPermission(android.Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED;
    }

    /** Model downloads and checks under way, in the shape of {@link HaleyProgress#others}. */
    static List<Map<String, Object>> going(Context c) {
        List<Map<String, Object>> out = new ArrayList<>();
        DownloadManager dm = c.getSystemService(DownloadManager.class);
        for (Item i : items(c)) {
            Job job = JOBS.get(i.id());
            long dl = prefs(c).getLong("dl." + i.id(), -1), done = 0;
            String text;
            if (job != null) {
                if ("failed".equals(job.phase) || "done".equals(job.phase)) continue;
                text = "verifying".equals(job.phase) ? "Checking the file" : "Copying";
                done = job.done;
            } else if (dl >= 0 && dm != null) {
                try (Cursor q = dm.query(new DownloadManager.Query().setFilterById(dl))) {
                    if (q == null || !q.moveToFirst()) continue;
                    int st = q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS));
                    if (st == DownloadManager.STATUS_FAILED) continue;
                    if (st == DownloadManager.STATUS_SUCCESSFUL) {
                        // The home progress strip is also an active observer of
                        // downloads. Completion must not require opening Model Vault.
                        finishDownload(c, i, dl);
                        text = "Checking the file";
                    } else {
                        text = st == DownloadManager.STATUS_PAUSED ? "Waiting to go on" : "Downloading";
                        done = q.getLong(q.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR));
                    }
                } catch (RuntimeException unreadable) { continue; }
            } else continue;
            Map<String, Object> m = new HashMap<>();
            m.put("key", "download-" + i.id());
            m.put("title", i.title());
            m.put("text", text);
            // In megabytes: a model is larger than an int counts in bytes.
            m.put("done", (int) (Math.max(done, 0) >> 20));
            m.put("total", (int) Math.max(1, i.size() >> 20));
            m.put("seconds", 0);
            m.put("stop", true);
            out.add(m);
        }
        return out;
    }

    // ---- Status -------------------------------------------------------------------------------

    static Map<String, Object> status(Context c) {
        List<Map<String, Object>> items = new ArrayList<>();
        DownloadManager dm = c.getSystemService(DownloadManager.class);
        for (Item i : items(c)) {
            Map<String, Object> m = new HashMap<>();
            m.put("id", i.id());
            m.put("hash", i.hash());
            m.put("urls", addresses(c, i));
            m.put("title", i.title());
            m.put("purpose", i.purpose());
            m.put("file", i.file());
            m.put("size", i.size());
            File f = target(c, i);
            boolean present = f != null && f.isFile() && f.length() == i.size();
            m.put("present", present);
            m.put("verified", present && verified(c, i));
            m.put("blocked", HaleyModelCatalog.blockedFile(c, i.dir(), i.file()));
            String phase = present ? "ready" : "missing";
            long done = 0;
            String message = "";
            long dl = prefs(c).getLong("dl." + i.id(), -1);
            if (dl >= 0 && dm != null && !JOBS.containsKey(i.id())) {
                try (Cursor q = dm.query(new DownloadManager.Query().setFilterById(dl))) {
                    if (q != null && q.moveToFirst()) {
                        int st = q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS));
                        int reason = q.getInt(q.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON));
                        done = q.getLong(q.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR));
                        switch (st) {
                            case DownloadManager.STATUS_SUCCESSFUL -> { phase = "verifying"; finishDownload(c, i, dl); }
                            case DownloadManager.STATUS_FAILED -> { phase = "downloading"; message = fallback(c, i, reason); }
                            case DownloadManager.STATUS_PAUSED -> { phase = "paused"; message = pausedWhy(reason); }
                            default -> phase = "downloading";
                        }
                    } else {
                        prefs(c).edit().remove("dl." + i.id()).apply(); // cleared from the system list
                    }
                }
            }
            Job job = JOBS.get(i.id());
            if (job != null) {
                phase = job.phase;
                done = job.done;
                message = job.message;
                if ("failed".equals(job.phase) || "done".equals(job.phase)) JOBS.remove(i.id());
            } else if (message.isEmpty()) {
                message = prefs(c).getString("msg." + i.id(), "");
                if (!message.isEmpty() && present) prefs(c).edit().remove("msg." + i.id()).apply();
            }
            if ("missing".equals(phase) && !message.isEmpty()) phase = "failed";
            m.put("phase", phase);
            m.put("done", done);
            m.put("message", message);
            items.add(m);
        }
        Map<String, Object> out = new HashMap<>();
        out.put("items", items);
        File storage = c.getExternalFilesDir(null);
        // null means no measurement, while 0 is a valid full-volume reading.
        Long bytes = null;
        if (storage != null) {
            try {
                bytes = new android.os.StatFs(storage.getAbsolutePath()).getAvailableBytes();
            } catch (IllegalArgumentException | SecurityException ignored) {
                // Storage is no longer mounted or accessible.
            }
        }
        out.put("freeBytes", bytes);
        out.put("ramBytes", ChatModel.totalMemory(c));
        out.put("summary", HaleyFit.summary(HaleyFit.phone(c)));
        out.put("online", onlineAllowed(c));
        out.put("allFilesAccess", allFilesAccess(c));
        Bringing b = bringing;
        if (b != null) out.put("bringing", Map.of("n", b.n, "of", b.of, "moved", b.moved, "over", b.over, "left", List.copyOf(b.left)));
        return out;
    }

    private static String pausedWhy(int reason) {
        return switch (reason) {
            case DownloadManager.PAUSED_QUEUED_FOR_WIFI -> "Waiting for Wi-Fi.";
            case DownloadManager.PAUSED_WAITING_FOR_NETWORK -> "Waiting for a connection.";
            case DownloadManager.PAUSED_WAITING_TO_RETRY -> "Connection dropped; retrying.";
            default -> "Paused.";
        };
    }

    // ---- Download -----------------------------------------------------------------------------

    /** Returns null when started, otherwise why not. */
    static String download(Context c, Item i, boolean wifiOnly) {
        if (!onlineAllowed(c)) return "Turn on Online features in Settings first.";
        File t = target(c, i);
        if (t == null) return "Haley's storage is not available right now.";
        if (t.isFile() && t.length() == i.size()) return null;
        if (addresses(c, i).isEmpty()) return "There is no address to fetch it from. Choose its file on this phone.";
        long need = i.size() + MARGIN;
        if (free(c) < need) return String.format(Locale.ROOT, "Needs %.1f GB free; the phone has %.1f GB.", need / 1e9, free(c) / 1e9);
        HaleyModelCatalog.hold(c, i.dir(), i.file());
        prefs(c).edit().putInt("url." + i.id(), 0).putBoolean("wifi." + i.id(), wifiOnly).remove("msg." + i.id()).apply();
        return enqueue(c, i, 0);
    }

    private static String enqueue(Context c, Item i, int index) {
        if (!onlineAllowed(c)) return "Online features were turned off; the download stopped.";
        DownloadManager dm = c.getSystemService(DownloadManager.class);
        if (dm == null) return "Android's download service is missing.";
        long old = prefs(c).getLong("dl." + i.id(), -1);
        if (old >= 0) dm.remove(old);
        File part = temp(c, i, ".download");
        if (part == null) return "Haley's storage is not available right now.";
        part.getParentFile().mkdirs();
        if (part.exists()) part.delete();
        boolean wifi = prefs(c).getBoolean("wifi." + i.id(), true);
        DownloadManager.Request r = new DownloadManager.Request(Uri.parse(addresses(c, i).get(index)))
            .setTitle("Haley: " + i.title())
            .setDescription("Offline model file for Haley")
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
            .setAllowedOverMetered(!wifi)
            .setAllowedOverRoaming(false)
            .setDestinationUri(Uri.fromFile(part));
        try {
            long id = dm.enqueue(r);
            prefs(c).edit().putLong("dl." + i.id(), id).putInt("url." + i.id(), index).apply();
            return null;
        } catch (RuntimeException e) {
            return "Android refused the download: " + e.getMessage();
        }
    }

    /** A failed address moves on to the next one; the last failure is reported. */
    private static String fallback(Context c, Item i, int reason) {
        int next = prefs(c).getInt("url." + i.id(), 0) + 1;
        if (next < addresses(c, i).size()) {
            String why = enqueue(c, i, next);
            if (why == null) return "The main address failed; trying the backup address.";
            return stop(c, i, why);
        }
        return stop(c, i, "The download address no longer works (Android reason " + reason + "). Tap the notice to fix it.");
    }

    private static String stop(Context c, Item i, String why) {
        DownloadManager dm = c.getSystemService(DownloadManager.class);
        long dl = prefs(c).getLong("dl." + i.id(), -1);
        if (dl >= 0 && dm != null) dm.remove(dl);
        prefs(c).edit().remove("dl." + i.id()).putString("msg." + i.id(), why).apply();
        return why;
    }

    private static void finishDownload(Context c, Item i, long dl) {
        Job job = new Job("verifying", i.size());
        if (JOBS.putIfAbsent(i.id(), job) != null) return;
        new Thread(() -> {
            File part = temp(c, i, ".download");
            try {
                String hash = part != null && part.isFile() && part.length() == i.size()
                    ? hashFile(part, job) : null;
                if (job.cancel) throw new IOException("Stopped.");
                if (hash == null || !(i.hash().isEmpty() || i.hash().equals(hash))) {
                    if (part != null && part.isFile()) part.renameTo(temp(c, i, ".rejected"));
                    job.message = fallback(c, i, -1);
                    job.phase = prefs(c).contains("dl." + i.id()) ? "downloading" : "failed";
                    return;
                }
                place(c, i, part, hash);
                DownloadManager dm = c.getSystemService(DownloadManager.class);
                prefs(c).edit().remove("dl." + i.id()).apply();
                if (dm != null) dm.remove(dl); // the file was renamed away, so only the entry goes
                job.message = "Downloaded and checked.";
                job.phase = "done";
            } catch (IOException e) {
                job.message = "Check failed: " + e.getMessage();
                job.phase = "failed";
            }
        }, "haley-model-verify").start();
    }

    static void cancel(Context c, Item i) {
        Job job = JOBS.get(i.id());
        if (job != null) job.cancel = true;
        DownloadManager dm = c.getSystemService(DownloadManager.class);
        long dl = prefs(c).getLong("dl." + i.id(), -1);
        if (dl >= 0 && dm != null) dm.remove(dl);
        prefs(c).edit().remove("dl." + i.id()).remove("msg." + i.id()).apply();
        File part = temp(c, i, ".download");
        if (part != null) part.delete();
    }

    // ---- Local files --------------------------------------------------------------------------

    /** Model files already on the phone, matched by published name or exact size. */
    static Map<String, Object> scan(Context c) {
        Map<String, Object> out = new HashMap<>();
        List<Map<String, Object>> found = new ArrayList<>();
        out.put("access", allFilesAccess(c));
        out.put("found", found);
        List<Map<String, Object>> others = new ArrayList<>();
        out.put("others", others);
        if (!allFilesAccess(c)) return out;
        if (bringing == null || bringing.over) {
            for (Item i : items(c)) { File to = target(c, i); if (to != null) HaleyModelHandoff.sweep(to); }
            File words = dictionary(c);
            if (words != null) HaleyModelHandoff.sweep(words);
        }
        found.addAll(finds(c, others));
        // All of it, for the one question. Nothing has moved yet.
        List<Map<String, Object>> take = new ArrayList<>();
        Map<String, String> now = new HashMap<>();
        for (Bring b : bringable(c, found)) {
            now.put(b.from().getAbsolutePath(), HaleyModelHandoff.mark(b.from()));
            take.add(Map.of("path", b.from().getAbsolutePath(), "title", b.title(), "size", b.from().length()));
        }
        offered = now;
        out.put("take", take);
        return out;
    }

    private static List<Map<String, Object>> finds(Context c, List<Map<String, Object>> others) {
        List<Map<String, Object>> found = new ArrayList<>();
        File root = Environment.getExternalStorageDirectory();
        List<File> roots = List.of(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS),
            root);
        Map<String, Boolean> seen = new HashMap<>();
        for (File r : roots) walk(c, r, r == root ? 1 : 3, found, others, seen);
        return found;
    }

    private static void walk(Context c, File dir, int depth, List<Map<String, Object>> found, List<Map<String, Object>> others, Map<String, Boolean> seen) {
        File[] files = dir == null ? null : dir.listFiles();
        if (files == null) return;
        for (File f : files) {
            if (f.isDirectory()) {
                if (depth > 1 && !f.getName().startsWith(".") && !"Android".equals(f.getName())) walk(c, f, depth - 1, found, others, seen);
                continue;
            }
            if (seen.put(f.getAbsolutePath(), true) != null) continue;
            String name = f.getName().toLowerCase(Locale.ROOT);
            // Several of her files share a name (encoder.onnx, tokens.txt): the size says which.
            // Two may be the very same file (both language packs' vocab.json): the folder it lies in
            // says which, and one lying loose is for both.
            Item is = null;
            List<Item> exact = new ArrayList<>();
            for (Item i : items(c)) {
                boolean byName = name.equals(i.file().toLowerCase(Locale.ROOT)), bySize = f.length() == i.size();
                if (bySize && (byName || name.endsWith(".gguf"))) exact.add(i);
                else if (byName && is == null) is = i;
            }
            for (Item i : List.copyOf(exact)) if (new File(i.dir()).getName().equals(dir.getName())) { exact = List.of(i); break; }
            if (!exact.isEmpty()) is = exact.get(0);
            for (Item i : exact.isEmpty() && is != null ? List.of(is) : exact) {
                Map<String, Object> m = new HashMap<>();
                m.put("id", i.id());
                m.put("path", f.getAbsolutePath());
                m.put("name", f.getName());
                m.put("size", f.length());
                m.put("sizeMatches", f.length() == i.size());
                found.add(m);
            }
            // Another model file: one Haley could be given (Add new model).
            if (is == null && name.endsWith(".gguf") && f.length() > 50_000_000) {
                Map<String, Object> m = new HashMap<>(Map.of("path", f.getAbsolutePath(), "name", f.getName(), "size", f.length()));
                m.put("why", judge(c, f));
                others.add(m);
            }
        }
    }

    /** One file to bring in: where it lies, the vault files it is, and where it goes. */
    private record Bring(File from, List<Item> items, List<File> to, HaleyModelHandoff.Take in) {
        String title() { return items.isEmpty() ? from.getParentFile().getName() : items.get(0).title(); }
    }

    /** Her word list is a file of hers outside the vault's list, so what it must be is written here. */
    private static final long DICTIONARY_SIZE = 23_378_408L;
    private static final String DICTIONARY_HASH = "dd06837375e12018397d99830996d555e719d88815072e6b92ca5e1b784c8a07";
    private static File dictionary(Context c) {
        File base = c.getExternalFilesDir(null);
        return base == null ? null : new File(base, "models/dictionary/oewn.tsv");
    }

    /**
     * Everything one yes would bring in: each file the vault knows and her dictionary, in a copy of
     * her folder or lying loose. Any other file, also one in that folder, is not hers and stays.
     */
    private static List<Bring> bringable(Context c, List<Map<String, Object>> found) {
        File base = c.getExternalFilesDir(null);
        if (base == null) return List.of();
        File models = new File(base, "models");
        Map<String, Map<String, Long>> known = new HashMap<>();
        for (Item i : items(c)) known.computeIfAbsent(new File(i.dir()).getName(), k -> new HashMap<>()).put(i.file(), i.size());
        Map<String, Bring> out = new java.util.LinkedHashMap<>();
        for (String where : new String[] {Environment.DIRECTORY_DOWNLOADS, Environment.DIRECTORY_DOCUMENTS}) {
            for (HaleyModelHandoff.Take t : HaleyModelHandoff.find(Environment.getExternalStoragePublicDirectory(where), known)) {
                List<File> files = new ArrayList<>();
                HaleyModelHandoff.files(t.folder(), files);
                for (File f : files) {
                    File to = new File(new File(models, t.folder().getName()), f.getPath().substring(t.folder().getPath().length() + 1));
                    Item is = null;
                    for (Item i : items(c)) if (to.equals(target(c, i))) { is = i; break; }
                    if (f.length() != (is != null ? is.size() : to.equals(dictionary(c)) ? DICTIONARY_SIZE : -1)) continue;
                    out.put(f.getAbsolutePath(), new Bring(f, is == null ? List.of() : List.of(is), List.of(to), t));
                }
            }
        }
        Map<String, List<Item>> loose = new java.util.LinkedHashMap<>();
        for (Map<String, Object> m : found) {
            Item i = item((String) m.get("id"));
            String path = (String) m.get("path");
            if (i == null || out.containsKey(path) || !Boolean.TRUE.equals(m.get("sizeMatches"))) continue;
            File to = target(c, i);
            // One she has already goes too, once hers is proved the same: moved means nothing left behind.
            if (to != null) loose.computeIfAbsent(path, k -> new ArrayList<>()).add(i);
        }
        loose.forEach((path, is) -> {
            List<File> to = new ArrayList<>();
            for (Item i : is) to.add(target(c, i));
            out.put(path, new Bring(new File(path), is, to, null));
        });
        return List.copyOf(out.values());
    }

    /** How the bringing in stands, for the screen: it goes on when the owner leaves the page. */
    private static final class Bringing {
        final int of;
        volatile int n, moved;
        volatile boolean over;
        final List<String> left = new java.util.concurrent.CopyOnWriteArrayList<>();
        Bringing(int of) { this.of = of; }
    }
    private static volatile Bringing bringing;
    /** The files the question was about, each as it was then. */
    private static volatile Map<String, String> offered = Map.of();

    /**
     * After the owner's one yes: brings in every file named in [paths], one after another, each
     * checked. An original goes only once Haley's own is in place and right. Null when it started.
     */
    static synchronized String takeIn(Context c, java.util.Collection<?> paths) {
        if (bringing != null && !bringing.over) return "Haley is already bringing them in.";
        if (!allFilesAccess(c)) return "Haley needs All files access first.";
        List<Bring> all = new ArrayList<>();
        // Looked up afresh: only a file she finds herself, and that the yes was for.
        List<Map<String, Object>> found = finds(c, new ArrayList<>());
        for (Bring b : bringable(c, found)) if (paths.contains(b.from().getAbsolutePath())) all.add(b);
        Map<String, String> yes = offered;
        if (all.isEmpty()) return "Those files are gone.";
        Bringing now = new Bringing(all.size());
        bringing = now;
        for (Bring b : all) for (Item i : b.items()) HaleyModelCatalog.hold(c, i.dir(), i.file());
        new Thread(() -> {
            try {
                for (Bring b : all) {
                    now.n++;
                    String why = bring(c, b, yes.get(b.from().getAbsolutePath()));
                    if (why == null) {
                        now.moved++;
                        if (b.in() != null) HaleyModelHandoff.prune(b.from(), b.in().copy());
                    } else now.left.add(b.from().getName() + ": " + why + ".");
                }
            } finally {
                now.over = true;
                HaleyDiagnostics.line("model vault brought in " + now.moved + " of " + now.of);
            }
        }, "haley-model-take-in").start();
        return null;
    }

    /**
     * Null when the file is in place, checked, and its original gone; otherwise why it stayed where
     * it is. [mark]: the file as it was when the owner was asked; a changed one is not what the yes was for.
     */
    private static String bring(Context c, Bring b, String mark) {
        boolean gone = false;
        if (!HaleyModelHandoff.mark(b.from()).equals(mark)) return "it changed in the meantime";
        for (int n = 0; n < b.to().size(); n++) {
            Item i = b.items().isEmpty() ? null : b.items().get(n);
            File to = b.to().get(n);
            Job job = new Job("checking", b.from().length());
            if (i != null && JOBS.putIfAbsent(i.id(), job) != null) return "Haley is already working on it";
            HaleyModelHandoff.Watch watch = at -> { job.done = at; if (job.cancel) throw new IOException("stopped"); };
            try {
                boolean own = i != null && HaleyOwnModels.is(i.id());
                if (own) {
                    String why = HaleyGguf.cannot(HaleyOwnModels.read(b.from()));
                    if (!why.isEmpty()) throw new IOException(why);
                }
                // A file for two places is copied to the first and moved to the last.
                gone = HaleyModelHandoff.bringIn(b.from(), to, i == null ? DICTIONARY_HASH : i.hash(), n == b.to().size() - 1, MARGIN, watch);
                if (own) HaleyOwnModels.landed(c, i.id(), to, HaleyModelHandoff.hash(to, watch)); // only once it is in place
                if (i != null) ChatModel.writeStamp(c, i.file(), to);
            } catch (IOException | RuntimeException e) {
                return e.getMessage() == null ? "it could not be read" : e.getMessage();
            } finally {
                if (i != null) JOBS.remove(i.id(), job);
            }
        }
        if (!gone && !HaleyModelHandoff.mark(b.from()).equals(mark)) return "it changed in the meantime";
        return gone || b.from().delete() ? null : "it is in place, but Android kept the original";
    }

    /** Owner-confirmed: checks the file, then copies it in (keeping the original) or moves it. */
    static String importFile(Context c, Item i, String path, boolean move) {
        File src = new File(path);
        if (!src.isFile()) return "That file is gone.";
        if (src.length() != i.size()) return "That file is not the published " + i.title() + " (wrong size).";
        if (!move && free(c) < i.size() + MARGIN) return "Not enough free space to copy it; choose Move instead.";
        return startJob(c, i, move ? "checking" : "copying", job -> {
            if (move) {
                String hash = hashFile(src, job);
                if (job.cancel) throw new IOException("Stopped.");
                if (!i.hash().isEmpty() && !i.hash().equals(hash)) throw new IOException("the file does not match the published " + i.title() + ". Nothing was moved.");
                if (HaleyOwnModels.is(i.id())) HaleyOwnModels.landed(c, i.id(), src, hash); // refused: the file stays where it is
                File dest = target(c, i);
                dest.getParentFile().mkdirs();
                if (!src.renameTo(dest)) {
                    job.phase = "copying";
                    try (InputStream in = new FileInputStream(src)) { copyChecked(c, i, in, job); }
                    src.delete();
                    return "Moved in and checked.";
                }
                ChatModel.writeStamp(c, i.file(), dest);
                return "Moved in and checked.";
            }
            try (InputStream in = new FileInputStream(src)) { copyChecked(c, i, in, job); }
            return "Copied in and checked. The original is still in its folder.";
        });
    }

    static String importUri(Context c, Item i, Uri uri) {
        if (free(c) < i.size() + MARGIN) return "Not enough free space to copy it.";
        return startJob(c, i, "copying", job -> {
            try (InputStream in = c.getContentResolver().openInputStream(uri)) {
                if (in == null) throw new IOException("the file could not be opened.");
                copyChecked(c, i, in, job);
            }
            return "Copied in and checked. The original is still where it was.";
        });
    }

    interface Work { String run(Job job) throws IOException; }

    private static String startJob(Context c, Item i, String phase, Work work) {
        Job job = new Job(phase, i.size());
        if (JOBS.putIfAbsent(i.id(), job) != null) return "Haley is already working on that file.";
        HaleyModelCatalog.hold(c, i.dir(), i.file());
        new Thread(() -> {
            try {
                job.message = work.run(job);
                job.phase = "done";
            } catch (IOException | RuntimeException e) {
                job.message = "Import failed: " + e.getMessage();
                job.phase = "failed";
            }
        }, "haley-model-import").start();
        return null;
    }

    /** Copies while hashing in one pass; the copy is placed only if it matches. */
    private static void copyChecked(Context c, Item i, InputStream in, Job job) throws IOException {
        File part = temp(c, i, ".partial");
        if (part == null) throw new IOException("Haley's storage is not available.");
        part.getParentFile().mkdirs();
        MessageDigest digest = sha();
        long total = 0;
        try (OutputStream out = new FileOutputStream(part)) {
            byte[] buf = new byte[4 * 1024 * 1024];
            for (int n; (n = in.read(buf)) != -1; ) {
                if (job.cancel) throw new IOException("Stopped.");
                digest.update(buf, 0, n);
                out.write(buf, 0, n);
                total += n;
                job.done = total;
            }
        } catch (IOException e) {
            part.delete();
            throw e;
        }
        String hash = hex(digest.digest());
        if (total != i.size() || !(i.hash().isEmpty() || i.hash().equals(hash))) {
            part.delete();
            throw new IOException("the file does not match the published " + i.title() + ".");
        }
        place(c, i, part, hash);
    }

    private static void place(Context c, Item i, File checked, String hash) throws IOException {
        if (HaleyOwnModels.is(i.id())) {
            try { HaleyOwnModels.landed(c, i.id(), checked, hash); }
            catch (IOException cannot) { checked.delete(); throw cannot; } // its row stays, with the reason
        }
        File dest = target(c, i);
        if (dest == null) throw new IOException("Haley's storage is not available.");
        if (dest.exists() && !dest.delete()) throw new IOException("an older copy could not be replaced.");
        if (!checked.renameTo(dest)) throw new IOException("the checked file could not be put in place.");
        ChatModel.writeStamp(c, i.file(), dest);
    }

    private static String hashFile(File f, Job job) throws IOException {
        MessageDigest digest = sha();
        try (InputStream in = new FileInputStream(f)) {
            byte[] buf = new byte[4 * 1024 * 1024];
            long total = 0;
            for (int n; (n = in.read(buf)) != -1; ) {
                if (job.cancel) throw new IOException("Stopped.");
                digest.update(buf, 0, n);
                total += n;
                job.done = total;
            }
        }
        return hex(digest.digest());
    }

    private static MessageDigest sha() throws IOException {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new IOException(e);
        }
    }

    private static String hex(byte[] bytes) {
        StringBuilder s = new StringBuilder();
        for (byte b : bytes) s.append(String.format(Locale.ROOT, "%02x", b & 255));
        return s.toString();
    }

    // ---- A model the owner adds ------------------------------------------------------------------

    private static String judge(Context c, File f) {
        try { return judge(c, HaleyOwnModels.read(f), f.length()); }
        catch (IOException e) { return e.getMessage(); }
    }

    /** "" when Haley can use it on this phone. One rule, before it is fetched and after. */
    private static String judge(Context c, HaleyGguf.Facts f, long size) {
        String why = HaleyGguf.cannot(f);
        return why.isEmpty() ? ChatModel.totalMemory(c) < size * 1.18 ? "It needs more memory than this phone has." : "" : why;
    }

    /** Reads only the start of a model file at [url], to know what it is before gigabytes are fetched. */
    private static Map<String, Object> peek(Context c, String url) {
        Map<String, Object> out = new HashMap<>();
        java.net.HttpURLConnection to = null;
        try {
            if (!onlineAllowed(c)) throw new IOException("Turn on Online features first.");
            if (url == null || !url.startsWith("https://")) throw new IOException("That is not a web address Haley can use.");
            to = (java.net.HttpURLConnection) new java.net.URL(url).openConnection();
            to.setConnectTimeout(10_000); to.setReadTimeout(15_000);
            int code = to.getResponseCode();
            if (code != 200) throw new IOException(code == 404 ? "There is no file at that address." : "That address did not give a file (" + code + ").");
            long size = to.getContentLengthLong();
            HaleyGguf.Facts f;
            try (InputStream in = new java.io.BufferedInputStream(to.getInputStream(), 1 << 16)) { f = HaleyGguf.read(in); }
            if (size <= 0) throw new IOException("That address does not say how large the file is.");
            out.put("name", f.name()); out.put("size", size); out.put("why", judge(c, f, size));
        } catch (IOException | RuntimeException e) {
            out.put("why", e.getMessage() == null || e.getMessage().startsWith("Unable to resolve") ? "Haley could not reach that address." : e.getMessage());
        } finally { if (to != null) to.disconnect(); }
        return out;
    }

    // ---- Channel ------------------------------------------------------------------------------

    /** Home voice may inspect published-file presence, never advance or retry a transfer. */
    public static void registerInventory(Context context, BinaryMessenger messenger) {
        Context c = context.getApplicationContext();
        android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
        new MethodChannel(messenger, CHANNEL).setMethodCallHandler((call, result) -> {
            if (!"inventory".equals(call.method)) { result.notImplemented(); return; }
            new Thread(() -> {
                try {
                    if (c.getExternalFilesDir(null) == null) throw new IllegalStateException("Storage unavailable");
                    List<Map<String, Object>> items = new ArrayList<>();
                    for (Item i : ITEMS) {
                        File file = target(c, i);
                        boolean present = file != null && file.isFile() && file.length() == i.size();
                        items.add(Map.of("id", i.id(), "title", i.title(), "size", i.size(),
                            "present", present, "verified", present && verified(c, i)));
                    }
                    main.post(() -> result.success(Map.of("items", items)));
                } catch (RuntimeException unavailable) {
                    main.post(() -> result.error("vault", "Model Vault could not read storage.", null));
                }
            }, "haley-vault-inventory").start();
        });
    }

    public static void register(Activity activity, BinaryMessenger messenger) {
        Context c = activity.getApplicationContext();
        new MethodChannel(messenger, CHANNEL).setMethodCallHandler((call, result) -> {
            HaleyOwnModels.all(c);
            Object idArg = call.argument("id");
            Item i = idArg instanceof String id ? item(id) : null;
            switch (call.method) {
                case "status", "scan" -> new Thread(() -> {
                    Map<String, Object> r;
                    try { r = "status".equals(call.method) ? status(c) : scan(c); }
                    catch (RuntimeException e) { r = null; }
                    final Map<String, Object> done = r;
                    activity.runOnUiThread(() -> {
                        if (done == null) result.error("vault", "Model Vault could not read storage.", null);
                        else result.success(done);
                    });
                }, "haley-model-vault").start();
                case "download" -> {
                    if (i == null) { result.success("Unknown model."); return; }
                    result.success(download(c, i, !Boolean.FALSE.equals(call.argument("wifiOnly"))));
                }
                case "setAddress" -> result.success(i == null ? "Unknown model." : setAddress(c, i, call.argument("url")));
                case "peek" -> new Thread(() -> {
                    Map<String, Object> r = peek(c, call.argument("url"));
                    activity.runOnUiThread(() -> result.success(r));
                }, "haley-model-peek").start();
                case "judge" -> {
                    Number size = call.argument("size");
                    result.success(judge(c, new HaleyGguf.Facts(String.valueOf((Object) call.argument("kind")), "", call.argument("template"), false, 1), size == null ? 0 : size.longValue()));
                }
                case "addOwn" -> {
                    Number size = call.argument("size");
                    String url = call.argument("url");
                    result.success(HaleyOwnModels.add(c, call.argument("name"), call.argument("file"), size == null ? 0 : size.longValue(), call.argument("hash"), url == null ? "" : url));
                }
                case "dropOwn" -> {
                    if (i != null && HaleyOwnModels.is(i.id())) { cancel(c, i); HaleyOwnModels.remove(c, i.id()); }
                    result.success(null);
                }
                case "cancel" -> {
                    if (i != null) cancel(c, i);
                    result.success(null);
                }
                case "takeIn" -> new Thread(() -> {
                    String r;
                    try { r = call.argument("paths") instanceof List<?> paths ? takeIn(c, new java.util.HashSet<>(paths)) : "Those files are gone."; }
                    catch (RuntimeException e) { r = "Haley could not read storage."; }
                    final String why = r;
                    activity.runOnUiThread(() -> result.success(why));
                }, "haley-model-take-in-start").start();
                case "importFile" -> {
                    String path = call.argument("path");
                    if (i == null || path == null) { result.success("Unknown model or file."); return; }
                    result.success(importFile(c, i, path, Boolean.TRUE.equals(call.argument("move"))));
                }
                case "importUri" -> {
                    String uri = call.argument("uri");
                    if (i == null || uri == null) { result.success("Unknown model or file."); return; }
                    result.success(importUri(c, i, Uri.parse(uri)));
                }
                case "pick" -> {
                    if (pendingPick != null) { result.success(null); return; }
                    Intent pick = new Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*");
                    try {
                        pendingPick = result;
                        activity.startActivityForResult(pick, PICK_REQUEST);
                    } catch (ActivityNotFoundException e) {
                        pendingPick = null;
                        result.success(null);
                    }
                }
                case "openAccess" -> {
                    // Owner-tapped only: Android's own all-files screen; the owner decides there.
                    boolean opened = false;
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        try {
                            activity.startActivity(new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                Uri.parse("package:" + activity.getPackageName())));
                            opened = true;
                        } catch (ActivityNotFoundException ignored) {}
                    }
                    result.success(opened);
                }
                default -> result.notImplemented();
            }
        });
    }

    /** Called from MainActivity.onActivityResult; returns true when the result was ours. */
    public static boolean onActivityResult(Activity activity, int requestCode, int resultCode, Intent data) {
        if (requestCode != PICK_REQUEST) return false;
        MethodChannel.Result r = pendingPick;
        pendingPick = null;
        if (r == null) return true;
        Uri uri = resultCode == Activity.RESULT_OK && data != null ? data.getData() : null;
        if (uri == null) { r.success(null); return true; }
        String name = "";
        long size = -1;
        try (Cursor q = activity.getContentResolver().query(uri, null, null, null, null)) {
            if (q != null && q.moveToFirst()) {
                int n = q.getColumnIndex(OpenableColumns.DISPLAY_NAME), s = q.getColumnIndex(OpenableColumns.SIZE);
                if (n >= 0) name = q.getString(n);
                if (s >= 0 && !q.isNull(s)) size = q.getLong(s);
            }
        } catch (RuntimeException ignored) {}
        String match = null;
        for (Item i : items(activity)) {
            if (size == i.size() || i.file().equalsIgnoreCase(name)) { match = i.id(); if (size == i.size()) break; }
        }
        Map<String, Object> m = new HashMap<>();
        m.put("uri", uri.toString());
        m.put("name", name == null ? "" : name);
        m.put("size", size);
        m.put("id", match);
        r.success(m);
        return true;
    }
}
