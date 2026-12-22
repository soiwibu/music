#!/bin/bash
# Runs inside the emulator job: fake Drive + app copy on port 8080, debug APK, then the checks in e2e.mjs.
set -x
OUT=$PWD/ci-out; mkdir -p "$OUT"
PKG=io.github.soiwibu.mayhat
python3 android/ci/mock_drive.py 8080 > "$OUT/mock.log" 2>&1 &
# Let the emulator finish starting up: right after boot Android's media panel restarts and may send "stop" to whatever
# just started playing (seen in CI as a song that pauses itself at once)
for i in $(seq 1 60); do adb shell dumpsys activity users 2>/dev/null | grep -q RUNNING_UNLOCKED && break; sleep 2; done
sleep 25
adb install -r -g android/app/build/outputs/apk/debug/app-debug.apk
adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS || true
adb shell dumpsys deviceidle whitelist +$PKG
# Android's one-time "Viewing full screen" notice (the user taps Got it once) would take the first Back press
adb shell settings put secure immersive_mode_confirmations confirmed
adb reverse tcp:8080 tcp:8080
adb logcat -c
(adb logcat -v time > "$OUT/logcat.txt" 2>&1 &)
node android/ci/e2e.mjs "$OUT"; R=$?
adb shell dumpsys media_session > "$OUT/media_session.txt"
adb shell dumpsys notification --noredact > "$OUT/notification.txt"
# the signed app in the repo (signed elsewhere with the app's key): it must install over the one people have now, keep
# its data, open and stay open (the only check of the shrunk release build)
if [ -f android/release/MayHat.apk ]; then
  say(){ echo "$1 $2" | tee -a "$OUT/report.txt"; [ "$1" = PASS ] || R=1; }
  timeout 60 adb reconnect offline; timeout 120 adb wait-for-device
  adb uninstall $PKG
  URL=$(curl -sfL https://github.com/soiwibu/music/releases/download/android-latest/latest.json | jq -r .url)
  curl -sfL -o /tmp/now.apk "$URL" && adb install -g /tmp/now.apk && adb shell am start -W -n $PKG/.MainActivity && sleep 15
  adb install -r -g android/release/MayHat.apk && say PASS "signed release installs over the released one" || say FAIL "signed release installs over the released one"
  adb logcat -c
  adb shell am start -W -n $PKG/.MainActivity; sleep 20
  adb exec-out screencap -p > "$OUT/99-signed-release.png"
  adb logcat -d > "$OUT/logcat-release.txt"
  adb shell dumpsys activity activities | grep topResumedActivity | grep -q $PKG && ! grep -q 'FATAL EXCEPTION' "$OUT/logcat-release.txt" \
    && say PASS "signed release opens and stays open" || say FAIL "signed release opens and stays open"
fi
exit $R
