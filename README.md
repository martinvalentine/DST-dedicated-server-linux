# DST Server Quick Guide

Bash scripts to install, run and maintain a Don't Starve Together dedicated
server (Master and Caves shards).

## Supported systems

Arch Linux and Arch-based distributions. Other distributions are not
supported for now.

## Start Server

**Interactive menu (recommended):**
```bash
./dst-server-manager.sh
```

**First-time setup:**
```bash
./dst-server-setup.sh
```

**Start modes** (menu entries 1 to 3, or a verb):
```bash
./dst-server-manager.sh start-terminals   # each shard in its own terminal window
./dst-server-manager.sh start-tmux        # both shards in a detached tmux session
./dst-server-manager.sh start-bg          # background processes
```

`scripts/start-dst-terminals.sh` is a shortcut for `start-terminals`.

tmux mode needs `sudo pacman -S tmux`. It creates the session `dst` with the
windows `Master` and `Caves`. Watch the shards with:
```bash
tmux attach -t dst
```
Detach with `Ctrl+B`, then `D`. If a session `dst` already exists, it is
removed only when all its panes have exited; otherwise start-tmux stops, so
inspect it with `tmux attach -t dst` or use another name via `TMUX_SESSION`.

Every start mode refuses to start while the server runs and refreshes
`steamclient.so` first (see Fix Workshop Mod Downloads).

Other verbs: `stop`, `status`, `check-mods`, `update`, `repair-workshop`.

## Stop Server

```bash
./dst-server-manager.sh stop
```

Shards running in the tmux session get `c_shutdown(true)` typed into their
console. Other shards get SIGINT. Shards still running after 60 seconds
(`STOP_TIMEOUT`) get SIGTERM. The manager never uses `kill -9`.

## Check Status

```bash
./dst-server-manager.sh status
```

## View Logs

```bash
tail -f ~/.klei/DoNotStarveTogether/MyDediServer/Master/server_log.txt
tail -f ~/.klei/DoNotStarveTogether/MyDediServer/Caves/server_log.txt
```

## Fix Workshop Mod Downloads

Legacy Workshop mods can fail with `OnDownloadPublishedFile [16]` because the
`steamclient.so` bundled with the DST server does not work for them. The fix
replaces it with the copy from SteamCMD (the original is kept as
`steamclient.so.bundled`) and creates the `ugc_mods/<cluster>/<shard>`
directories:
```bash
./dst-server-manager.sh repair-workshop
```
(or `./scripts/fix-steam-workshop.sh`). Then restart the server. The libraries
are also refreshed automatically before every start and after every update.

## Check Mods

```bash
./dst-server-manager.sh check-mods
```

Lists every mod in `dedicated_server_mods_setup.lua` with its install state
per shard, and the failed downloads found in the shard logs. Exit code 1 means
a mod is missing or a download failed.

Workshop mods are installed in one of two ways:

| | UGC | Legacy |
|---|---|---|
| Steam downloads to | `ugc_mods/<cluster>/<shard>/content/322330/<id>/` (unpacked) | `<ugchandle>_legacy.bin` in that same directory |
| DST loads from | the UGC directory, per shard | `mods/workshop-<id>/` after unzip, shared by all shards |
| Affected by error 16 | no | yes |

Install states: `ugc`, `legacy`, `both` (installed twice, shown in yellow),
`pending-legacy` (downloaded but not unpacked, red) and `missing` (red).

## Update Server

Stop the server first, then:
```bash
./dst-server-manager.sh update
```

Runs SteamCMD `app_update`. The update resets files in `mods/`, so
`dedicated_server_mods_setup.lua` and `modsettings.lua` are saved first and
restored if the update changed them. Afterwards `steamclient.so` is refreshed
again. The setup wizard updates an installed server the same way.

## Sync From an In-Game Cluster

Copy your in-game world settings or save to the server cluster. The server
and the in-game world must both be stopped. The in-game cluster is only read.
```bash
./scripts/sync-cluster.sh config
./scripts/sync-cluster.sh save
./scripts/sync-cluster.sh config --source ~/.klei/DoNotStarveTogether/<id>/Cluster_1
```
(also menu entry 8). Without `--source` the in-game clusters are listed and
you choose one.

- `config` copies the GAMEPLAY, NETWORK and MISC settings of `cluster.ini`,
  `modoverrides.lua` and `leveldataoverride.lua`, and regenerates
  `dedicated_server_mods_setup.lua`. `server.ini` files and
  `cluster_token.txt` are kept.
- `save` replaces the Master and Caves saves. It shows the newest snapshot
  time on both sides and any difference in enabled mods (run `config` first
  to match them), and always asks you to type `yes`. It refuses when the
  Caves `[SHARD] id` differs between the two clusters.

Before anything changes, the server cluster is copied to
`~/.klei/DoNotStarveTogether/MyDediServer.backup-YYYYMMDD-HHMMSS`. Backups are
never deleted. To restore one after `config`:
```bash
cp -a "<backup>/." ~/.klei/DoNotStarveTogether/MyDediServer/
```
After `save`, move the current saves aside first, so no file of the synced
world stays behind:
```bash
cd ~/.klei/DoNotStarveTogether/MyDediServer
mv -T Master/save Master/save.before-restore
mv -T Caves/save Caves/save.before-restore
cp -a "<backup>/." ./
```
A failed sync prints these commands with its own paths.

Exit codes: 0 done, 1 error, 2 server or game running, 3 aborted, 64 usage.

## Run the Setup Wizard Again

Running `./dst-server-setup.sh` again is safe. When the server cluster
already has a `cluster.ini`, step 5 asks:
```
1) Keep the current server cluster (default)
2) Update settings and mods from an in-game cluster
3) Replace the server world with an in-game world
```
Pressing Enter, any other answer, or running without a terminal keeps the
cluster. Choice 2 runs `scripts/sync-cluster.sh config` and choice 3 runs
`config` then `save` with the in-game cluster you pick, so both make a
backup first and refuse while the server or the in-game world runs.

On the first run, step 5 refuses while the in-game world runs and copies the
cluster into place in one move. Files already in the server cluster folder
are moved aside to `MyDediServer.leftover-YYYYMMDD-HHMMSS`, not deleted.

In step 6, declining to keep the token and pressing Enter keeps the existing
token. A new token is saved readable only by you.

## Console Commands

Type in a server console (in tmux: `Ctrl+B`, then select the window):
- `c_shutdown(true)` - Save and stop
- `c_save()` - Save world
- `c_announce("msg")` - Send message to players

## Environment Overrides

| Variable | Default |
|---|---|
| `SERVER_DIR` | `~/steamapps/DST` |
| `KLEI_DIR` | `~/.klei/DoNotStarveTogether` (another path is passed to the server as `-persistent_storage_root` and `-conf_dir`) |
| `CLUSTER_NAME` | `MyDediServer` |
| `STEAMCMD_DIR` | none (searched: `~/.steam/steamcmd`, `~/Steam/steamcmd`, `~/steamcmd`, system dir) |
| `DST_SYSTEM_STEAMCMD_DIR` | `/usr/lib/steamcmd` |
| `TMUX_BIN` | `tmux` |
| `TMUX_SESSION` | `dst` |
| `STOP_TIMEOUT` | `60` (seconds before SIGTERM) |
| `SHARD_START_DELAY` | `3` (seconds between Master and Caves) |
| `DST_GAME_COMM_PREFIX` | `dontstarve_stea` (process name of the game client, used by sync) |

Example: `CLUSTER_NAME=Other ./dst-server-manager.sh status`

## Harmless Log Lines

These appear in healthy runs and can be ignored:
- `Staging library folder not found`
- `Install library folder not found`
- `Could not open directory [../mods/workshop-<id>]`

## File Structure

```
.
├── dst-server-setup.sh      # First-time setup wizard
├── dst-server-manager.sh    # Server management menu and verbs
├── lib/
│   ├── common.sh            # Paths, output helpers, steamclient, server processes
│   ├── mods.sh              # Mod IDs, install state, mods setup file
│   └── clusters.sh          # In-game cluster discovery, cluster.ini merge, backup
├── scripts/
│   ├── fix-steam-workshop.sh    # Fix mod download issues
│   ├── sync-cluster.sh          # Sync config or save from an in-game cluster
│   └── start-dst-terminals.sh   # Shortcut for start-terminals
└── test/                    # Bats tests (run: bats test/)
```
