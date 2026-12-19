#!/usr/bin/env python3
"""Generate opt-in DAT Wi-Fi settings without touching the Bluetooth build."""
import plistlib
from pathlib import Path
directory = Path(__file__).resolve().parents[1] / 'Config'
info = plistlib.loads((directory/'Info.plist').read_bytes())
info.pop('UISupportedExternalAccessoryProtocols', None)
info["UIBackgroundModes"] = [mode for mode in info["UIBackgroundModes"] if mode != "external-accessory"]
assert info["NSLocalNetworkUsageDescription"] and info["NSBonjourServices"]
entitlements = {
  "com.apple.developer.networking.HotspotConfiguration":True,
  "com.apple.developer.networking.wifi-info":True,
  "com.apple.developer.wifi-aware":['Subscribe']
}
info['NSAccessorySetupKitSupports'] = ['WiFi']
info['WiFiAwareServices'] = {'_meta-datax._tcp':{'Subscribable':{}}}
for name, value in [('WiFi.plist',info),('WiFi.entitlements',entitlements)]:
    path = directory/name
    path.write_bytes(plistlib.dumps(value))
    assert plistlib.loads(path.read_bytes()) == value
