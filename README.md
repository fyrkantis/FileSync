# filesync: one folder, copied to many CC: Tweaked computers over rednet

Made for advertisement boards: all ads live in a (nested) folder on one central computer, and
every ad computer out on location keeps an exact copy of it, updated within seconds of a change.
Works with any files, though. Written for CC: Tweaked 1.118.

```
syncserver.lua     the central computer: serves the folder, takes uploads, tells the
                   clients when something changed
syncclient.lua     each ad computer: keeps its folder an exact copy of the server's
                   (optionally runs the ad player at the same time)
syncupload.lua     any computer: add, remove, move, list and download files on the server

lib/net.lua        the rednet protocol (message list at the top), finding the server
lib/tree.lua       a folder as a manifest (sizes + CRC-32), safe paths, atomic writes
lib/hash.lua       CRC-32, SHA-256, HMAC-SHA256
lib/cli.lua        shell helpers: options, completion, start-up files, logging

build.py           bundles each program + the modules it uses into dist/ (release files)
tools/luamin.py    Lua minifier used by build.py --minify
tests/             runs all three programs on simulated computers (plain Lua 5.2)
```

## Install
Download `syncserver.lua`, `syncclient.lua` and `syncupload.lua` from the latest release: each
is a single file with the libraries bundled in (the minified ones are about half the size).
Drag them onto the computers while they run `import`. Alternatively keep the source layout
(the programs next to a `lib/` folder).

Every computer needs a modem: wireless (limited range), ender (any distance, any dimension) or
wired. All modems on the computer are used.

To make the bundles yourself, run `python3 build.py`; they are written to `dist/` (which is
not committed). `python3 build.py --minify` also writes minified bundles to `dist/min/`
(comments and whitespace removed, local variables renamed; globals, table fields and strings
are untouched, so they behave exactly like the normal bundles). Use the normal bundles when you
want readable error messages. Modules are found automatically (every `"lib.…"` string that
names a file in `lib/`), so new modules need no build changes.

## Quick start
On the central computer (pick your own secret):
```
set filesync.key mysecret
syncserver setup ads
reboot
```
On each ad computer, with [adview](https://github.com/fyrkantis/adpaint) showing the ads on
every monitor around it:
```
syncclient setup ads --run "adview ads -a -n"
reboot
```
On the computer you make ads on (it can also be the server itself):
```
set filesync.key mysecret
syncupload put summer.adi
syncupload put christmas-pack
syncupload ls
syncupload status
```

## Server (syncserver)
```
syncserver <folder> [-n <name>] [-i <seconds>] [-q]
syncserver setup <folder> [options]
syncserver help
```
* Serves the folder under a **name** (`-n`, default: setting `filesync.name`, else `main`),
  so several independent servers (e.g. one per city) can share the airwaves.
* When it starts it tells every client to sync. After every change (uploads, or files edited
  directly on the server computer, which it looks for every `-i` seconds, default 5) it waits a
  second, so a batch of uploads leads to one update, then tells every client again.
* Uploads need the **key** in setting `filesync.key` (`set filesync.key <secret>`). The key is
  never sent over the air: each change is signed (HMAC-SHA256) with a one-time number from the
  server, so a recorded upload can't be replayed either. Without a key anyone with a modem can
  change the files (it says so at start-up).
* Logs to the screen and `/filesync-server.log` (`-q`: only the log).
* `setup` writes `/startup/syncserver.lua`, which starts it with the same arguments at every
  boot.

## Client (syncclient)
```
syncclient <folder> [-s <name|id>] [-r <command>] [-i <seconds>] [-q]
syncclient setup <folder> [options]
syncclient help
```
* Makes the folder an **exact copy** of the server's folder: new and changed files are
  downloaded, and files and folders the server doesn't have are **deleted**. Because of that it
  refuses `/`, `rom` and `startup`; give it a folder of its own.
* Syncs at start-up, whenever the server says something changed (also when the server starts
  after the client), and every `-i` seconds (default 60, `0` = never) in case it missed a notice,
  e.g. because it was out of range or its chunk wasn't loaded. When the server can't be reached
  it tries again every 10 seconds.
* Only files that differ (size or CRC-32) are downloaded, and each is checked after the
  transfer. Files are written to a temporary file first and then moved into place, so a player
  reading the folder never sees half a file.
* **Server**: `-s` takes a server name or computer ID (default: setting `filesync.server`, else
  the only server there is). With an ID the client only ever listens to that computer.
* **`-r` / `--run <command>`** runs a program at the same time, typically the ad player
  (`--run "adview ads -a -n"`); messages then only go to `/filesync-client.log`. adview re-reads
  its folder after every ad, so new ads appear without restarting anything. (On advanced
  computers `bg syncclient ads` works too.)
* After each sync the client reports to the server, so `syncupload status` can show which
  computers are up to date.

## Uploader (syncupload)
```
syncupload ls [path]                 list the server's files (a tree with sizes)
syncupload put <file|folder> [path]  upload (default: same name, at the top)
           -m, --mirror              also delete what's in the server's folder but
                                     not in the local one
syncupload get <path> [to]           download a file or folder
syncupload rm <path> ...             delete files/folders (/ = everything, asks first)
syncupload mv <path> <to>            move or rename (into <to> if it is a folder)
syncupload mkdir <path> ...          make folders
syncupload status                    the server and every client: up to date or not
syncupload setup                     filename completion at every boot
syncupload help
Options: -s, --server <name|id>      which server (as for syncclient)
         -y, --yes                   don't ask before overwriting / deleting everything
```
* Paths on the server are relative to its folder (`summer/1.adi`, `/` is the folder itself).
  They can't leave it (`..` is refused by the server too).
* `put` of a file into an existing server folder keeps its name (`put a.adi summer` or
  `put a.adi summer/`). `put` of a folder only sends files that are new or different, so
  uploading a whole edited folder again is cheap; with `--mirror` the server's copy of that folder
  ends up exactly like the local one: `syncupload put ads / --mirror` replaces everything.
* If the server needs a key and setting `filesync.key` isn't set, you're asked for it (typed
  hidden).
* Tab completion for commands, options and local files (`syncupload setup` makes it survive
  reboots). syncserver and syncclient complete their arguments too.

## How it works
Messages are tables sent with rednet protocol `filesync` (see the list at the top of
`lib/net.lua`). The server registers with `rednet.host`, so clients and uploaders find it with
`rednet.lookup`. A **manifest** lists every file and folder with its size and CRC-32; its own
CRC is the folder's **digest**, so a client can tell in one comparison whether it is up to date.

Security: the key protects writing to the server. Reading is open: anyone with a modem can ask
the server for its files (they are ads, after all), and rednet itself has no sender
authentication, so pin clients to the server's computer ID (`-s <id>`) where that matters.

## Tests
`lua5.2 tests/run.lua` (add `-v` to see every computer's output) runs a server, clients and
uploaders on simulated computers (`tests/ccsim.lua`: in-memory files, rednet, timers) and checks
start-up in either order, uploads, mirroring, wrong keys, paths outside the folder, edits made on
the server, a client that was out of range, and a server restart. `SIM_DIST=dist` or
`SIM_DIST=dist/min` runs the same tests on the built bundles.
