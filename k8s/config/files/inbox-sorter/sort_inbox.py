"""Sort data/inbox into the NAS folders. See README.md next to this file."""

import csv
import datetime as dt
import hashlib
import os
import re
import struct
import sys
import time
from pathlib import Path

PHOTO = {"jpg", "jpeg", "png", "heic", "heif", "webp", "tif", "tiff", "rw2", "dng", "cr2", "cr3", "nef", "arw", "raf"}
VIDEO = {"mp4", "mov", "mkv", "avi", "m4v", "mts", "m2ts", "webm"}
DOCUMENT = {"pdf", "doc", "docx", "odt", "xls", "xlsx", "ods", "ppt", "pptx", "odp", "txt", "md", "csv", "epub"}
ARCHIVE = {"zip", "7z", "rar", "tar", "gz", "tgz", "xz", "zst"}
SOFTWARE = {"iso", "exe", "msi", "appimage", "deb", "rpm", "dmg", "apk"}
PHONE_NAME = re.compile(r"^(IMG|VID|PXL|MVIMG)_(20\d{2})(\d{2})(\d{2})_\d{6}")
RESERVED = ("_", ".")
JOURNAL_FIELDS = ["time", "batch", "from", "to", "taken", "sha256"]


def exif_date(path: Path) -> dt.datetime | None:
    """DateTimeOriginal of a JPEG or TIFF-based RAW file."""
    with path.open("rb") as f:
        head = f.read(1 << 20)
    if head[:2] == b"\xff\xd8":
        start = head.find(b"Exif\0\0")
        if start < 0:
            return None
        head = head[start + 6:]
    order = {b"II": "<", b"MM": ">"}.get(head[:2])
    if order is None:
        return None

    def entries(offset: int):
        count = struct.unpack_from(order + "H", head, offset)[0]
        for i in range(count):
            yield struct.unpack_from(order + "HHII", head, offset + 2 + 12 * i)

    try:
        main = {tag: value for tag, _, _, value in entries(struct.unpack_from(order + "I", head, 4)[0])}
        exif = {tag: value for tag, _, _, value in entries(main[0x8769])}
        offset = exif[0x9003]
        return dt.datetime.strptime(head[offset:offset + 19].decode("ascii"), "%Y:%m:%d %H:%M:%S")
    except (KeyError, struct.error, ValueError):
        return None


def quicktime_date(path: Path) -> dt.datetime | None:
    """Creation time of an MP4 or MOV file, from its moov/mvhd box."""
    size = path.stat().st_size
    with path.open("rb") as f:
        position = 0
        while position + 8 <= size:
            f.seek(position)
            length, kind = struct.unpack(">I4s", f.read(8))
            header = 8
            if length == 1:
                length, header = struct.unpack(">Q", f.read(8))[0], 16
            if kind == b"moov":
                box = f.read(128)
                at = box.find(b"mvhd")
                if at < 0:
                    return None
                wide = box[at + 4] == 1
                seconds = struct.unpack_from(">Q" if wide else ">I", box, at + 8)[0]
                taken = dt.datetime(1904, 1, 1) + dt.timedelta(seconds=seconds)
                return taken if taken.year >= 2000 else None
            if length < header:
                return None
            position += length
    return None


def taken_date(path: Path, extension: str) -> dt.datetime | None:
    try:
        found = quicktime_date(path) if extension in {"mp4", "mov", "m4v"} else exif_date(path)
    except (OSError, struct.error, OverflowError):
        found = None
    if found:
        return found
    name = PHONE_NAME.match(path.name)
    if name:
        try:
            return dt.datetime(int(name[2]), int(name[3]), int(name[4]))
        except ValueError:
            return None
    return None


def destination(relative: Path, taken: dt.datetime | None) -> Path | None:
    """Where a file of the inbox goes, relative to data/. None: leave it, a human decides."""
    extension = relative.suffix.lower().lstrip(".")
    if extension == "xmp":
        extension = Path(relative.stem).suffix.lower().lstrip(".")
    month = taken.strftime("%Y-%m") if taken else "undated"
    is_event = len(relative.parts) > 1
    if extension in PHOTO | VIDEO:
        folder = "photos" if extension in PHOTO else "videos"
        if is_event:
            return Path(folder) / relative
        if PHONE_NAME.match(relative.name):
            return Path("phone") / folder / relative.name
        return Path(folder) / "Unsorted" / month / relative.name
    for extensions, folder in ((DOCUMENT, "documents"), (ARCHIVE, "archives"), (SOFTWARE, "software")):
        if extension in extensions:
            return Path(folder) / "From inbox" / relative
    return None


def sha256(path: Path) -> str:
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def free_path(target: Path, digest: str) -> Path | None:
    """A path that overwrites nothing. None: the same file is already there."""
    candidate, n = target, 1
    while candidate.exists():
        if candidate.stat().st_size > 0 and sha256(candidate) == digest:
            return None
        n += 1
        candidate = target.with_name(f"{target.stem} ({n}){target.suffix}")
    return candidate


def waiting_files(inbox: Path, settle_seconds: int) -> list[Path]:
    limit = time.time() - settle_seconds
    files = [p for p in sorted(inbox.rglob("*")) if p.is_file() and not p.is_symlink()
             and not any(part.startswith(RESERVED) for part in p.relative_to(inbox).parts)]
    # A folder still being copied waits as a whole, so an event is never split over two runs.
    busy = {p.relative_to(inbox).parts[0] for p in files if max(p.stat().st_mtime, p.stat().st_ctime) > limit}
    return [p for p in files if p.relative_to(inbox).parts[0] not in busy]


def append_journal(inbox: Path, row: dict) -> None:
    journal = inbox / "_journal.tsv"
    is_new = not journal.exists()
    with journal.open("a", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, JOURNAL_FIELDS, delimiter="\t")
        if is_new:
            writer.writeheader()
        writer.writerow(row)


def sort_inbox(data: Path, apply: bool, settle_seconds: int) -> list[str]:
    inbox, batch, report = data / "inbox", dt.datetime.now().strftime("%Y%m%d-%H%M%S"), []
    for source in waiting_files(inbox, settle_seconds):
        relative = source.relative_to(inbox)
        taken = taken_date(source, source.suffix.lower().lstrip("."))
        wanted = destination(relative, taken)
        if wanted is None:
            report.append(f"KEEP\t{relative}\tunknown type, left in the inbox")
            continue
        digest = sha256(source)
        target = free_path(data / wanted, digest)
        if target is None:
            report.append(f"DUPLICATE\t{relative}\talready in {wanted}")
            target = free_path(inbox / "_duplicates" / relative, "")
        else:
            report.append(f"MOVE\t{relative}\t{target.relative_to(data)}")
        if not apply:
            continue
        # Journal first: a crash leaves a line without a move, never a move without a line.
        append_journal(inbox, {
            "time": dt.datetime.now().isoformat(timespec="seconds"), "batch": batch, "from": f"inbox/{relative}",
            "to": target.relative_to(data), "taken": taken or "", "sha256": digest,
        })
        target.parent.mkdir(parents=True, exist_ok=True)
        os.rename(source, target)
    if apply:
        for folder in sorted((p for p in inbox.rglob("*") if p.is_dir()), reverse=True):
            if not folder.relative_to(inbox).parts[0].startswith(RESERVED) and not any(folder.iterdir()):
                folder.rmdir()
    return report


def undo(data: Path, batch: str) -> list[str]:
    report = []
    with (data / "inbox" / "_journal.tsv").open(encoding="utf-8", newline="") as f:
        rows = [row for row in csv.DictReader(f, delimiter="\t") if row["batch"] == batch]
    for row in reversed(rows):
        moved, original = data / row["to"], data / row["from"]
        if not moved.exists() or original.exists():
            report.append(f"SKIP\t{row['to']}")
            continue
        original.parent.mkdir(parents=True, exist_ok=True)
        os.rename(moved, original)
        report.append(f"BACK\t{row['from']}")
    return report


def main() -> None:
    data = Path(os.environ.get("DATA_DIR", "/data"))
    if len(sys.argv) == 3 and sys.argv[1] == "undo":
        print("\n".join(undo(data, sys.argv[2])))
        return
    apply = os.environ.get("SORTER_MODE", "simulate") == "apply"
    report = sort_inbox(data, apply, int(os.environ.get("SETTLE_SECONDS", "600")))
    print("\n".join(report) or "nothing to sort")
    if not apply:
        plan = data / "inbox" / "_plan.tsv"
        if report:
            plan.write_text("\n".join(report) + "\n", encoding="utf-8")
        else:
            plan.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
