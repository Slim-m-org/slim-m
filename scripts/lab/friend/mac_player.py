#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Plays one file with Apple's AVPlayer in the way the app's sound plugin does: a file without an ending, and its kind told beside it. Tells what the player says of it.

    mac_player.py FILE KIND
"""
import json
import shutil
import sys
import tempfile
from pathlib import Path

import objc
from Foundation import NSURL, NSDate, NSRunLoop

bundle = objc.loadBundle("AVFoundation", globals(), "/System/Library/Frameworks/AVFoundation.framework")
objc.loadBundleVariables(bundle, globals(), [("AVURLAssetOverrideMIMETypeKey", b"@")])  # The key's value is Apple's to choose.
wait = lambda seconds: NSRunLoop.currentRunLoop().runUntilDate_(NSDate.dateWithTimeIntervalSinceNow_(seconds))

with tempfile.TemporaryDirectory() as folder:
    file = Path(folder) / "clip"
    shutil.copy(sys.argv[1], file)
    asset = objc.lookUpClass("AVURLAsset").URLAssetWithURL_options_(NSURL.fileURLWithPath_(str(file)), {AVURLAssetOverrideMIMETypeKey: sys.argv[2]})
    named = Path(folder) / f"named{Path(sys.argv[1]).suffix}"
    shutil.copy(sys.argv[1], named)
    # The iPhone app reads a clip this way during a call, which is a second decoder with its own list of kinds.
    read = objc.lookUpClass("AVAudioFile").alloc().initForReading_error_(NSURL.fileURLWithPath_(str(named)), None)
    read = read[0] if isinstance(read, tuple) else read
    item = objc.lookUpClass("AVPlayerItem").playerItemWithAsset_(asset)
    player = objc.lookUpClass("AVPlayer").playerWithPlayerItem_(item)
    player.play()
    for _ in range(50):
        wait(0.1)
        if item.status() == 2:
            break
    print(json.dumps({"playable": bool(asset.isPlayable()), "status": {0: "unknown", 1: "ready", 2: "failed"}[item.status()], "error": item.error() and str(item.error())[:300], "AVAudioFile reads it": read is not None}))
