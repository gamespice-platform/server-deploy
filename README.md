Everything a server owner needs to run a game on the [**GameSpice**](https://gamespice.net) platform with one command. It is a Godot project that boots a [GameSpice Server](https://github.com/gamespice-platform/server), reads its settings from `cfg/*.yml`, loads games from `content/` and serves a browser client. It ships no game of its own: games are fetched as signed packs.

Requires Godot 4.7+.

## Install / Getting started

```bash
git clone https://github.com/gamespice-platform/server-deploy gs-server-deploy && cd gs-server-deploy
./setup.sh                      # fetches a Godot runtime, links the addons, writes ./server
./server --games fatalcontact   # installs the game if needed, then starts the server
./server --help                 # every command and option
```

On a machine with no Godot, `./setup.sh` downloads a pinned, checksum-verified one (`--no-download` refuses, `--godot PATH` uses yours). On Windows run `setup.bat`, then `.\server.ps1`; it takes the same options. In a container, use `docker compose up -d`.

For a full public server on a fresh Linux box, `./setup.sh --full` asks about ten questions (name, game, slots, port, hostname, nginx with a certificate, a systemd service), prints the plan and does nothing until you confirm. `--yes` takes every default.

## What it does

| Feature | State |
| --- | --- |
| One-command setup and start on Linux (`./setup.sh`, `./server`) | Works |
| Local play with a browser client (`./play.sh`) | Works |
| Docker Compose and a guided public-server install (`setup.sh --full`) | Works |
| Install, pack and sign games (`install-games`, `pack`, `verify`) | Works |
| Admin tools: roles, bans, RCON, `/admin` menu, game vote, replay clips | Works; see "What a server owner gets" below |
| Radio and matchmaking | Off by default |
| Windows launcher (`setup.bat`, `server.ps1`) | Partial: the PowerShell launcher lacks `pack` and is untested on Windows |
| Native client export (`./server export-native`) | Partial: iOS has never run, no phone build tested on a real phone |
| Server enrollment on production | Not verified yet |

## Try a game on your own machine

```bash
./play.sh              # a server and the browser client on the loopback; prints a link
./play.sh playlot      # start on a particular game
./play.sh games        # what else is in content/
./play.sh status
./play.sh down
```

## What to edit

| Edit | Never edit |
| --- | --- |
| `cfg/server/addon/<addon>/` and `cfg/server/game/<game>/` (your settings) | `addons/`, `content/`, `games/`, `dist/` (replaced by an upgrade) |
| `cfg/content/addons.yml` and `games.yml` (what gets downloaded) | `cfg.example/`, `content-lists/` (the shipped defaults) |
| `cfg/server/content/overrides.yml` (per-game cvars and maps), `cfg/packs.yml` (extra packs) | `./server` (generated: re-run `./setup.sh` after changing `tools/server.in`) |

`setup.sh` copies `cfg.example/` into `cfg/` only for files you do not have, and never overwrites one. `data/from_yaml.cfg` is written on every boot and shows what your YAML became, so read it when a setting seems ignored. Unknown keys are reported, never fatal.

## Commands

| Command | Does |
| --- | --- |
| `./server` | Start the server. |
| `./server check` | Boot, load the game, shut down. Exit 0 if it worked. |
| `./server config` | Show the resolved configuration. |
| `./server games` | List what is in `content/`. |
| `./server install-games` | Fetch the games named in `--games`. |
| `./server pack <id>` | Turn a directory in `content/` into a signed pack in `dist/`. `--all` does every one and `./server verify <id>` checks the signature. |
| `./server export-web` | Build the browser client. One export serves every server (the address comes from `?server=`). |
| `./server export-native` | Build the native client for Linux, Windows and macOS. |

Options include `--port`, `--bind`, `--name`, `--max-players`, `--game`, `--map`, `--config`, `--content`, `--data`, `--verbose` and `--dry-run`. Pass console commands after `--`, for example `./server -- +sv_cheats 1`. Secrets such as `--rcon-password` are refused on the command line.

| Exit code | Meaning |
| --- | --- |
| 2 | Usage error |
| 3 | No runtime |
| 4 | No project |
| 5 | Bad config |
| 6 | Port in use |
| 7 | Bad content |

## What a server owner gets

| Feature | Where to set it |
| --- | --- |
| Roles such as `admin: [kick, ban, mute]` | `cfg/addon/gs_server/groups.yml` |
| Bans, kicks, mutes, votes and an audit log | Console or RCON. RCON listens on loopback until you widen `rcon_allowed` in `cfg/addon/gs_console/rcon.yml`. |
| `/admin` menu for kicks, bans, warnings and game-specific powers | `cfg/addon/gs_menu/admin_menu.yml` |
| Loading screens (picture, music, tips) during game or map changes | `cfg/addon/gs_core/loading.yml` |
| Players voting for the next game (`!game_nominate`, `!game_rtv`, `!game_vote`) | `cfg/addon/gs_vote/vote.yml` |
| Party bookings | `cfg/addon/gs_party/party.yml` |
| "Save that" clips and evidence with every ban | `cfg/addon/gs_replay/replay.yml` |
| Shared radio (off by default; add `- repo: gs-radio` to `cfg/content/addons.yml`) | `cfg/addon/gs_radio/radio.yml` |
| Matchmaking queue (off by default) | `cfg/addon/gs_matchmaking/matchmaking.yml` |
| Games swapped at runtime with players connected | `game` and `map` in `cfg/server/server.yml` (`sv_game` and `sv_map` still work), or `--game` and `--map` |

## Known limits

- nginx does not carry UDP. A server listens on both WebSocket (TCP, for browsers) and ENet (UDP, for the desktop client). Behind nginx only WebSocket goes through the proxy, so open the ENet port (`net_enet_port`) on the firewall, or desktop clients fall back to TCP after 2.5 seconds.
- `cfg/addon/gs_server/permissions.yml` does nothing until `cfg/addon/gs_auth/auth.yml` is turned on, because guests never receive permissions.
- A connecting player is a guest until the server can prove who they are. Details of the ticket sign-in are in [docs/reference.md](docs/reference.md#known-limits).
- The server itself has no TLS. `deploy/issue-letsencrypt.sh` and `deploy/install-server-tls.sh` set up a certificate and an nginx proxy for `wss://`.

## More

| Document | Covers |
| --- | --- |
| [docs/setup.md](docs/setup.md) | Install in detail. |
| [docs/operator-config.md](docs/operator-config.md) | Changing a setting, and the config layers. |
| [docs/content-lists.md](docs/content-lists.md) | Choosing games and addons. |
| [docs/releases.md](docs/releases.md) | Releasing addons, games and the web shell. |
| [docs/reference.md](docs/reference.md) | Guided install, layout, packs and signing, upgrading, Docker, TLS. |
| [docs/README.md](docs/README.md) | Every other document. |

## Used by

### Zee's Games

Zee's Games is a collection of games I made on GameSpice, for demonstration and for fun. They show what the platform can do, and they run on live servers you can join. Anybody can create games on GameSpice, and each addon is its own repository and can be used separately from the games and from the rest of GameSpice.

No game vendors it; it is the project you run to host them.

The whole collection is at [zeesgames.com](https://zeesgames.com).

## Documentation

- [`docs/README.md`](docs/README.md): index of every document.
- [`docs/not-yet.md`](docs/not-yet.md): what is not built or verified yet.
- [`docs/deploy-modes.md`](docs/deploy-modes.md): on this machine, in Docker Compose, or on a Pterodactyl panel.
- [`docs/web-client.md`](docs/web-client.md) and [`docs/native-client.md`](docs/native-client.md): the clients.
- [`docs/addon-packs.md`](docs/addon-packs.md): Addon releases reaching players by a restart, and the end-to-end proof.
- [`docs/admin-menu.md`](docs/admin-menu.md): /admin, warn, game menu layers, the loading screen.
- [`docs/configuration.md`](docs/configuration.md): cfg/ vs cfg.example/, the layers and TMC_, YAML as a console surface, config fields, prefixes, roles to flags, cfg/server/content/overrides.yml,...
- [`docs/content-lists.md`](docs/content-lists.md): cfg/content/addons.yml and games.yml: the download lists, their schema and layers.
- [`docs/delivery-constraint.md`](docs/delivery-constraint.md): Why every game is a pack, the seven forms of the mount constraint, rebase(), publishing and stale packs.
- [`docs/enrollment.md`](docs/enrollment.md): A server proving its address to get its own site credential.
- [`docs/fc-rename-plan.md`](docs/fc-rename-plan.md): Phase 1 renamed text, comments, docs and test fixtures that named Fatal Contact by its old name.
- [`docs/game-vote.md`](docs/game-vote.md): The vote for the next game, on the HUD and as a ballot.
- [`docs/github-quota.md`](docs/github-quota.md): The shared GitHub token (core's gh) has 5000 REST calls per hour.
- [`docs/history.md`](docs/history.md): Bug stories worth keeping.
- [`docs/installing-games.md`](docs/installing-games.md): install-games and index, descriptors, owner/name@version, @latest, the three pack lists, --no-games.
- [`docs/operator-config.md`](docs/operator-config.md): the operator's guide to cfg/: layers, worked examples, which layer wins.
- [`docs/operator-services.md`](docs/operator-services.md): Log router, security guard, party/matchmaking/locale, replay ring, friends.
- [`docs/pterodactyl.md`](docs/pterodactyl.md): The egg, and every way a panel install hung or died.
- [`docs/reference.md`](docs/reference.md): The long-form reference for gs-server-deploy: guided install, layout, configuration, games and packs, upgrading, Docker and TLS.
- [`docs/releases.md`](docs/releases.md): Release orders, what needs a new shell, addons.lock, self-update, sv_web_build, sv_web_requires, sv_web_loader, publishing the web build.
- [`docs/setup.md`](docs/setup.md): setup.sh: one fact one place, addons and games inside the tree, --only-games, the runtime fetcher, Windows.
- [`docs/testing.md`](docs/testing.md): The check scripts, every suite, the delivered-client suites, arming.
- [`docs/web-inventory-bridge.md`](docs/web-inventory-bridge.md): The postMessage protocol an embedding page uses to manage downloaded content.
- [`docs/web-shell-api.md`](docs/web-shell-api.md): tools/publish-web-shell.sh --api SITE (or SHELL_API= in the env file) uploads the shell through the site instead of aws s3, so it works when games...

## Status

GameSpice is still a big work in progress and in active development. A lot of it works, but it is not ready yet.

GameSpice and the games built on it are now over 1.5 million lines of code as a whole. There is a lot to it, and that is a big part of why things take time. It is developed by one person right now, [gamemann](https://github.com/gamemann).

Expect rough edges and breaking changes. No dates are promised. Report problems on the [issue tracker](https://github.com/gamespice-platform/server-deploy/issues).

## Licence

MIT licence, see [LICENSE](LICENSE). The only closed part of the [**GameSpice**](https://gamespice.net) platform is the web back end; you can use your own instead of GameSpice's.
