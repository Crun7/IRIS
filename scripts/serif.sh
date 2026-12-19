#!/bin/bash
# Rebuild the static CJK display subset with HarfBuzz. The app ships the result.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .local
face=.local/NotoSerifSC.ttf
if [[ ! -f $face ]]; then
  curl --fail --location --silent --show-error --max-time 60 'https://raw.githubusercontent.com/google/fonts/main/ofl/notoserifsc/NotoSerifSC%5Bwght%5D.ttf' --output "$face"
fi
echo "050080d9255a86808f2945bffac582b31ef32bc36411ce29563b4961670c66f9  $face" | shasum -a 256 -c -
python3 -B - <<'PY'
from pathlib import Path
text = ''.join(x.read_text() for root in ['App','Sources/IrisCore'] for x in Path(root).rglob('*.swift'))
text += Path('Resources/zh-Hans.lproj/Localizable.strings').read_text()
chars = ''.join(sorted(set(c for c in text if ord(c) >= 0x2000)))
Path('.local/headings.txt').write_text(chars)
PY
hb-subset "$face" --variations=wght=650 --text-file=.local/headings.txt --unicodes+=20-7E --name-IDs='*' --no-hinting -o Resources/IrisSerif.ttf
