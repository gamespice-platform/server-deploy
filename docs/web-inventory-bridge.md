<p align="right"><a href="README.md">← Back to docs</a></p>

# Web inventory bridge

The web shell lets an embedding page (the account site's Downloads page) list and manage the content this browser has downloaded, through `window.postMessage`. The logic is gs-cloud's `GSCloudInventoryBridge`; `client/tmc_inventory_link.gd` (`TmcInventoryLink`) is the transport.

## Enabling it

Off by default. `client/content.json` takes `"inventory_origins": ["https://example.org"]`, exact origins only. `*` and empty strings are dropped. With none listed the shell registers no listener at all.

The shipped `client/content.json` lists the sites that show a player their downloads: `gamespice.net` (account storage page, and the Solo and quick play frames it embeds) and `moddingcommunity.com` (its play page), plus their dev sites `dev.gamespice.net`, `tmcdev.net` and `games.tmcdev.net`. These are the origins of the page that *sends* the message, not the game's own origin (`content.gamespice.net`). Browser storage is partitioned by the top-level site, so a manager only reaches the storage of games framed under it: a GameSpice page sees what GameSpice Solo and quick play downloaded, TMC's play page sees its own.

## Messages

Request, posted to the shell's window (a JSON string or an object): `{"dot": "gs-inventory", "v": 1, "id": <any>, "op": <op>, ...}`.

| op | fields | value |
| --- | --- | --- |
| `list` | | array of `{id, version, kind (game, map, weapon, workshop), game, name, bytes, last_used, pinned, platform}` |
| `quota` | | `{free, quota, usage, quota_cause}`; cause is `partitioned`, `near-full`, `unreadable` or empty |
| `pin` | `pack`, `pinned` | the pack's new state |
| `pin_game` | `game`, `pinned` | packs touched |
| `delete` | `pack`, optional `version` | bytes freed |
| `clear` | | bytes freed, unpinned packs not in use |
| `clear_all` | | queues the shell's clear-on-restart |
| `sync` | optional `pending` (array of `{packId, version, action}` from the site's last answer) | `{packs, ack, done, refused, client}`: carries out the pending delete, pin and unpin, then returns the body to forward to the account site's report (`clientContent.report` / `PUT /api/app/v1/content-inventory`). Needs gs-cloud API 21; `client`, this browser's stable id, needs API 53 |

Reply, posted to the sender's origin as a JSON string: `{"dot", "v", "id", "op", "ok": true, "value": ...}` or `{..., "ok": false, "error": {"code", "message"}}`. Branch on `error.code`: `INVALID` (unknown op or bad field), `VERSION` (unsupported `v`), `STATE` (the pack is mounted; delete it after a restart), `QUOTA`, `UNSUPPORTED`.

## Safety

- The sender's `event.origin` is checked against the allowlist before anything else is read. An unlisted origin gets no reply, so it cannot tell a bridge exists.
- Replies go to `event.origin`, never `*`. `GSWeb.post_to_parent` uses `*` and is not used here.
- A pack mounted in this session is never deleted live (a mounted pack cannot be unmounted); the reply is `STATE`, and `clear_all` takes effect on restart.
- The listener is a JS callback made through `GSWeb.create_callback` and attached with `window.addEventListener`; nothing is evaluated, because the game origin's CSP has no `unsafe-eval`.

## Reporting to the account site

The account site's Downloaded content page lists what each client holds and queues delete, pin and unpin actions for it (website-city `docs/api/content-inventory.md`). The shell does not talk to the site: the embedding page posts `sync` with the `pending` list from the site's last report answer, forwards the returned `{packs, ack}` to `clientContent.report` with `client` (the site keeps one set of rows per browser; a shell older than API 53 sends none and shares one set) and the browser's name, and repeats with the `pending` that answers. Delete and pin go through `GSCloudInventoryReport`: a delete never forces (a pinned pack waits for the site to unpin it), a mounted pack answers `refused` and is not acknowledged, so it runs after a restart, and an action on a pack this browser does not hold is acknowledged so its row settles. The page-side relay is website-city's; nothing in the shell calls the site.
