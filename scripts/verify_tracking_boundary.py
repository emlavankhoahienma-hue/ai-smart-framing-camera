"""Fail if the target/capture implementation differs from the reviewed baseline."""
import hashlib
import json
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
for name in ('TrackingBoundary.json', 'PhotographicDetectionBoundary.json'):
    manifest = json.loads((root / 'tests' / name).read_text(encoding='utf-8'))
    for entry in manifest['protected']:
        text = (root / entry['path']).read_text(encoding='utf-8').replace('\r\n', '\n')
        if entry.get('start'):
            start_marker = entry['start']
            start_count = text.count(start_marker)
            if start_count != 1:
                sys.exit(f"Protected start marker count={start_count} (expected 1): {entry['path']} {start_marker}")
            start_idx = text.index(start_marker)
            end_marker = entry.get('end')
            if end_marker:
                end_idx = text.find(end_marker, start_idx + len(start_marker))
                if end_idx == -1:
                    sys.exit(f"Protected end marker not found after start: {entry['path']} {end_marker}")
                text = text[start_idx:end_idx]
            else:
                text = text[start_idx:]
        actual = hashlib.sha256(text.encode('utf-8')).hexdigest()
        if actual != entry['sha256']:
            sys.exit(f"Protected code changed: {entry['path']} {entry.get('start', '')}")
    print(f"PASS: {len(manifest['protected'])} boundaries in {name} unchanged from {manifest['base']}")
