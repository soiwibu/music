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
# the signed app in the repo (signed elsewhere with the app's key) must install
if [ -f android/release/MayHat.apk ]; then
  adb uninstall $PKG
  if adb install android/release/MayHat.apk; then echo "PASS signed release installs" | tee -a "$OUT/report.txt"; else echo "FAIL signed release installs" | tee -a "$OUT/report.txt"; R=1; fi
fi
exit $R
