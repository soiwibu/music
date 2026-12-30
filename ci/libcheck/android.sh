#!/bin/bash
for i in $(seq 1 60); do adb shell dumpsys activity users | grep -q RUNNING_UNLOCKED && break; sleep 2; done
sleep 15
adb install -r -g ../app/android/app/build/outputs/apk/debug/app-debug.apk
# 2h needs Google's own sign-in screen, which the app opens natively: not on an emulator without an account
MODE=android PART=1,2a,2b,2c,2d,2e,2f,2g,2i,4,3 V147=v147.html OLD=old.html NEW=new.html OUT=out node ci/libcheck/libcheck.mjs
