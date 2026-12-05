# Operating Koholint

Command reference for running, resuming and forking runs, the offline censuses, the viewer and run storage. For a first run see the [README](../README.md); for the agent-side skills see [AGENT_SKILLS.md](AGENT_SKILLS.md).

## Tests

`rake test` runs one process per file (ROM-heavy files one process per test, about 4 min on a busy Mac; the first run builds an emulator state cache in `tmp/`); `rake test:fast` skips the ROM-heavy files listed in `HEAVY` in the Rakefile (about 25 s with a warm cache, 110 s of CPU cold); every run counts what each file costs alone on a cold cache, in frames: the frames its processes and their Ruby subprocesses emulate, plus the frame depth of each distinct state the emulator cache hands it (once per process, hit or miss; building the state is not counted), so the count is the same cold or warm and whatever process built a state first; it fails when a file outside `HEAVY` counts more than `HEAVY_FRAMES` (6000, the heaviest light file counts 4245), so a test that replays a long journal goes into `HEAVY` instead of slowing `test:fast`; `rake test:ci` runs every file with the ROM hidden, so ROM tests skip (about 25 s). `SHARD=i/n rake test` runs every n-th job only, starting at the i-th. `bin/generate_start_fixture` regenerates `test/fixtures/start_game.expected.json` (read by `test/perception_test.rb`) after a boot script or perception change.

GitHub Actions (`.github/workflows/ci.yml`) runs `rake test:ci` on every pull request and push to `main`, and the whole suite with the ROM in 4 shards (`rom`, frame guard included), so nobody runs the full `rake test` on the Mac before a merge; locally, `rake test:fast` and targeted files are enough. Pull requests from forks get no secrets and run `test:ci` only, and so do pull requests that change only `docs/` and `*.md` files outside the code directories (`.github/scripts/docs-only.sh` decides; `fetch ROM` is skipped, which GitHub counts as passed, and each shard is a no-op job of the same name, because a skipped matrix job reports under its unexpanded name and the required check would stay pending). The shards keep only `tmp/test_times.json` in the Actions cache, so each run splits the jobs by their last durations; the rest of `tmp/` (emulator states derived from the ROM) is never cached. emu-gb is checked out from `kaderate/gemboy` at the commit pinned in `ci.yml` and `learn.yml` (bump both to take a new emu-gb), and third-party actions are pinned to commit SHAs.

**$0 stub gates.** `tools/gates/` plays checkpoint forks with a stub in place of the model and checks calls, calls at 8 hp or less, hp lost, deaths and the first delivery against `tools/gates/expected.json` per `flow_version`: `ruby tools/gates/gate.rb respawn-171|post-gain-172|sword-obtained|no-sword-225|b16-seen-west|all` (`--check RUN_DIR` for a fork already played). They need the checkpoint runs on the Mac, so CI does not run them; `test/gates_test.rb` covers the counting. Commands and expected numbers: `tools/gates/README.md`.

**Scoreboard.** `tools/scoreboard/` measures how far the agent gets and what it costs: `ruby tools/scoreboard/scoreboard.rb measure RUN_DIR...` (progress vector, cost, deaths, stalls and harness rules fired, from run folders), `run --budget USD [--daily-cap USD] [--from boot|CHECKPOINT]` (the standard run; `--budget` is the total for the invocation, split over its runs, soft by one call per run, refused when today's history spend plus it is above the daily cap, 20 USD by default; at most 2 emulator processes, stopped on deaths, a stall or wall time, or a signal on the scoreboard, one line appended to `~/.capy/work/scoreboard/history.jsonl`), `debt` (the pit index), `alert` (exit 1 when a guardrail trips) and `funnel` (per run and flow, the first frame of each stage of `tools/scoreboard/funnel.json`, and the model share: the percent of play decisions, play frames and objectives decided by the model, the harness or a harness replacement). The improvement loop: `diagnose RUN_DIR...` (each stall of 4000 frames or more, its frames, dollars, calls, rule families and class, ranked by dollars; no model), `pair RUN_DIR --at-frame N --max-dollars USD [--forks N] [--variant REF]` (forks at a stall's start, each capped, soft by one call, the total printed before any spend; refused without `--max-dollars`; the baseline is the parent's segment cut at the same dollar horizon), and `data/improvements.json`, the candidate registry checked by `test/improvement_loop_test.rb`. `bank choose` asks the model at the stall states of `data/stall_states.json` within `--max-dollars` and the same daily cap. Only `run`, `pair` and `bank choose` spend money; `test/scoreboard_test.rb` needs no ROM. Commands and fields: `tools/scoreboard/README.md`.

### ROM in CI

The ROM is never in a repository. CI downloads `zelda_dx_rev1.gbc.age`, the ROM encrypted with age to an X25519 recipient, from the direct link in the Actions secret `ROM_URL`, decrypts it with the identity in the secret `ROM_AGE_KEY` into the runner's temp dir, checks it against `ROM_SHA256` and exports `KOHOLINT_ROM` (`.github/actions/rom`). `.github/actions/rom/rom.env` holds `ROM_SHA256` (the `rom_sha256` of the committed run manifests) and `ROM_CACHE_VERSION`. Only the ciphertext is kept in the Actions cache (key `rom-age-<sha>-v<ROM_CACHE_VERSION>`): the `fetch ROM` job downloads it on a cache miss and saves it only once it has decrypted and checked it, and the shards decrypt from the cache. Pushes to `main` keep the cache warm. A missing secret, a share page instead of a file, a wrong key or a wrong file each fail with their own message.

`bin/fetch_asset URL OUT` does the download: it follows redirects, retries network errors and server errors three times, and refuses web pages and empty answers; it prints the host, never the URL. `ROM_URL` must be a direct download link that needs no login, such as a Dropbox link ending in `dl=1`; a gofile.io `/d/` share page cannot be fetched by a script (its download token comes from gofile's browser code, and gofile's download API needs a premium account).

To re-encrypt (new key or new file): `age-keygen -o key.txt`, `age -r <public key> -o zelda_dx_rev1.gbc.age zelda_dx_rev1.gbc`, upload the file, put its link in `ROM_URL` and the identity line of `key.txt` in `ROM_AGE_KEY`, then bump `ROM_CACHE_VERSION`: a cache entry cannot be overwritten, so without the bump CI keeps decrypting the old ciphertext with the new key and fails.

`.github/workflows/rom-keepalive.yml` downloads and checks the file every Monday (and on demand). It is only needed when `ROM_URL` points at a host that deletes idle files (a free gofile file goes after about 10 days without a download, and CI rarely downloads thanks to the cache); with a permanent link it only tells early that the link died. It does not refresh the cache, which GitHub evicts after 7 days without use.

`.github/workflows/learn.yml` runs `koholint learn` on demand (Actions → learn → Run workflow): `run_url` is a direct link to a `.tar.gz` of one full run directory (`trace.jsonl`, `inputs.log`, `manifest.json`, `save/`; `tar -czf run.tar.gz -C runs <run id>`), with `limit` and `object` as in the command. It uploads `data/capabilities.json` and the log as an artifact, to be committed by hand. Expect about twice the Mac's time (about 1 h 45 for `--limit 10` on `0c64`).

## Running

**Budgets.** `run`/`resume` accept `--frames N`, `--minutes N`, `--dollars X` (or `--max-dollars X`, default 1.5 with
`--agent`) and `--steps N` (finished objectives, only meaningful with `--agent`). Ctrl-C stops cleanly and cancels an
in-flight agent call. A run that hits the Claude subscription session limit stops as `agent_failures`. The stop limits (fallbacks, engine errors, refusals, frames not ready) are in the limits table of [ARCHITECTURE.md](../ARCHITECTURE.md#limits-that-stop-or-break-a-loop); an exception in the engine's own code before the agent is called is a free fallback marked `engine_error` (class, message and origin in the justification).

**Agent.** `--agent` uses `claude -p` (`--model`, default `sonnet`; `--claude-command PATH`, else `CLAUDE_COMMAND` from the environment or `.env`, else `claude` on `PATH`). The engine writes what the
agent saw to `runs/<id>/prompts/<frame>-<decision_point>.txt` (and `.png` when an image was sent; gitignored, not part
of replay); the `decision` trace event carries its `prompt_sha`, its menu in `options` (a `choose_objective`: the candidates `id`, `label`, `leaves_unexhausted`, `picked`; a model `choose_skill`: `skill-<name>` with `picked` on the model's own pick, even when the harness replaced it, then `thing-N` for each line of the prompt's "Things on screen", at most 12, 100 characters each) and, on a harness answer, `rule` (a snake_case id of the branch that answered); a `place_card` carries `frontier` (at most 10 of `at` [room, map], `sides` not crossed, `hops` from the place, nearest first). `--tag NAME` labels a run.

**Autopilot.** `--autopilot on|off` (default `on`, agent runs only) is recorded in the manifest (`autopilot`); `resume`
keeps the recorded value and refuses a different one. With it on, an `explore` that stops at a new place, a known place, at its frame
budget, near an object never tried (`untried_object`) or for an enemy to fight on sight (`enemy`, flow-90; only with the sword on A or B, flow-113) is followed by another `explore` that the harness issues itself, with no direction unless it follows an `exit` objective, which carries its side (agent `delegated`, cost 0, the
`decision` event carries `autopilot: true`); the model decides again on any other stop or action, after a new lead or goal,
outside free play, after damage, when the objective changes or is not `new_place`, `leave_place` or `new_text`, and after
6 such explores or 2400 frames since its last call. When such a chain reaches a place and achieves its objective, the harness also
starts the next objective itself (`new_place`, "Explore the nearest untried exits", `autopilot: true` on the `objective` and
`decision` events) instead of a paid `choose_objective`, under the same caps, as long as this place or a place routed to has untried exits and (flow-52) no person on screen was never tried. It does the same after an objective naming a place that the model wrote itself stalled (flow-116), and then takes the first `explore` itself whatever the last stop was.
A `decision` the model takes while the autopilot is on carries `autopilot_hold` (flow-112): why the autopilot held or handed the choice back, e.g. `chain cap`, `hp dropped`, `new lead or goal`, `last stop damage`.
An objective picked from the candidate menu (see [AGENT_SKILLS.md](AGENT_SKILLS.md)) is followed the same way: `explore` towards its exit, door or place, or one
`talk_to` of the person or sign here. Results chosen this way are marked `(autopilot)` in the model's context.

**A/B.** `ab-plan <run_dir> --at-frame N [--arms autopilot,off] [--forks 3] [--max-dollars 0.8] [--frames 3000] [--tag ab]
[--root tmp/ab/runs] [--model M]` checks the frame and writes `tmp/ab/plan.json` and `tmp/ab/run.sh`, the `fork` and
`resume --agent` commands of every arm and fork (tags `<tag>-<arm>-<k>`), and prints the script; it runs nothing.
`ab-report PREFIX [--root DIR]` reads the runs tagged `PREFIX-<arm>-<k>` and prints a table per arm measured from the fork
frame on (cost, paid calls, new places and new cells per 1000 frames, stalls: explore `stalled` stops and objectives
abandoned for stall or loop, autopilot decisions) with the pre-registered criterion: autopilot cost per 1000 frames at
most 50 % of `off` with places per 1000 frames at least 90 % of `off`.

**Pacing.** `--realtime` paces the engine at about 60 fps of wall time so the viewer can keep up; it never changes the
journal or the game state.

**Collision grid.** `--grid` reads the screen at each observation and probes unknown neighbour cells by walking. The
trace gains `screen` and `screen_changed`, `affordance` (walk evidence per tile appearance) and a `notable` of kind `grid_overlay_stuck` (over 600 frames of overlay in one
place, so the grid went dark). The live view has a grid toggle that overlays the believed passability.

**Hurt.** When an action ends with an hp drop and the thing nearest Link within the census window takes the blame (rule: flow-111 in [AGENT_SKILLS.md](AGENT_SKILLS.md)), the trace gains a
`notable` of kind `hurt` whose `detail` holds its `type`, the `hit` (the drop), the `place` and its `cell`.

**Frontier clause.** An explore whose frontier-before-exit clause fired adds one `notable` `frontier_first` after its `action`: `place` and
`firings`, each `{cell, sides, frame}` (the sides onto unseen screens with no reachable exit, the frame of the first such choice from that cell).

**Resume and fork.** `resume` continues a run with the same `flow_version`, ROM hash and capabilities, exits and souvenirs digests, and rebuilds the ledger and
visited places from the trace; `fork` branches a run at a frame (the parent may be of an older flow; `--tag`, `--autopilot` and `--root` set the child's). Both work on an archived run, also on a fresh clone
(see Run storage). A fork of a run without keyframes or saves replays once from boot, rebuilding the missing saves and leaving keyframes in the parent's local `keyframes/` (every 1800 frames, at each save and the frame before the fork); a later fork of that run, or a resume of the child, starts from them in under a second. `branch <run_dir> --at FRAME|CHECKPOINT` forks, starts `watch` on the child (`--port`, `--host`,
`--speed`) and resumes it with the `resume` options (`--agent`, budgets) in one command, then stops the viewer and exits;
`--keep-viewer` keeps it serving after the stop until Ctrl-C (if it could not start, for example on a busy port, `branch` says so and still plays). A checkpoint is a name from `data/checkpoints.json` (`name`, `run`, `frame`, `flow`, `source`),
checked against the run id and its flow, e.g. `bin/koholint branch runs/20261111-194737-9ba1 --at sword-obtained --frames 3000`.

**Exit bench.** `bench exits <run_dir> [--place R/M --at-frame N] [--root DIR]` forks the run once per way (four sides plus the doors of the place card) and per visit (the last two, or `--at-frame`), each fork capped at 3000 frames, and writes `data/exits.json`; no model call. `--exits on|off` on `fork`/`branch` sets whether the child loads the bench data (recorded as the `exits` digest in the manifest).

**Souvenirs.** `souvenirs [--root DIR]...` rebuilds `data/souvenirs.json` from the sealed bundles under the roots (default `runs`; a run still playing is skipped): every text a person said through a talk, keyed by place, speaker type and text, with `seen`, the first sighting per run (`run`, `frame`, `held`: the items the reader held, `cell`, `text`), each run counted from its fork frame; `runs` maps every bundle to its `[parent, frame]` (null from boot). `test/souvenirs_test.rb` requires the committed file to equal a rebuild, so a new bundle lands with its rebuilt file. Every `run`, `fork` and `branch` records `souvenirs` in its manifest: `before` (a fork's parent id, a from-boot run's own id), `batch` (the parent's `[parent, frame]`, or null) and `digest` (SHA-256 of what play reads from the texts it may remember: place, speaker, the text and cell of the earliest usable sighting and the items every usable reader held; usable sightings are in runs whose id sorts before `before` and that do not descend from the batch's run at its fork frame or later). `--souvenirs none` records `false`. Resume refuses a changed digest; `ab-report` refuses arms whose digests differ.

## Mode census

`bin/koholint census <run_dir> FRAME...` replays the run's journal to each frame (states cached in `tmp/census/states/`)
and, on throwaway copies, records every change of the mode tuple, a few watched bytes and a screen hash while it opens
and drives the inventory, the map, the save screen and the game-over screen (reached by draining health with a RAM write
in the copy only), and diffs RAM while moving their cursors. `census boot` records the boot modes idle and with a late
START. Reports are written to `tmp/census/*.json` and feed `data/modes.json` and `data/addresses.json` (two different
start states for `verified`).

## Entity census

`bin/koholint census entities <run_dir> FRAME...` replays the journal to each frame and, for every active slot of the
entity table, records its position, type and matching sprites, then in throwaway copies (RAM writes in the copy only):
places Link next to it on each side and presses A, with a control copy where the slot is cleared (a dialogue that also
opens in the control is not the entity's); pins Link on it for 90 frames and compares health with the control; watches
whether it moves; and talks to it twice and at a shifted frame to compare conversation signatures. Reports go to
`tmp/entities/*.json` and feed `data/entities.json` (kinds, `hurts` facts) and `data/addresses.json`.

## Door census

`bin/koholint census doors <run_dir> FRAME...` replays the journal to each frame and, in throwaway copies, places Link on the cell below each object cell of the room (2 samples per object id), walks him up for 60 frames and records whether he walks into another place by himself (`link_motion_state` 3) and where he arrives. Reports go to `tmp/doors/*.json` and feed the `door` entries of `data/entities.json`.

## Sword census

`bin/koholint census sword <run_dir> FRAME...` replays the journal to each frame and, for every enemy on screen, in throwaway copies strikes it with the sword: the reach per facing (gaps of 8 to 40 px), the lateral tolerance, the hits to kill, the health lost per hit, the knockback, and whether a charged release (spin) or a tap hits behind Link. Reports go to `tmp/sword/*.json` and feed the `sword_reach` and `sword_hits` facts of `data/entities.json`.

## Object census

`bin/koholint census objects <run_dir> FRAME... [--crawl N]` replays the journal to each frame and reads the room object
table (one id per cell); in throwaway copies with every entity slot cleared it puts Link next to each cell, faces it by
walking and presses A, with a control copy without A. A cell whose dialogue opens only with A is readable; its first
page is saved under `tmp/objects/pages/`. Each object id is sampled 6 times unless it answered. `--crawl N` first crosses
screen edges in copies to reach N screens of the same map. Reports go to `tmp/objects/*.json` and feed the `object`
entries of `data/entities.json` (kind `sign` or `object`).

## Readiness census

`bin/koholint census ready <run_dir>` replays the whole journal frame by frame and writes `tmp/census/readiness-<run>.json`:
every span of play where Link is not ready (screen scroll, door, jump, knockback, forced walk) with its length and the
frames after it until the BG tile indices stop changing, the durations per kind, and the bytes of 0xC100-0xC1FF and
0xFF80-0xFFBF that are at rest in still play yet move in every screen change (how `room_transition` was found). It
feeds `data/addresses.json` and the `ready` of the `play` mode in `data/modes.json`. About 4 minutes per 25,000 frames.

## Live view

`bin/koholint watch <run_dir> [--port N] [--host H] [--from live|start] [--speed X] [--runs-root DIR]...` prints
`watching http://127.0.0.1:PORT` and serves the run as video, status and feed from a read-only replay. It works on a
finished run or one being written; Ctrl-C stops it. It listens on 127.0.0.1 only; `--host 0.0.0.0` opens it to other
devices on the same network (no authentication: use it on a network you trust).

`/` is the cockpit (French UI, keys 1 to 4 switch views, Escape closes a drawer, state kept in the browser). **Île** draws the overworld screens
seen by every run under the runs root with their captures, the ways taken (thicker when crossed more), deaths summed on the
screen an interior opens from, a star where each item was first gained and rings on the next leads; the side shows the
screens discovered, the 16x16 locator, discoveries over time and the Prochain card (the top open lead of the lineage that
holds the most items); a click on a screen shows its capture with where Link stood (heat), visits, runs and entities, and
opens the runs that last passed there; the play button replays the discovery day by day; a run's trace draws its path over
the screens. **Direct** (`#direct`, or `#direct/<id>` for a replay) shows the live frame,
at the shown frame the place as its battleship label and room id (`C16 (242/0)`; a house as `maison 163/16 · porte en C16 (242/0)`,
`entrée inconnue` when no door is known, the model's own name in grey), the open objective with who set it (Harnais, Modèle · menu, Modèle), its lead and
the model's long-term goal, the last play decision with who made it, the harness rule (as `Koholint::Deciders` names it, with the `rule` id the harness wrote in its tooltip, or the id alone where no family names it), its choice and cost, the menu a model call was offered (candidates, or skills and things on screen, the pick named; hover lists them), and the last
paid call when older (a click jumps to the next decision), a progress row (instruments and dungeons shown as not measured, items with their gain frame,
places, deaths, stuck events, stalls of 4000 frames without a new place, the model and harness shares of play frames, and the stages of
`tools/scoreboard/funnel.json` reached by then with their gap to the census median, `≤F` for an item only seen held), three lanes under the video
(who set the objective, who chose the playing skill, mechanics; a click on a segment seeks there), a stall lane and a census lane (the median of each stage over
the from-boot runs of the run's flow, or of the latest flow with 2 of them, min-max as a pale band, a stage fewer than 3 reference runs reached dotted and labelled `n=`; labels closer than 6 % of the strip share one; a live run reloads it each time its story grows) (when no run is being written in the watched folder, that is when its
`run.lock` is free, it says "Aucune partie en direct" and offers the latest replayable run of the runs root and the Runs drawer), hearts, held items, the minimap with the trail, the approximate frontier (dashed exit sides of a seen screen toward a screen the run never saw, side exits only
as said on screen: doors, caves and stairs not counted; blocked exits ignored; only the exits and the model's place names seen by the shown frame) and the objective's target ringed, a
scrubber with place, item, death and stuck marks (dragging it freezes the screen on that place's capture; a replay seeks), and
the objectives (consecutive attempts with one title folded into one line with ×N and the last outcome, a click unfolds
them), dialogues (pieces of one text merged), skills and the cost per place (top 8 by dollars since the fork: dollars, frames, model/harness decisions, deaths; a
click seeks to the first visit) up to that frame; its header links to the run's trace on the
island, its lineage on the metro and its debug page (`/live` or `/run/<id>`; the top bar's Legacy menu opens `/atlas` and `/live`). **Métro** draws the lineages that reached a checkpoint of `data/checkpoints.json`, a
first item gain or a new screen, against minutes of play: the furthest lineage as the main line, each fork leaving its
parent at its fork frame, checkpoints and first gains as stations, deaths at line ends and +N for the forks that reached
nothing new; a click on a line dims everything but its lineage and shows its card (minutes, new screens, cumulated cost,
items, Direct, trace on the island); the play button rolls Link along the main line. **Machines** lists the koholint
processes running on the computer (`run`, `resume`, `fork`, `branch`, `watch`): type, run, flow, the last frame of its trace,
frames per second between two refreshes, CPU, resident memory, elapsed time, a watcher's port, and Direct for a run of the
runs root; it refreshes every 3 s while the screen is shown, reads ps, lsof (the run's `run.lock`) and the run folder, and
never acts on a process. Five drawers open from the top bar: **Stalls** (each stall of the run shown in Direct, the spans `scoreboard diagnose` lists:
start and end, frames, dollars, model and harness decisions, the three harness rules that fired most, the screens; a click seeks to its start), **Tours**
(the `lap.json` of each runs root, newest first, below), and
**Runs** (the runs with a `summary.json`, searched by id, flow, tag, stop or star reason, starred only; a row opens Direct,
✎ stars it with a reason through `POST /star` and edits its notes through `POST /notes`), **Pistes** (every lead, open
first then by importance, with its reading and where it was read) and **Personnes** (the texts read, by speaker or, without
a name, by the screen they were heard on; one text read in several runs counts once). `/island.json`
(which also carries the metro lines, leads and people), `/story.json[?run=<id>]`, `/census.json[?run=<id>]` and `/laps.json` feed it, each cached by trace mtime and size; the island is rebuilt at most every 30 s.
Each run's digest is also kept on disk in the first runs root's `.cache/digests/` (keyed by run path, so roots never collide) and the last island in `.cache/island.json`: `/island.json`
answers with the last island at once and rebuilds a stale one in the background; with none yet it waits 2 s, then answers 202
with `{ building, done, total }` and the page shows the progress and asks again; a page with no answer after 20 s offers to retry.
Delete `.cache/` to force a rebuild.
The atlas digest of each run adds `parent` (the parent run's id), `held` (the items held at its last gain) and, per place,
`heat`: 80 counts, one per playfield cell (10 columns by 8 rows), of the times Link entered that cell there in the run's own events.

The run page moved to `/live`. Every older page has the same top bar (Cockpit, Live, Runs, Atlas, Compare once two runs are picked on `/runs`, the current run, a replay badge).
The live page and a replay share one layout, in equal columns on a desktop and one column on a phone: the game screen
with the mode badge (phase and mode name from the last perception; `unknown_mode` notables and `stuck_boot` or
`unknown_mode_stuck` stops raise a red alert), the activity banner and the grid toggle; the objective, goal and plan; the
reasoning and the event feed; the leads; the dialogues (with the person's state when the text came from a `talk_to`:
which talk it was, new text or not, and for the latest one exhausted or worth retrying); a timeline of the whole run (places, objectives, agent calls coloured by skill,
dialogues, leads, explore stops, notables, stop; clustered past 300 markers; a click seeks a replay, or scrolls the
feed live); the world map of the places seen up to the shown frame (overworld screens on the 16-wide `room_id` grid,
interiors and other places in a lane below, under the overworld screen they were entered from, kinds from
`data/place_kinds.json`; visit order, exits taken, the current place, known cells, people and leads; a click shows
that place's belief grid, and its screenshot at 3x with a checkbox that overlays the belief grid; places with a screenshot show it as their node); and, folded at the bottom, the run header with a
notes box. The map, timeline and stats are derived from the trace and cached by the shown frame.

### Laps (`lap.json`)

A thread that runs a lap writes `lap.json` in its runs folder (`~/.capy/work/runs/<code>/lap.json`, beside its runs); the Tours drawer reads it from every runs
root and the viewer computes each arm's numbers from the arm's trace (frames since the fork, dollars, new places, deaths, last funnel stage, model share of play
decisions; `≤` marks a stage the fork inherited from its parent), never from the file. Fields: `pr` (`owner/repo#N`, or null before the PR exists), `criterion` (`file`, a path inside that folder, and `sha256`,
its hash when the lap was set: the drawer says whether the file still matches), `arms` (a list of `run`, a run id, and `role`, such as `baseline` or
`candidate`; optional `ref`), `verdict` (`open`, `adopted`, `rejected`, `inconclusive`, or another word); optional `lap`, `thread`, `hypothesis`, `report`.
A file missing a field is listed with every error named.

```json
{ "lap": 28, "thread": "KOHO-235", "pr": "kaderate/koholint#164",
  "criterion": { "file": "criterion.md", "sha256": "5f99…" },
  "arms": [ { "run": "20261202-120000-a1b2", "role": "baseline" }, { "run": "20261202-120001-c3d4", "role": "candidate" } ],
  "verdict": "open" }
```

### Past runs

`watch` also explores the runs under `--runs-root DIR` (default: the watched run's parent directory when it holds other
runs, else `runs`). Repeat the option to add roots, and quote a glob to take every match, read again at each refresh so a new one
shows up without a restart: `--runs-root ~/.capy/work/atlas-root --runs-root '~/.capy/work/runs/*'`. A run id found in several roots is
the first root's, and the cache dir sits in the first root (the directory before the glob for a glob). Routes besides `/`, `/frame.png` and `/state.json` (each JSON route takes `?run=<id>` for a past
run and serves the watched run without it; `/live` is the watched run's page):

| Route | What it does |
|---|---|
| `/runs`, `/runs.json` | Table of runs with a `summary.json`: sort by column; filter by minimum milestone, maximum dollars, tag, starred only; `$/call` and `free` (decisions not made by Claude); pick two runs to compare |
| `/atlas`, `/atlas.json` | The atlas of every run under the runs root (the `atlas` command under Run storage): the 16x16 overworld map labelled A-P by 1-16, each seen screen with its screenshot and marks (a person with no talk_to try, deaths, puzzle, interior), a click shows its card (first visit, visits, deaths, entities seen, talk_to tries and answers, people and unknown types with no try, ways taken, interiors, items, puzzles, the names that a text read there carries, the texts read with run and frame); interiors below, by the screen they open from; then the leads (one per quote: status, importance, the model's reading, where and when first read, runs, objectives achieved over tried) and progress per flow (runs, frames, cost, the screens, interiors, texts, leads and items reached first from each fork frame, cost per new screen; what a fork whose parent is not read holds from before its fork frame is a separate row with no cost), then the measured facts of `data/`, one folded table per file with each entry's status (and nested confidences), checks (for a capability, derived: its success places), provenance and note; a file that does not parse shows its error |
| `/direct.json` | Whether the watched run is being written (`live`, its `run.lock` is held), its id and the latest replayable run of the runs root |
| `/machines.json` | The koholint processes of the computer as listed on Machines, with `open` the run id when it is under the runs root |
| `/run/<id>` | The live page as a read-only replay of that run, from boot; `/frame.png?run=<id>` and `/state.json?run=<id>` serve it |
| `/control?run=<id>&speed=1\|4\|16`, `&pause=0\|1` and `&seek=<frame>` | Drive a replay; `seek` restores the nearest keyframe at or before the frame (or replays from boot) and steps to it |
| `/screens/<room>-<map>.png[?run=<id>]` | The screenshot taken the first time the run played that place (`runs/<id>/screens/`; 404 when missing; cached 30 s) |
| `/map.json`, `/timeline.json`, `/cockpit.json`, `/header.json` | World map, run timeline, the cockpit data of the page (KPIs, health, HUD, objective and offered candidates, reasoning, symptoms, place card, interiors, leads, dialogues by person), run header and notes |
| `/compare/<a>/<b>`, `/compare.json?a=&b=` | Summaries, usage and cost by skill side by side with differing fields marked, and the first frame at which each run reached each milestone and place |
| `POST /star?run=<id>` (form body `why=...`) | Same as `bin/koholint star`; the `Host` header must name the viewer itself and an `Origin` header, if sent, must match |
| `POST /notes?run=<id>` (form body `text=...`) | Writes `runs/<id>/notes.md` (at most 8 KB, no control characters but newlines and tabs; empty text deletes it), same origin check; only for runs under the runs root |

At most 3 replays are kept (least recently used evicted, idle ones dropped after 5 minutes); a replay advances only while
a page has asked for it in the last 15 s, and the watched run is replayed only while a page shows it in Direct. An evicted replay answers
410 until its page is reloaded; a run that cannot be replayed answers 404 or 422. Run ids are plain names directly
under the runs root (`[A-Za-z0-9_.-]`, no leading dot, no `..`); anything else is a 404.

## Run storage

Every finished run is kept in git as a light bundle under `runs/<id>/` (tens to a few hundred KB): `manifest.json` (with `tag`,
`harness_sha`, `prompts_sha`, `harness_dirty` (the SHA-256 of `git diff HEAD` when the run started on a tree with uncommitted changes, else false), `model`), `inputs.log`, `trace.jsonl.gz`, `world.json`, `suggestions.md`, `summary.json`
(written by the engine at every stop), `star.json` when starred and `notes.md` when the owner wrote notes in the viewer, and `screens/<room>-<map>.png` (one 160x144 screenshot per place, about 3-8 KB each, taken by the engine 20 frames after the place became playable and ready). `prune-heavy` keeps `screens/`. `summary.json` (its `v` is `Summary::VERSION`) holds the manifest's `flow_version`, `tag`, `harness_sha`, `prompts_sha`, `model`, `autopilot` and `capabilities`, the frames, dollars, calls and latency, `highest_milestone`, `milestones` (one `{name, frame}` per first gain of an item or of one of its forms, named from the current `data/items.json`) and `held` (the items held at the last perceived state; `docs/runs/index.md` shows both), `objectives`, `stop_reason`, `symptoms` (`left_with_unexhausted_people` with its evidence: `frame`, `place`, `people`), `cost_by_skill` (model calls and dollars per skill), `decisions_by_agent` (free decisions included), `capability_uses`, `puzzles` and `usage` (goal changes, leads by importance, rejected leads, objectives by kind, `because` uses, talks, talks to a known target, dialogues, `not_ready_frames` waited by the readiness gate, `not_ready_waits` longer than 5 frames, `deaths`, `damage_events`, `stuck_events`, `frontier_first` firings, `chests_opened`, `rupees`, `autopilot_decisions` and `chain_max`, the longest run of consecutive autopilot decisions). `prompts/`, `keyframes/`, `save/`, `video/`,
`activity.json`, `run.lock` and the plain `trace.jsonl` are gitignored: saves and keyframes are derivable by replay.

| Command | Effect |
|---|---|
| `archive [--from DIR] [--root DIR] [--commit] [--full]` | Imports finished runs from `--from` (light bundle only, refreshed when the source changed, e.g. after a resume or a star; the source is never modified), gzips the trace, writes a missing or outdated (`v` below the current version) `summary.json`, regenerates `docs/runs/index.md`. `--commit` makes one commit (`Archive runs A..B`); `--full` also force-adds `prompts/`. Idempotent. Runs without a final `stop` event or with a live lock are skipped |
| `star <run_dir> "why"` | Marks a run worth keeping (`star.json`, `summary.json` `starred`); `prune-heavy` never deletes a starred run. Run `archive --commit` afterwards to record it in git |
| `souvenirs [--root DIR]...` | Rebuilds `data/souvenirs.json` from the archived bundles (default `runs`) and prints how many texts and runs it holds; see Souvenirs above |
| `atlas [--root DIR]...` | Merges what every run under the roots (default `runs`; repeat `--root` to add `~/Code/koholint/runs`) observed, per place, and the facts of `data/`, and writes `tmp/atlas.json`; prints the totals. Cost, calls and frames count each fork from its fork frame; places too when its parent is read. A root with no run is an error. Read-only: it never writes in a run directory. `watch` shows the same atlas at `/atlas` for its runs root |
| `check-leads <run_dir>...` | Validator over the `lead` events of each run (`lead_check.rb`): lists every lead whose claim or `where` names a catalogued item (`data/items.json`, name or `aliases`) that no text read so far (dialogue texts and the lead's quote) names and that Link did not hold by then (A, B, inventory, or the item's milestone), i.e. a name taken from general knowledge of the game; exits 1 when it finds any. It then lists every sentence read (3 words or more, once per run) that no lead quotes whole and no low lead dismisses, and counts quoted, dismissed and dropped ones (report only). `test/lead_check_test.rb` runs it on the committed bundle `runs/20261111-194737-9ba1` |
| `check-pickups <run_dir>...` | Validator over the `item_gained` events of each run (`pickup_check.rb`): lists every gain with its place, frame and held set, groups them by item, names the lineage each run measures from (a fork's parent run, a resumed run's checkpoint), and says which confidence `data/items.json` may claim for that item's `pickups` fact: `observed` inside one lineage, `verified` from 2 with the same held set, `verified_count` counting lineages, since two runs of one checkpoint measure the same thing once. Exits 1 when the data claims more than the runs measured |
| `prune-heavy [--keep N] [--yes]` | Deletes `prompts/` and `keyframes/` of unstarred runs older than the N most recent (default 5); without `--yes` it only lists them |

`resume` and `fork` on an archived run decompress the trace back to `trace.jsonl` (archive again after the stop);
`fork` rebuilds missing saves by replay, checked against their `sav_sha256`.
