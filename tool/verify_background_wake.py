"""Source contracts complement host Java tests; these do not prove Android/OEM behavior."""
from pathlib import Path
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
java = root / 'android/app/src/main/java/com/local/haley/agent'
service = (java / 'HaleyBackgroundWakeService.java').read_text()
bridge = (java / 'HaleyVisibleVoice.java').read_text()
assistant = (java / 'HaleyAssistantService.java').read_text()
manifest = ET.parse(root / 'android/app/src/main/AndroidManifest.xml')
ns = '{http://schemas.android.com/apk/res/android}'
entry = next(x for x in manifest.findall('application/service')
             if x.get(ns+'name') == 'com.local.haley.agent.HaleyBackgroundWakeService')
assert entry.get(ns+'exported') == 'false'
assert entry.get(ns+'foregroundServiceType') == 'microphone'
assert entry.get(ns+'stopWithTask') == 'true'
assert 'START_STICKY' not in service and 'START_REDELIVER_INTENT' not in service
assert 'BOOT_COMPLETED' not in service
assert 'setOngoing(true)' in service and 'setDeleteIntent(stop)' in service
assert '"Stop", stop' in service and 'FLAG_IMMUTABLE' in service
assert 'String token = pending;' in service and 'token.equals(requested)' in service
assert 'activity.hasWindowFocus()' in service
assert 'ACTION_SCREEN_OFF' in service and 'READ_NON_BLOCKING' in service
assert service.count('new AudioRecord(') == 1
assert service.index('record.release()') < service.index('HaleyAssistantService.showWakeSession(this)')
assert service.index('HaleyMicLease.release(token);', service.index('record.release()')) < service.index('main.post(() ->')
assert 'if (heard && allowed(this, stopped))' in service
assert 'if (!allowed(this, stopped)) throw' in service[service.index('private Detector prepareDetector'):]
assert 'startActivity(' not in service and 'startActivity(' not in assistant
assert 'showSession(args, 0)' in assistant and 'SHOW_WITH_SCREENSHOT' in assistant
assert 'HaleyMicLease.acquire(trial)' in bridge and 'finally { HaleyMicLease.release(trial); }' in bridge
assert 'HaleyMicLease.release(lease);' in bridge
for forbidden in ('FileOutputStream', 'AudioTrack', 'HttpURLConnection', 'Socket(', 'WakeLock', 'AlarmManager'):
    assert forbidden not in service, forbidden
print('PASS: manifest, visible startup token, Stop/dismissal, screen-off, single recorder, release-before-handoff, no restart/storage/network source contracts')
