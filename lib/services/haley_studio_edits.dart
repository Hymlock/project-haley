// The studio's edits as FFmpeg argument lists (run by ffmpeg_kit_flutter_new).
// Pure Dart so every edit is tested directly. Edits always write a new file
// next to the original; nothing is overwritten.

enum StudioEdit { trim, cut, fadeIn, fadeOut, normalize, convert, join, extractAudio, louder, quieter, speed, reverse }

class HaleyStudioEdits {
  HaleyStudioEdits._();

  static String _t(double s) => s.toStringAsFixed(3);

  static bool isVideo(String path) => RegExp(r'\.(mp4|mkv|mov|webm|3gp|avi|m4v)$', caseSensitive: false).hasMatch(path);

  /// Keep only [start]..[end] seconds.
  static List<String> trim(String inPath, String out, double start, double end) => [
        '-y', '-i', inPath,
        if (isVideo(inPath)) ...['-ss', _t(start), '-to', _t(end)]
        else ...['-af', 'atrim=start=${_t(start)}:end=${_t(end)},asetpts=PTS-STARTPTS'],
        if (isVideo(inPath)) ...['-c:v', 'libx264', '-preset', 'veryfast', '-c:a', 'aac'],
        out,
      ];

  /// Remove [start]..[end] seconds and join what is left.
  static List<String> cut(String inPath, String out, double start, double end) {
    final keep = "between(t,0,${_t(start)})+gte(t,${_t(end)})";
    return isVideo(inPath)
        ? ['-y', '-i', inPath, '-vf', "select='$keep',setpts=N/FRAME_RATE/TB", '-af', "aselect='$keep',asetpts=N/SR/TB",
            '-c:v', 'libx264', '-preset', 'veryfast', '-c:a', 'aac', out]
        : ['-y', '-i', inPath, '-filter_complex',
            '[0:a]asplit[a][b];[a]atrim=end=${_t(start)},asetpts=PTS-STARTPTS[x];'
            '[b]atrim=start=${_t(end)},asetpts=PTS-STARTPTS[y];[x][y]concat=n=2:v=0:a=1[aout]',
            '-map', '[aout]', out];
  }

  static List<String> fadeIn(String inPath, String out, double seconds) => [
        '-y', '-i', inPath, '-af', 'afade=t=in:st=0:d=${_t(seconds)}',
        if (isVideo(inPath)) ...['-vf', 'fade=t=in:st=0:d=${_t(seconds)}', '-c:v', 'libx264', '-preset', 'veryfast'],
        out,
      ];

  /// Fade out over the last [seconds]; needs the length.
  static List<String> fadeOut(String inPath, String out, double seconds, double length) {
    final st = (length - seconds).clamp(0, length).toDouble();
    return [
      '-y', '-i', inPath, '-af', 'afade=t=out:st=${_t(st)}:d=${_t(seconds)}',
      if (isVideo(inPath)) ...['-vf', 'fade=t=out:st=${_t(st)}:d=${_t(seconds)}', '-c:v', 'libx264', '-preset', 'veryfast'],
      out,
    ];
  }

  /// Even out loudness to the broadcast standard (EBU R128).
  static List<String> normalize(String inPath, String out) => [
        '-y', '-i', inPath, '-af', 'loudnorm=I=-16:TP=-1.5:LRA=11',
        if (isVideo(inPath)) ...['-c:v', 'copy'],
        out,
      ];

  static List<String> volume(String inPath, String out, double db) => [
        '-y', '-i', inPath, '-af', 'volume=${db.toStringAsFixed(1)}dB',
        if (isVideo(inPath)) ...['-c:v', 'copy'],
        out,
      ];

  /// Play faster or slower (0.5 to 2), keeping the pitch.
  static List<String> speed(String inPath, String out, double factor) {
    final f = factor.clamp(0.5, 2.0).toDouble();
    return isVideo(inPath)
        ? ['-y', '-i', inPath, '-filter:v', 'setpts=${(1 / f).toStringAsFixed(4)}*PTS', '-filter:a', 'atempo=${f.toStringAsFixed(3)}',
            '-c:v', 'libx264', '-preset', 'veryfast', out]
        : ['-y', '-i', inPath, '-filter:a', 'atempo=${f.toStringAsFixed(3)}', out];
  }

  static List<String> reverse(String inPath, String out) => [
        '-y', '-i', inPath, '-af', 'areverse',
        if (isVideo(inPath)) ...['-vf', 'reverse', '-c:v', 'libx264', '-preset', 'veryfast'],
        out,
      ];

  /// Re-encode by the output's extension (mp3, wav, m4a, flac, ogg, mp4, ...).
  static List<String> convert(String inPath, String out) {
    final ext = out.split('.').last.toLowerCase();
    final codec = switch (ext) {
      'mp3' => ['-c:a', 'libmp3lame', '-q:a', '2'],
      'm4a' || 'aac' => ['-c:a', 'aac', '-b:a', '192k'],
      'flac' => ['-c:a', 'flac'],
      'ogg' => ['-c:a', 'libvorbis', '-q:a', '5'],
      'opus' => ['-c:a', 'libopus', '-b:a', '128k'],
      'wav' => ['-c:a', 'pcm_s16le'],
      'mp4' || 'mov' || 'mkv' => ['-c:v', 'libx264', '-preset', 'veryfast', '-c:a', 'aac'],
      'webm' => ['-c:v', 'libvpx-vp9', '-c:a', 'libopus'],
      _ => <String>[],
    };
    return ['-y', '-i', inPath, if (!isVideo(out)) '-vn', ...codec, out];
  }

  /// Join several files one after another (re-encoded so mixed formats work).
  static List<String> join(List<String> inPaths, String out) {
    final video = inPaths.every(isVideo) && isVideo(out);
    final n = inPaths.length;
    final streams = [for (var i = 0; i < n; i++) video ? '[$i:v:0][$i:a:0]' : '[$i:a:0]'].join();
    return [
      '-y',
      for (final p in inPaths) ...['-i', p],
      '-filter_complex', '${streams}concat=n=$n:v=${video ? 1 : 0}:a=1${video ? '[v][a]' : '[a]'}',
      if (video) ...['-map', '[v]'],
      '-map', '[a]',
      if (video) ...['-c:v', 'libx264', '-preset', 'veryfast', '-c:a', 'aac'],
      out,
    ];
  }

  /// The sound track of a video as its own file.
  static List<String> extractAudio(String inPath, String out) => ['-y', '-i', inPath, '-vn', ..._codecFor(out), out];

  static List<String> _codecFor(String out) {
    final args = convert('x.wav', out);
    final i = args.indexOf('-vn');
    return args.sublist(i + 1, args.length - 1);
  }
}
