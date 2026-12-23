# sync: Syncthing for `~/Desktop`

Keeps `~/Desktop` of Brian's PCs in sync with `data/documents` on the NAS. It replaces the
Nextcloud client. The clients are configured in the dotfiles (`user/app/sync/syncthing.nix`).

Traffic is direct and mutually authenticated by device ID: `192.168.1.247:22000` on the LAN,
`192-168-1-247-via-7:22000` over Tailscale. There is no public discovery and no relay.

## One-time setup

`data/documents/.stfolder` must exist on the NAS. Syncthing stops when it is missing, which keeps
an empty mount from being read as "everything was deleted". Never create it from the Pod.

## Add a PC

1. Rebuild it with the dotfiles, then run `syncthing device-id`.
2. Add the ID to `config.xml`, as a `<device>` and inside the `<folder>`, and merge.
3. Restarting is automatic: the ConfigMap name changes with its content.

If the PC already has files in `~/Desktop`, they are merged. When both sides hold a different
version of a file, the older one is kept next to it as `*.sync-conflict-*`.

## Restore a file

Replaced and deleted files stay 90 days in `data/documents/.stversions`, with the date in the name.
Copy the file back to its place.

## State

The `syncthing-state` volume holds the server's private key and the index. Without it the server
gets a new device ID (`kubectl logs -n sync deploy/syncthing -c config`), to update in the dotfiles.
The files themselves are only on the NAS and on the PCs.
