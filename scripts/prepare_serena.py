#!/usr/bin/env python3
"""Prepare only the verified 02 voice locally. No network and no personal recordings."""
from pathlib import Path
import json, hashlib, struct, sys, shutil

ROOT=Path(__file__).resolve().parents[1]
LAB=ROOT/'.local/voice-lab'
MODEL=LAB/'Serena'
# mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-8bit @41d3337e8b7f2843a75841595fc14e4b9a7a4b96
EXPECTED={
 'config.json':'43f29f9ab55cf387bd2ce1d07e9d95a5ca8974fa2fda4e2b45c13ae64aad3bfa',
 'merges.txt':'599bab54075088774b1733fde865d5bd747cbcc7a547c5bc12610e874e26f5e3',
 'vocab.json':'ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910',
 'model.safetensors':'b696f4bf45f54497b6de758981e76f1410bd68af05a657477dee466b0202df1a',
 'speech_tokenizer/model.safetensors':'836b7b357f5ea43e889936a3709af68dfe3751881acefe4ecf0dbd30ba571258'
}
def digest(file):
 h=hashlib.sha256()
 with file.open('rb') as f:
  for chunk in iter(lambda:f.read(4<<20),b''):h.update(chunk)
 return h.hexdigest()
def table(source):
 vocab=json.loads((source/'vocab.json').read_bytes())
 mapped=list(range(33,127))+list(range(161,173))+list(range(174,256))
 escape={n:256+i for i,n in enumerate(x for x in range(256) if x not in mapped)}
 single=[vocab[chr(escape.get(n,n))] for n in range(256)]
 rows=(source/'merges.txt').read_text().splitlines()
 data=bytearray(struct.pack('<I256I',len(rows),*single))
 for line in rows:
  a,b=line.split(' ')
  data.extend(struct.pack('<III',vocab[a],vocab[b],vocab[a+b]))
 return data
def aligned(path,target,decoder=False):
 with path.open('rb') as file:
  oldsize=struct.unpack('<Q',file.read(8))[0]
  header=file.read(oldsize)
  size=path.stat().st_size-file.tell()
  if decoder:
   entries={k:v for k,v in json.loads(header).items() if k.startswith('decoder.')}
   spans=sorted(v['data_offsets'] for v in entries.values())
   if len(spans)!=271 or spans[0][0]!=0 or any(a[1]!=b[0] for a,b in zip(spans,spans[1:])):
    raise SystemExit('Unexpected speech tokenizer layout')
   size=spans[-1][1]
   header=json.dumps(entries,sort_keys=True,separators=(',',':')).encode()
  pad=(-(len(header)+8))%16384
  tmp=target.with_suffix('.partial')
  with tmp.open('wb') as out:
   out.write(struct.pack('<Q',len(header)+pad))
   out.write(header+b' '*pad)
   while size:
    chunk=file.read(min(size,8<<20))
    if not chunk:raise SystemExit('Truncated tensor data')
    out.write(chunk)
    size-=len(chunk)
  tmp.replace(target)
def prepare(source):
 for name,expected in EXPECTED.items():
  if digest(source/name)!=expected:raise SystemExit('Unexpected model asset '+name)
 (MODEL/'speech_tokenizer').mkdir(exist_ok=True,parents=True)
 shutil.copyfile(source/'config.json',MODEL/'config.json')
 (MODEL/'vocab.bin').write_bytes(table(source))
 aligned(source/'model.safetensors',MODEL/'model.safetensors')
 aligned(source/'speech_tokenizer/model.safetensors',MODEL/'speech_tokenizer/model.safetensors',True)
 for f in sorted(MODEL.rglob('*')):
  if f.is_file(): print(f.relative_to(MODEL),f.stat().st_size,digest(f))
if __name__=='__main__':prepare(Path(sys.argv[1]) if len(sys.argv)>1 else LAB/'q17')
