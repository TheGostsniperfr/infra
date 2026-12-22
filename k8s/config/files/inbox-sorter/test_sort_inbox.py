import os
import struct
from pathlib import Path

import pytest

from sort_inbox import sort_inbox, undo


def jpeg_taken_at(date: str) -> bytes:
    main = struct.pack("<HHHIII", 1, 0x8769, 4, 1, 26, 0)
    exif = struct.pack("<HHHIII", 1, 0x9003, 2, 20, 44, 0)
    return b"\xff\xd8\xff\xe1\0\0Exif\0\0" + b"II*\0" + struct.pack("<I", 8) + main + exif + date.encode() + b"\0"


@pytest.fixture
def data(tmp_path: Path) -> Path:
    (tmp_path / "inbox").mkdir()
    return tmp_path


def drop(data: Path, name: str, content: bytes = b"content") -> Path:
    path = data / "inbox" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content)
    return path


def tree(data: Path) -> set[str]:
    return {str(p.relative_to(data)) for p in data.rglob("*") if p.is_file()} - {"inbox/_journal.tsv"}


@pytest.mark.parametrize(("name", "expected"), [
    ("P1000001.JPG", "photos/Unsorted/2024-07/P1000001.JPG"),
    ("IMG_20240703_101500.jpg", "phone/photos/IMG_20240703_101500.jpg"),
    ("Gala 2024/cam A/P1.JPG", "photos/Gala 2024/cam A/P1.JPG"),
    ("Gala 2024/clip.mp4", "videos/Gala 2024/clip.mp4"),
    ("invoice.pdf", "documents/From inbox/invoice.pdf"),
    ("mystery.xyz", "inbox/mystery.xyz"),
])
def test_file_goes_to_the_folder_of_its_kind(data: Path, name: str, expected: str) -> None:
    drop(data, name, jpeg_taken_at("2024:07:03 10:15:00"))

    sort_inbox(data, apply=True, settle_seconds=-5)

    assert tree(data) == {expected}


def test_simulation_moves_nothing(data: Path) -> None:
    drop(data, "invoice.pdf")

    report = sort_inbox(data, apply=False, settle_seconds=-5)

    assert tree(data) == {"inbox/invoice.pdf"} and report == ["MOVE\tinvoice.pdf\tdocuments/From inbox/invoice.pdf"]


def test_different_file_with_the_same_name_is_not_overwritten(data: Path) -> None:
    drop(data, "invoice.pdf", b"first")
    sort_inbox(data, apply=True, settle_seconds=-5)
    drop(data, "invoice.pdf", b"second")

    sort_inbox(data, apply=True, settle_seconds=-5)

    folder = data / "documents/From inbox"
    assert (folder / "invoice.pdf").read_bytes() == b"first" and (folder / "invoice (2).pdf").read_bytes() == b"second"


def test_identical_file_is_set_aside_not_deleted(data: Path) -> None:
    for _ in range(2):
        drop(data, "invoice.pdf")
        sort_inbox(data, apply=True, settle_seconds=-5)

    assert tree(data) == {"documents/From inbox/invoice.pdf", "inbox/_duplicates/invoice.pdf"}


def test_event_folder_still_being_copied_waits_as_a_whole(data: Path) -> None:
    old = drop(data, "Gala/a.jpg")
    os.utime(old, (0, 0))
    drop(data, "Gala/b.jpg")

    assert sort_inbox(data, apply=True, settle_seconds=600) == []


def test_undo_puts_a_batch_back(data: Path) -> None:
    drop(data, "Gala/a.jpg")
    sort_inbox(data, apply=True, settle_seconds=-5)
    batch = (data / "inbox/_journal.tsv").read_text().splitlines()[1].split("\t")[1]

    undo(data, batch)

    assert tree(data) == {"inbox/Gala/a.jpg"}
