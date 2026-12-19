#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
source="$(grep -E '^[[:space:]]+/.+\.xcresult$' ".local/$1.log" | tail -1 | awk '{$1=$1;print}')"
output=".local/screens-$2"
mkdir -p "$output"
xcrun xcresulttool export attachments --path "$source" --output-path "$output" >/dev/null
python3 - "$output" <<'PY'
import json,sys,subprocess
from pathlib import Path
p=Path(sys.argv[1])
for test in json.loads((p/'manifest.json').read_text()):
 for a in test['attachments']:
  n=a['suggestedHumanReadableName'].split('_')[0]
  if n.isalnum() and not n.lower().startswith('screenshot'):
   f=p/a['exportedFileName']
   print(n)
   subprocess.run(['sips','-Z','875','-s','format','png',str(f),'--out',str(p/(n+'.png'))],stdout=subprocess.DEVNULL)
PY
