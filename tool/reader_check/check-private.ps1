param([Parameter(Mandatory=$true)][string]$ClassPath)
$ErrorActionPreference = 'Stop'
# Compile the production reader with cached Android/app classes, then run it
# with just the Android lifecycle/audio operations simulated. No device/Gradle.
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$out = Join-Path ([IO.Path]::GetTempPath()) ('haley-reader-privacy-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $out | Out-Null
$sources = [System.Collections.Generic.List[string]]::new()
function Stub([string]$name, [string]$source) {
    $file = Join-Path $out ($name + '.java')
    [IO.File]::WriteAllText($file, $source)
    $sources.Add($file)
}
Stub 'Context' @"
package android.content;
public class Context {
    private final android.app.KeyguardManager lock = new android.app.KeyguardManager();
    private final android.os.PowerManager power = new android.os.PowerManager();
    public Context getApplicationContext() { return this; }
    public <T> T getSystemService(Class<T> service) {
        if (service.isInstance(lock)) return service.cast(lock);
        if (service.isInstance(power)) return service.cast(power);
        return null;
    }
}
"@
Stub 'KeyguardManager' @"
package android.app;
public class KeyguardManager {
    public boolean locked;
    public boolean isDeviceLocked() { return locked; }
    public boolean isKeyguardLocked() { return locked; }
}
"@
Stub 'PowerManager' @"
package android.os;
public class PowerManager {
    public boolean interactive = true;
    public boolean isInteractive() { return interactive; }
}
"@
Stub 'SystemClock' @"
package android.os;
public class SystemClock {
    public static long elapsedRealtime() { return 123L; }
}
"@
Stub 'Looper' @"
package android.os;
public class Looper {
    public static Looper getMainLooper() { return new Looper(); }
}
"@
Stub 'Handler' @"
package android.os;
public class Handler {
    public Handler(Looper looper) { }
}
"@
# Compile first against Android's complete AudioTrack API. The fake track is
# only linked for the lifecycle checks, never the Android playback worker.
Stub 'AudioTrack' @"
package android.media;
public class AudioTrack {
    public int flushes;
    public void pause() { }
    public void flush() { flushes++; }
}
"@
Stub 'HaleyReaderService' @"
package com.local.haley.agent.reader;
final class HaleyReaderService {
    static void update(android.content.Context c) { }
    static void note(android.content.Context c, String title, String words) { }
}
"@
$java = Join-Path $root 'android/app/src/main/java/com/local/haley/agent/reader'
$parentJava = Split-Path -Parent $java
javac --release 17 -cp $ClassPath -d $out (Join-Path $java 'HaleyReader.java') (Join-Path $java 'ReadAhead.java') (Join-Path $java 'HaleyReaderCommands.java') (Join-Path $java 'HaleyReaderChannel.java') (Join-Path $java 'HaleyReaderTextRequest.java') (Join-Path $parentJava 'HaleyScreenPageRead.java') (Join-Path $parentJava 'HaleyPageReadBuffer.java')
if ($LASTEXITCODE) { exit $LASTEXITCODE }
javac --release 17 -cp "$out;$ClassPath" -d $out $sources.ToArray() (Join-Path $PSScriptRoot 'CheckPrivate.java')
if ($LASTEXITCODE) { exit $LASTEXITCODE }
java -cp "$out;$ClassPath" com.local.haley.agent.reader.CheckPrivate
exit $LASTEXITCODE
