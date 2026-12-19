#!/usr/bin/env python3
"""Exercise the production decoder with pre-staged public samples, offline."""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
LOCAL = ROOT / ".local"
PACKAGES = LOCAL / "Packages"
WORK = LOCAL / "RecognitionSmoke"

def main():
    if len(sys.argv) != 2:
        raise SystemExit("Use check_recognition.py <directory with packs, mandarin.raw and english.raw>")
    samples = Path(sys.argv[1]).resolve(strict=True)
    if not samples.is_dir() or not (samples/"ggml-silero-v6.2.0.bin").is_file():
        raise SystemExit("No local speech detector found.")
    fluid = PACKAGES/"checkouts"/"FluidAudio"
    whisper = PACKAGES/"artifacts"/"iriswhisper"/"whisper"/"whisper.xcframework"
    if not fluid.is_dir() or not whisper.is_dir():
        raise SystemExit("Build Iris with scripts/check.sh sim to resolve the pinned dependencies first.")
    revision = subprocess.check_output(["git","-C",str(fluid),"rev-parse","HEAD"],text=True).strip()
    if revision != "a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb":
        raise SystemExit("Unexpected FluidAudio revision.")
    def link(relative,source):
        target = WORK/relative
        target.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
        if target.is_symlink() and target.resolve() == source.resolve():
            return
        target.symlink_to(source.resolve(strict=True))
    link("whisper.xcframework",whisper)
    link("Sources/IrisSpeech/IrisSpeech.swift",ROOT/"Vendor/IrisSpeech/Sources/IrisSpeech/IrisSpeech.swift")
    for item in ["App/Audio/WhisperEngine.swift","App/Audio/LocalSpeechInput.swift",
                 "App/Audio/RecognitionFiles.swift","Sources/IrisCore/Recognition.swift",
                 "Sources/IrisCore/CoreMLAssets.swift","Sources/IrisCore/InterfaceLanguage.swift",
                 "scripts/RecognitionCheck.swift"]:
        link("Sources/Check/"+Path(item).name,ROOT/item)
    (WORK/"Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name:"RecognitionSmoke", platforms:[.macOS(.v15)],
    dependencies:[.package(path:"../Packages/checkouts/FluidAudio",traits:[])],
    targets:[
        .target(name:"IrisSpeech",dependencies:[.product(name:"FluidAudio",package:"FluidAudio")]),
        .binaryTarget(name:"whisper",path:"whisper.xcframework"),
        .executableTarget(name:"Check",dependencies:["whisper","IrisSpeech"],
                          swiftSettings:[.swiftLanguageMode(.v5)])
    ]
)
""")
    subprocess.run(["swift","run","--package-path",str(WORK),"--disable-automatic-resolution",
                    "-j","4","Check",str(samples)],check=True)

if __name__ == "__main__":
    main()
