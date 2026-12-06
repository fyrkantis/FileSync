# filesync: one folder, copied to many CC: Tweaked computers over rednet

[![Tests](https://github.com/fyrkantis/FileSync/actions/workflows/test.yml/badge.svg)](https://github.com/fyrkantis/FileSync/actions/workflows/test.yml)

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
lib/tree.lua       a folder as a manifest (sizes + modification times), safe paths,
                   atomic writes
lib/auth.lua       upload keys: admin key, user keys per folder, signing requests
lib/hash.lua       SHA-256, HMAC-SHA256 (only used by lib/auth.lua)
lib/cli.lua        shell helpers: options, completion, start-up files, logging
lib/features.lua   flags for optional parts, replaced by builds that leave them out

build.py           bundles each program + the modules it uses into dist/ (release files)
tools/luamin.py    Lua minifier used by build.py --minify
tests/             runs all the programs on simulated computers (plain Lua 5.2)
.github/workflows/ runs the tests on every push
```

## Install
Download `syncserver.lua`, `syncclient.lua` and `syncupload.lua` from the latest release: each
is a single file with the libraries bundled in (the minified ones are about half the size).
Drag them onto the computers while they run `import`. Alternatively keep the source layout
(the programs next to a `lib/` folder). Every push also builds them: open the run under
Actions and download the `filesync` artifact.

`syncserver-lite.lua` and `syncupload-lite.lua` leave out keys and SHA-256 hashing: anyone with
a modem can change the files. They are otherwise the same code. A lite uploader can't change
files on a server that has keys. The client has no keys or hashing in it either way, so there is
no lite client.

Every computer needs a modem: wireless (limited range), ender (any distance, any dimension) or
wired. All modems on the computer are used.

To make the bundles yourself, run `python3 build.py`; they are written to `dist/` (which is
not committed). `python3 build.py --minify` also writes minified bundles to `dist/min/`
(comments and whitespace removed, local variables renamed; globals, table fields and strings
are untouched, so they behave exactly like the normal bundles). Use the normal bundles when you
want readable error messages. Modules are found automatically (every `"lib.…"` string that
names a file in `lib/`), so new modules need no build changes.

The builds are listed in `TARGETS` in build.py. A target can leave optional parts out:
`exclude` names modules that are not bundled (each gets a stub that fails with a clear message
if anything still loads it), and `features` sets the flags in `lib/features.lua` that the code
checks before using those parts. That's how the -lite builds are made from the same sources.

## Quick start
On the central computer (pick your own admin secret):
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
Give an advertiser their own folder and a key that can only change that folder:
```
syncupload key add acme shops/acme -o disk/acme.key
```
and on their computer (with the floppy disk in a drive):
```
syncupload login disk/acme.key
syncupload put acme-ad.adi shops/acme/
```

## Server (syncserver)
```
syncserver <folder> [-n <name>] [-q]
syncserver setup <folder> [options]
syncserver help
```
* Serves the folder under a **name** (`-n`, default: setting `filesync.name`, else `main`),
  so several independent servers (e.g. one per city) can share the airwaves.
* When it starts it tells every client to sync. After every change made through syncupload it
  waits a second, so a batch of uploads leads to one update, then tells every client again.
* It doesn't watch its folder. Files edited directly on the server computer are noticed the next
  time anyone asks for the file list (a client syncing, or `syncupload ls`, `status`, ...),
  and then the clients are told as usual.
* **Keys** (not in syncserver-lite): the **admin key** is setting `filesync.key` on the
  server. It can change everything and make **user keys** (`syncupload key`), each allowed to
  change only the folders it was given. User keys are kept in `/.filesync-keys` on the server.
  Without an admin key anyone with a modem can change the files (it says so at start-up).
* Logs to the screen and `/filesync-server.log` (`-q`: only the log).
* `setup` writes `/startup/syncserver.lua`, which starts it with the same arguments at every
  boot.

## Client (syncclient)
```
syncclient <folder> [-s <name|id>] [-r <command>] [-q]
syncclient setup <folder> [options]
syncclient help
```
* Makes the folder an **exact copy** of the server's folder: new and changed files are
  downloaded, and files and folders the server doesn't have are **deleted**. Because of that it
  refuses `/`, `rom` and `startup`; give it a folder of its own.
* Syncs at start-up and whenever the server says something changed (also when the server
  starts after the client). When the server can't be reached it tries again every 10 seconds.
  A computer whose chunk was unloaded restarts when it is loaded again, and so syncs then.
* Only files that are missing, a different size, or newer on the server are downloaded. All
  computers on a Minecraft server share one clock, so a file changed on the server after the
  client got it is always newer. Don't edit files on the clients: an edit that keeps the size
  isn't undone until the server's file changes. Files are written to a temporary file first
  and then moved into place, so a player reading the folder never sees half a file.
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
syncupload login [file]              save your key (typed, or from a file) on this computer
syncupload whoami                    what your key may change
syncupload key add <name> <folder> ... [-o <file>]   new user key for these folders
syncupload key set <name> <folder> ...               change a key's folders
syncupload key renew <name> [-o <file>]              new secret, the old one stops working
syncupload key rm <name>                             remove a key (the files stay)
syncupload key list                                  every user key and its folders
syncupload setup                     filename completion at every boot
syncupload help
Options: -s, --server <name|id>      which server (as for syncclient)
         -y, --yes                   don't ask before overwriting / deleting everything
```
(`login`, `whoami` and `key` are not in syncupload-lite.)
* Paths on the server are relative to its folder (`summer/1.adi`, `/` is the folder itself).
  They can't leave it (`..` is refused by the server too).
* `put` of a file into an existing server folder keeps its name (`put a.adi summer` or
  `put a.adi summer/`). `put` of a folder only sends files that are new, a different size, or
  changed here since they were last uploaded, so uploading a whole edited folder again is cheap; with `--mirror` the server's copy of that folder
  ends up exactly like the local one: `syncupload put ads / --mirror` replaces everything.
* Your key is setting `filesync.key`: the admin key or a user key. If the server needs one and
  it isn't set, you're asked for it (typed hidden). `login` saves it for you and checks it.
* Tab completion for commands, options and local files (`syncupload setup` makes it survive
  reboots). syncserver and syncclient complete their arguments too.

## Keys
* The admin key is whatever you set as `filesync.key` on the server. Use the same setting on
  the computers you manage the ads from.
* `syncupload key add acme shops/acme shops/acme-2` makes a key for `acme` that can upload,
  move, delete and make folders inside `shops/acme` and `shops/acme-2` (they are created if
  needed), and prints it. User keys look like `acme:3f9c...`. `-o <file>` also writes it to a
  file, e.g. on a floppy disk, so nobody has to type it: `syncupload login <file>` on the
  advertiser's computer saves it. Typing it at `syncupload login` works too.
* A user key can empty its own folders (`syncupload rm shops/acme`) but not delete or move them,
  and can't touch anything outside them. Reading is open to everyone, as it is for the clients.
* `key set` changes which folders a key has, `key renew` gives it a new secret (the old key
  stops working), `key rm` removes it. Only the admin key can do these.

Keys are never sent over the air. Each changing request carries the user name, the time, a
unique id and a signature (HMAC-SHA256 with the key). The server refuses requests that are more
than a minute old, or that it has already seen, so recorded requests can't be sent again. New
user keys are sent to the admin encrypted with the admin key.

## How it works
Messages are tables sent with rednet protocol `filesync` (see the list at the top of
`lib/net.lua`). The server registers with `rednet.host`, so clients and uploaders find it with
`rednet.lookup`. A **manifest** lists every file and folder with its size and modification
time. The server's **version** changes whenever its folder does; clients report the version they
synced to, which is how `syncupload status` knows who is up to date.

Security: keys protect writing to the server. Reading is open: anyone with a modem can ask the
server for its files (they are ads, after all). rednet can't prove who sent a message, so pin
clients to the server's computer ID (`-s <id>`) where that matters.

## Tests
`lua5.2 tests/run.lua` (add `-v` to see every computer's output) runs a server, clients and
uploaders on simulated computers (`tests/ccsim.lua`: in-memory files, rednet, timers, one
clock). It checks:
* start-up in either order, and a server restart
* uploads, mirroring and binary files
* admin and user keys: folder limits, renewing, removing, keys surviving a restart
* wrong keys, replayed and old requests, and that no key is ever sent
* paths outside the folder, and edits made on the server
* a client that was out of range

`SIM_DIST=dist` or `SIM_DIST=dist/min` runs the same tests on the built bundles, and
`SIM_DIST=dist lua5.2 tests/lite.lua` tests the -lite builds. GitHub Actions runs all of these
on every push (`.github/workflows/test.yml`); the badge at the top shows the result.
