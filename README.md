# DST Server Quick Guide

Bash scripts to install, run and maintain a Don't Starve Together dedicated server (Master and Caves shards). Supports Arch Linux and Arch-based distributions only.

## Typical Workflow

1. `./dst-server-setup.sh` once, to install the server and copy an in-game world.
2. `./dst-server-manager.sh start-tmux` (or another start mode).
3. `./dst-server-manager.sh check-mods` once the server has started, since mods download at start.
4. `./dst-server-manager.sh stop`, then `update` when DST has an update, then start again.

To bring settings, mods or a world over from the game later, see Sync From an In-Game Cluster.

## Start Server

**First-time setup:**
```bash
./dst-server-setup.sh
```

**Interactive menu (recommended):**
```bash
./dst-server-manager.sh
```

**Start modes** (menu entries 1 to 3, or a verb):
```bash
./dst-server-manager.sh start-terminals   # each shard in its own terminal window
./dst-server-manager.sh start-tmux        # both shards in a detached tmux session
./dst-server-manager.sh start-bg          # background processes
```

Every start mode refuses to start while the server runs. `./dst-server-manager.sh help` lists every verb.

tmux mode needs `sudo pacman -S tmux`. It creates the session `dst` (or `TMUX_SESSION`) with the windows `Master` and `Caves`. Watch the shards with:
```bash
tmux attach -t dst
```
Detach with `Ctrl+B`, then `D`. If a session `dst` already exists, start-tmux removes it only when all its panes have exited; otherwise it stops, so attach to inspect it or pick another session name.

## Stop, Status and Logs

```bash
./dst-server-manager.sh stop
./dst-server-manager.sh status
tail -f ~/.klei/DoNotStarveTogether/MyDediServer/{Master,Caves}/server_log.txt
```

`stop` shuts the shards down cleanly so the world is saved (in tmux through `c_shutdown(true)`, otherwise SIGINT). Shards still running after 60 seconds (`STOP_TIMEOUT`) get SIGTERM; `kill -9` is never used.

These log lines appear in healthy runs and can be ignored:
- `Staging library folder not found`
- `Install library folder not found`
- `Could not open directory [../mods/workshop-<id>]`

## Fix Workshop Mod Downloads

Legacy Workshop mods can fail with `OnDownloadPublishedFile [16]` because the `steamclient.so` bundled with the DST server does not work for them. Every start and every update replaces it with the copy from SteamCMD, so this is handled automatically. If downloads still fail, run the full repair, which also creates the `ugc_mods/<cluster>/<shard>` directories, then restart the server:
```bash
./dst-server-manager.sh repair-workshop
```

## Check Mods

```bash
./dst-server-manager.sh check-mods
```

Lists every mod in `dedicated_server_mods_setup.lua` with its install state per shard, and the failed downloads found in the shard logs. Exit code 1 means a mod is `missing` or `pending-legacy`, a download failed, or `dedicated_server_mods_setup.lua` does not exist. Run it after the server has started once.

Install states:
- `ugc`: installed per shard in `ugc_mods/`.
- `legacy`: unpacked to the shared `mods/workshop-<id>/`. Only these are affected by error 16.
- `both` (yellow): installed both ways.
- `pending-legacy` (red): downloaded but not unpacked yet.
- `missing` (red): not installed.

## Update Server

Stop the server first, then:
```bash
./dst-server-manager.sh update
```

Runs SteamCMD `app_update`, saving and restoring `dedicated_server_mods_setup.lua` and `modsettings.lua` around it because the update resets `mods/`. The setup wizard updates an installed server the same way.

## Sync From an In-Game Cluster

Copy your in-game settings or world to the server cluster. Run `config` before `save`, so the mods match the world. The server and the in-game world must both be stopped; the in-game cluster is only read.
```bash
./scripts/sync-cluster.sh config
./scripts/sync-cluster.sh save
```
(also menu entry 8). The in-game clusters are listed and you choose one; `--source <cluster_dir>` skips the choice.

- `config` copies the GAMEPLAY, NETWORK and MISC settings of `cluster.ini`, `modoverrides.lua` and `leveldataoverride.lua`, and regenerates `dedicated_server_mods_setup.lua`. `server.ini` files and `cluster_token.txt` are kept.
- `save` replaces the Master and Caves saves. It shows the newest snapshot time on both sides and any difference in enabled mods, and always asks you to type `yes`. It refuses when the Caves `[SHARD] id` differs between the two clusters.

Before anything changes, the server cluster is copied to `~/.klei/DoNotStarveTogether/MyDediServer.backup-YYYYMMDD-HHMMSS`. Backups are never deleted. A failed sync prints the restore commands with its own paths. To restore by hand after `save` (after `config`, only the last line is needed):
```bash
cd ~/.klei/DoNotStarveTogether/MyDediServer
mv -T Master/save Master/save.before-restore
mv -T Caves/save Caves/save.before-restore
cp -a "<backup>/." ./
```

Exit codes: 0 done, 1 error, 2 server or game running, 3 aborted, 64 usage.

## Run the Setup Wizard Again

Running `./dst-server-setup.sh` again is safe. When the server cluster already exists, the wizard asks:
```
1) Keep the current server cluster (default)
2) Update settings and mods from an in-game cluster
3) Replace the server world with an in-game world
```
Pressing Enter, any other answer, or no input at all keeps the cluster. Choice 2 runs `sync-cluster.sh config` and choice 3 runs `config` then `save` (see Sync From an In-Game Cluster). Choice 3 refuses before changing anything when the Caves shard ids differ.

On the first run, the wizard refuses while the in-game world runs. Files already in the server cluster folder are moved aside to `MyDediServer.leftover-YYYYMMDD-HHMMSS`, not deleted; a `cluster_token.txt` among them stays in use. A symlinked server cluster folder stays a symlink.

The existing cluster token is kept unless you enter a new one. The token is saved readable only by you.

## Console Commands

Type in a server console (in tmux, attach first, then `Ctrl+B` and select the window):
- `c_shutdown(true)` - Save and stop
- `c_save()` - Save world
- `c_announce("msg")` - Send message to players

## Environment Overrides

| Variable | Default | Meaning |
|---|---|---|
| `SERVER_DIR` | `~/steamapps/DST` | DST server install |
| `KLEI_DIR` | `~/.klei/DoNotStarveTogether` | Cluster folder; another path is passed to the server as `-persistent_storage_root` and `-conf_dir` |
| `CLUSTER_NAME` | `MyDediServer` | Server cluster name |
| `STEAMCMD_DIR` | none | SteamCMD folder that `steamclient.so` is copied from (installs and updates run `steamcmd` from `PATH`); when unset, `~/.steam/steamcmd`, `~/Steam/steamcmd`, `~/steamcmd` and the system dir are searched |
| `DST_SYSTEM_STEAMCMD_DIR` | `/usr/lib/steamcmd` | System SteamCMD folder, searched last for `steamclient.so` |
| `TMUX_BIN` | `tmux` | tmux binary |
| `TMUX_SESSION` | `dst` | tmux session name |
| `STOP_TIMEOUT` | `60` | Seconds before SIGTERM |
| `SHARD_START_DELAY` | `3` | Seconds between Master and Caves |
| `DST_GAME_COMM_PREFIX` | `dontstarve_stea` | Process name of the game client, used by sync and the wizard |

Example: `CLUSTER_NAME=Other ./dst-server-manager.sh status`

## File Structure

```
.
├── dst-server-setup.sh      # First-time setup wizard
├── dst-server-manager.sh    # Server management menu and verbs
├── fix-steam-workshop.sh    # Older entry point; runs scripts/fix-steam-workshop.sh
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
