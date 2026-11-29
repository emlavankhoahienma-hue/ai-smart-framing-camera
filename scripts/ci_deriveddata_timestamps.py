"""Content-addressed mtime restoration for incremental Xcode DerivedData CI caches.

On fresh GitHub Actions runners, `actions/checkout` stamps every tracked file with
`now`, which is newer than `.o`/`.swiftmodule` files restored from DerivedData cache,
forcing Xcode to recompile every single file from scratch.

This helper hashes tracked source files after a clean build and restores the exact
saved mtime ONLY for files whose SHA-256 content is byte-for-byte identical. Any
edited or newly added file keeps its fresh `now` mtime so Xcode reliably recompiles
it and all its Swift incremental dependency graph dependents.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import sys
from pathlib import Path

MANIFEST_NAME = "source-hashes.json"


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def iter_source_files(roots: list[Path]) -> list[Path]:
    files: list[Path] = []
    for root in roots:
        if root.is_file():
            files.append(root)
        elif root.is_dir():
            for p in sorted(root.rglob("*")):
                if p.is_file():
                    files.append(p)
    return files


def cmd_restore(derived_dir: Path, roots: list[Path]) -> None:
    manifest_path = derived_dir / MANIFEST_NAME
    if not manifest_path.is_file():
        print("DerivedData cache cold (no source-hashes.json) — performing full build.")
        return

    try:
        saved: dict[str, dict[str, object]] = json.loads(
            manifest_path.read_text(encoding="utf-8")
        )
    except Exception as exc:
        print(f"Warning: unreadable DerivedData manifest ({exc}); performing full build.")
        return

    restored = 0
    modified = 0
    for path in iter_source_files(roots):
        rel = path.as_posix()
        entry = saved.get(rel)
        if not isinstance(entry, dict):
            modified += 1
            continue
        cur_sha = sha256_file(path)
        if cur_sha == entry.get("sha256") and isinstance(entry.get("mtime"), (int, float)):
            mtime = float(entry["mtime"])
            os.utime(path, (mtime, mtime))
            restored += 1
        else:
            modified += 1

    print(
        f"DerivedData incremental sync: {restored} unchanged files preserved, "
        f"{modified} modified/new files will recompile."
    )


def cmd_save(derived_dir: Path, roots: list[Path]) -> None:
    derived_dir.mkdir(parents=True, exist_ok=True)
    data: dict[str, dict[str, object]] = {}
    for path in iter_source_files(roots):
        st = path.stat()
        data[path.as_posix()] = {
            "sha256": sha256_file(path),
            "mtime": st.st_mtime,
        }
    manifest_path = derived_dir / MANIFEST_NAME
    manifest_path.write_text(json.dumps(data, sort_keys=True), encoding="utf-8")

    # Prune disposable Xcode logs & index databases so the DerivedData cache stays compact
    for disposable in ("Logs", "Index.noindex", "Build/Products"):
        target = derived_dir / disposable
        if target.exists():
            shutil.rmtree(target, ignore_errors=True)

    total_bytes = sum(
        p.stat().st_size for p in derived_dir.rglob("*") if p.is_file()
    )
    print(
        f"Saved DerivedData manifest ({len(data)} files) — "
        f"pruned cache size: {total_bytes / (1024 * 1024):.1f} MB."
    )


def main() -> None:
    if len(sys.argv) < 4 or sys.argv[1] not in ("restore", "save"):
        print("Usage: ci_deriveddata_timestamps.py <restore|save> <derived_dir> <source_root> [...]", file=sys.stderr)
        sys.exit(2)
    mode = sys.argv[1]
    derived_dir = Path(sys.argv[2])
    roots = [Path(p) for p in sys.argv[3:]]
    if mode == "restore":
        cmd_restore(derived_dir, roots)
    else:
        cmd_save(derived_dir, roots)


if __name__ == "__main__":
    main()
