# Inbox sorter

Drop anything in `data/inbox`. Every 15 minutes, files untouched for 10 minutes are sorted.

| Dropped in the inbox | Goes to |
|---|---|
| `Gala 2024/…` (a folder is an event) | photos to `photos/Gala 2024/…`, videos to `videos/Gala 2024/…` |
| Loose phone photo or video (`IMG_…`, `VID_…`, `PXL_…`) | `phone/photos`, `phone/videos` |
| Loose photo or video | `photos/Unsorted/<year-month taken>`, `videos/Unsorted/…` |
| Documents, archives, installers | `documents/From inbox`, `archives/From inbox`, `software/From inbox` |
| Unknown type | stays in the inbox |

The date comes from the EXIF data, then from the phone file name. Files are renamed on the share,
never modified, overwritten or deleted. An identical file goes to `inbox/_duplicates`.

## Modes
`SORTER_MODE` in `cronjob.yaml`: `simulate` only writes `inbox/_plan.tsv`, `apply` moves the files.

## Trace and undo
Every move is a line of `inbox/_journal.tsv`: time, batch, from, to, date taken, SHA-256.
To put a batch back, from a computer that mounts the share:

```sh
DATA_DIR=/media/raid5_proxmox/data python3 sort_inbox.py undo <batch>
```

## Tests
```sh
nix shell --impure --expr 'with import <nixpkgs> {}; python3.withPackages (p: [p.pytest])' -c pytest
```
