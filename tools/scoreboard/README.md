# Koholint scoreboard

A scripted measurement of how far the agent gets and what it costs, kept in the repo. The goal it measures against is the eight instruments; until a run collects any, the leading indicators (key items, places seen, milestone) carry the signal. Run from the repository root; each command is one subcommand of `tools/scoreboard/scoreboard.rb`.

| command | what it does | spends |
|---|---|---|
| `ruby tools/scoreboard/scoreboard.rb measure RUN_DIR... [--json]` | the numbers below, from run folders | nothing |
| `ruby tools/scoreboard/scoreboard.rb run [--budget USD] [--daily-cap USD] [--from boot\|CHECKPOINT]...` | the standard daily run, appended to the history | up to `--budget` in total (default 4.00) |
| `ruby tools/scoreboard/scoreboard.rb diagnose RUN_DIR... [--json]` | each stall with its cost and class, ranked by dollars | nothing |
| `ruby tools/scoreboard/scoreboard.rb needs RUN_DIR... [--json]` | each need of the needs ledger rebuilt from the trace: opened, offered, taken, closed | nothing |
| `ruby tools/scoreboard/scoreboard.rb funnel [--forks] [--json]` | the frame each run first reached each stage of `funnel.json`, per flow | nothing |
| `ruby tools/scoreboard/scoreboard.rb pair RUN_DIR --at-frame N --max-dollars USD [--forks N] [--variant REF]` | the candidate forked at a stall's start against a baseline | up to `--max-dollars` per fork |
| `ruby tools/scoreboard/scoreboard.rb debt [--window N] [--last N]` | the pit index | nothing |
| `ruby tools/scoreboard/scoreboard.rb alert` | exit 1 and the reasons when a guardrail trips | nothing |
| `ruby tools/scoreboard/scoreboard.rb bank [--json] [--only ID]...` | the memory and harness rebuilt at each stall state of the bank | nothing |
| `ruby tools/scoreboard/scoreboard.rb bank choose --max-dollars USD [--samples N] [--model NAME] [--only ID]... [--sheet] [--atlas]` | the model asked again at each stall state, each answer scored | up to `--max-dollars` in total |

`measure`, `funnel`, `debt` and `alert` read run folders under `--runs-root` (repeatable, globs allowed; default `~/.capy/work/atlas-root` and `~/.capy/work/runs/*`). They need no ROM, no emulator and no model. `test/scoreboard_test.rb` needs none either.

## measure

Per run, from `trace.jsonl` and `manifest.json` (and `summary.json` when it records instruments):

- **progress vector** (the whole run, inherited prefix included): `instruments` 0-8 (null: the engine records none yet), `dungeons` entered (null: `data/place_kinds.json` lists no dungeon map yet), `dungeon_keys` (per dungeon entered, whether a key item was gained there: an optional milestone, null while no dungeon is catalogued, `false` for a dungeon with no key, and only from `item_gained` events of items that `data/items.json` names like a key), `key_items` held at the end (id and name from `data/items.json`; a `?` marks a name not verified), `places_seen`, `highest_milestone`.
- **cost** (the run's own segment, frames from its fork frame on): `usd`, model `calls`, `calls_per_1000f`, `calls_at_one_heart` (8 hp or less).
- `deaths_per_1000f`, `new_places` (new to the run's own prefix) and `new_places_per_usd`.
- `stalls`: spans of 4000 frames or more with no new place, and the longest span, counted from the run's second place (the intro before it is not a stall) or from the fork frame.
- `rules`: how many decisions each harness rule family answered, by the decision's justification (`Koholint::Deciders::FAMILIES` in lib/koholint/deciders.rb, shared with the viewer; plain engine mechanics and the model's own choices are not counted).

## needs

Per run, each need of the needs ledger (flow-129) rebuilt from `trace.jsonl` with the play code (`Koholint::Needs`), so it reads any old trace. The talk log is replayed after each run of `dialogue` events and each `use_item`: a need is `opened` at the frame `Needs.open` first lists it and `closed` when it leaves the list (`outcome` `given` when that person took the item, else `new_text`). `offered` is the first `decision` whose options carry its candidate `need-R-M-tT-iI`; `taken` lists the objectives started with that candidate (`frame`, `objective`, `autopilot`, and the objective's terminal status as `outcome`). A need still open after `Needs::TRIES` takes reads `tries`; otherwise `open`. Fields per row: `run`, `place`, `label`, `person` (entity type), `item`, `name`, `form`, `quote`, `opened`, `offered`, `taken`, `closed`, `outcome`.

## funnel

Every run folder under the runs roots, read by string scans of its trace (the scan and the per-flow summary are `Koholint::Funnel` in `lib/koholint/funnel.rb`, which the viewer's census uses too) (about 4 s for the 658 runs on the Mac on 2026-12-02). `funnel.json` (here, not in `data/`, which holds game facts) lists the stages in order; each has an `id`, a column `label`, a `kind` and a `source` (its provenance), and `Funnel.load` refuses the file with every error named. A stage is reached at the frame of its first matching event:

| kind | fields | event |
|---|---|---|
| `place` | `place` [room, map] | an entry into the place (a `place_card`, or a perception in play mode, as `measure` counts places, on a change of place), so with `after` a revisit counts |
| `walked` | `place`, `rows` | an action whose `from`, `to` or `crossed` cells (crossed only when it starts there) lie on those rows of that place |
| `item` | `item`, or `except` [ids] | an `item_gained` of that item, or of any item not listed. With `item`, when no gain is in the trace (an old lineage's prefix may lack it) but the item shows held (an `item_gained` `held` list, a perception's A, B or inventory slots), the stage reads `<=F`, F the first frame it shows held: an upper bound, counted as reached, left out of the median, and used as the frame for the stages after it |
| `new_place` | `after` | the first place first seen after that stage |
| `dungeon` | | the first entry into a map `data/place_kinds.json` catalogues as `dungeon`; `n/a` while none is catalogued (today) |

Any stage may carry `after`, an earlier stage: it is then reached only at or after that stage's frame, and never while that stage is not. `places_at` gives the frames at which the places seen are counted (`-` for a run that ended before).

The output is one table per flow over its from-boot runs (a fork inherits its parent's stages): runs, median frames and dollars, per stage the runs that reached it over the runs and the median frame of those, and the median places at each frame with the number of runs that got there in brackets; then one row per from-boot run (`--forks` adds the forks, `from` naming the parent and frame), `none` for a stage not reached, an `except` item stage followed by the item id. Dollars are the run's own decisions. On the from-zero runs of KOHO-222 and KOHO-225 every frame equals the one those reports give by hand.

A last pair of tables gives the model share, per flow (summed over its from-boot runs) and per run (a fork's own segment): `n`, the number of play decisions, then the percent of play decisions and of play frames decided by the model, a harness rule and a harness answer that replaces the model's (`model/harness/replacement`), and the percent of objectives started by the model (a menu choice or its own words) against the autopilot (`model/harness`). Each decision is classed as reports/qui-joue.md does: `agent` `claude` is the model unless the justification says it `replaces the model's` choice; the `mechanic` families of `Koholint::Deciders::FAMILIES` (lib/koholint/deciders.rb, shared with the viewer: dialogue advance, locked wait, boot script, game over continue, screen settle) and failed calls (`fallback`) are left out; every other answer is the harness. A decision drives the frames up to the next decision. A run with no model call reads `-`: the other agents (`walk_and_talk` of flows 42-54, `attack_replay`, `attack_demo`, `learner`, `probe`) are scripts, not play. Harness answers that no family names (`other harness text`) still count as harness, and their number is printed under the flow table so a new wait does not pass as play unseen. On held-a, conf-m, conf-q and conf-r every count equals that report's.

What the share does not capture: a menu choice counts as the model's although the harness builds and words the menu; a model `explore` counts as the model's play although code computes the path and the frontier cell, so the share says who was asked, not who found the way; a harness answer that follows the model's own objective (`follow the objective target`) counts as harness, and the frames spent under a harness objective are not shown; mechanical decisions and the frames they drive (23-39 % of all frames in qui-joue's runs) are left out, so a play decision followed by a scene wait loses those frames; failed calls are dropped, and the frames of a fork before its first decision count for nobody. A gate stub logs its answers as `agent` `claude` (`stub`), so a stub fork reads as the model.

Moving `screen settle` (`<mode>: waiting for the screen`) out of the rule families changed `measure`'s `rules` for 20 older runs (139 decisions, all leaving `other harness text`); progress, cost and stalls are unchanged.

## diagnose

One row per stall of `measure` (a span of 4000 frames or more with no new place, from the second place or the fork frame), ranked by dollars: its frames, the dollars and model calls of its decisions (both ends included), the screens it stayed on (battleship labels, interiors as `room/map`), the rule families that answered, and a class. The class comes from `Diagnose::TEMPLATES`, tried in order:

| class | template |
|---|---|
| `override` | one harness rule family answered more decisions than the model |
| `skill` | a skill was refused 3 times or more (an action stopped `refused`) |
| `direction` | the model chose and an objective aimed at a place or a cell was open during the stall |

`direction` is the residual class, a template and not a diagnosis: almost every stall of a model run has a place objective open, so it is what remains once no rule dominated and nothing was refused (362 of 376 stalls over the 604 run folders under the default runs roots on 2026-11-27). A stall no template fits is `unclassified`, with its evidence. `model`, `fact` and `perception` have no template yet; a person may still write them into the registry. A table of frames, share and dollars per class follows. No model is called. On the six runs of the self-improvement spec (6913, b32c, 944a, 3d74, 391b, 27ab) it gives `override` 25,845 frames and 14.91 USD, `direction` 20,725 and 1.75, `skill` 4,685 and 1.47 (the spec rounded the last to 1.48).

## pair

Forks `RUN_DIR` at `--at-frame` (a stall's start from `diagnose`) `--forks` times (default 2) and resumes each with `--max-dollars` under the supervisor of `run`, at most 2 at a time, under `--root`. The candidate is this checkout; the baseline is the parent's own recorded segment from the same frame, cut at the same dollar horizon (at the parent's decision that brought its spend from that frame to `--max-dollars`, as the soft cap would stop a fork). With `--variant REF`, the candidate is that git ref, checked out in a throwaway worktree under `tmp/pair/` (removed at the end, `.env` copied in), and this checkout plays as many baseline forks. It prints the cap (forks x arms x `--max-dollars`) before spending; like `run`'s, the cap is soft: each fork stops after the call that crosses it, so it can overshoot by one call. It refuses without `--max-dollars` or over the daily cap, then prints a row per arm and run (`from`, `frames`, `usd`, `calls`, `new_places`, `longest_stall`, the trial numbers of the registry; a fork that failed shows its error and the others go on). The tags `pair-<run>-<frame>-<arm>-<k>` also suit `koholint ab-report`, but it counts places differently: a place the parent reached after the fork frame is known to it when the parent is under the same root, new to `pair`. It appends a line of `kind` `pair` with the forks' `usd` to the history, also when a fork fails, so the next daily cap counts it (`alert` and `debt` skip such lines: no primary run, no runs). It judges nothing.

## bank

`data/stall_states.json` freezes decision states inside the stalls of diagnose: each entry has exactly `id`, `run` (the run folder's id), `lineage` (the from-boot run it descends from), `frame` and `point` (a model `choose_objective` or `choose_skill` decision at that frame, whose prompt the run recorded with no image), `place` and `screen` (its battleship label), `class` (the stall's diagnose class), `stall` (`from`, `to`) and `source`. `Bank.load` validates the fields, the label and the frame; `bank` also checks that every entry resolves to that decision line of its trace, in that place, with its prompt file, and refuses otherwise. A lap judges a candidate on the bank before any fork: `bank` costs nothing and takes seconds, `bank choose` about 5 USD for 3 samples of every state (51 states).

`bank` rebuilds the policy's memory from the trace events before the decision (less the objective and goal its answer wrote) under this checkout and prints per state: the places reachable over known crossings, the places with untried work, a route probe (the nearest place with untried work, outside the loop when a loop hint is pending), the chain (the policy's own decision chain run at the state with the open objective and a fresh autopilot, stopped where it would call the model: `model`, or the harness answer that came first) and the candidate ids the menu would hold. Session state the trace does not keep (autopilot holds and fight memories, hemmed probes, a dialogue in progress) starts empty. The current screen's own exits and things need its grid, which only an emulator replay has, so they are missing from the rebuilt menu; `--json` also gives the ids the recorded prompt listed.

`bank choose` refuses when today's history spend plus `--max-dollars` is above `--daily-cap` (as `run` and `pair`), prints the cap, sends each state's recorded prompt with this checkout's system prompt and schema to the model `--samples` times (default 3, model `sonnet`, 6 calls at a time), stops starting calls once `--max-dollars` is spent (soft: the calls in flight can pass it), prints one JSON line per answer and a summary per class, and appends a line of `kind` `bank` with its `usd` to the history. A candidate that changes the prompt itself needs the prompt rendered at the state, which this does not do, except `--sheet`: at a `choose_objective` state where no route reaches untried work it sets the whole-island sheet (`Context.island_block` over `ExploreLog#sheet` and the texts read, rebuilt from the events before the decision) before the finished objectives, where the policy renders it, and trims the prompt as `Context.build` does (the manual, then the oldest finished objectives and results). `--atlas` resolves an aim at a way the run never crossed (a side, a door, a `side-R-M-D` candidate): toward when an archived run under `--runs-root` crossed that way into a place this run had not entered before the state. Each answer is scored offline against the run's own trace, never shown to the model:

- **aim**: a place for `place-R-M`, a side for `exit-D` or `explore` with a direction (resolved to the place the run crossed into over that side, later crossings included), the door's place for `door-R-C`, the predicate's place for a free objective, the place of the route to untried work for `explore` with none, `unknown` for a side never crossed or a free `new_place` or `leave_place`, and the state's own place for anything else (people, signs, chests, other skills).
- **way out**: the places the run entered from the last time it stood on the state's place until the first place new to the run, that place included. **dead ends**: the other places it entered before that new place, or every place it entered afterwards when it found none.
- **score**: `toward` (+1) when the aim is on the way out, `dead` (-1) when it is a dead end, `neutral` (0) otherwise (the state's place, an unknown way, a place the run did not enter again). A class's mean is the average over its scored answers.

## The candidate registry

`data/improvements.json` lists the loop's candidates; `Improvements.load` validates it and `test/improvement_loop_test.rb` loads it. Each entry has exactly: `id` (lowercase words joined by dashes), `kind` (`fact`, `rule` or `skill`), `stall` (`run` id, `from` and `to` frames, `class` of diagnose), `status` (`proposed`, `testing`, `published`, `failed`), `change` (what the candidate does, one sentence), `trials` (each `run`, `arm` `baseline` or `candidate`, `from`, `frames`, `usd`, `calls`, `new_places`, `longest_stall`, as `pair` prints them), `verdict` (null until `published` or `failed`, then required) and `evidence`. `published` needs 2 candidate trials and a baseline trial. The atlas lists it with the other facts of `data/` (status, evidence, kind and change); no run reads it.

## run

Plays `--from boot` (default) and any `--from CHECKPOINT` of `data/checkpoints.json` (repeatable; a checkpoint is forked from its run, found under the runs roots, then resumed). `--budget` is the total for the invocation: each run gets `--max-dollars` of its share (`--budget` divided by the number of runs). The cap is soft: the engine stops after the call that crosses it, so a run overshoots by up to one call; the history line records the actual `usd` and the `overshoot` over the budget. It refuses to start when the history's spend of today plus `--budget` is above `--daily-cap` (default 20 USD). Runs play under `~/.capy/work/runs/scoreboard/` and runs with at most 2 emulator processes. A supervisor reads each trace as it grows and stops the run cleanly (SIGINT, as Ctrl-C) on 3 deaths (`--max-deaths`), on 6000 frames with no new place (`--stall`, counted once the run has seen its second place: the intro is not a stall; above the 3600-frame expiry of a harness objective plus the 1800 of a model's own place-naming objective, so either expiry shows in the trace) or after 4 hours of wall time (`--max-seconds`); a fork's counts start at its fork frame, not at its parent's prefix. A boot run whose folder does not appear within 20 s is killed, and SIGINT or SIGTERM on the scoreboard stops the runs it started (SIGINT to each, then it exits; `caffeinate` ends with its run). It appends one JSON line to `~/.capy/work/scoreboard/history.jsonl` (`--history FILE`; not the drive, not the repo): the date, flow, harness sha, decision-layer branch conditions, total dollars, the primary run's vector and rates, and every run's full measure. It spends real money: set `--budget` on purpose.

## debt

The pit index of the independent evaluation (KOHO-148), computed from git and the runs on disk: decision-layer branch conditions and their growth over the last `--window` flow versions (default 10, on `--ref`, default `origin/main`); the first gains of the paid runs of the window and the branch conditions added per gain; flow versions since the last paid run from boot; distinct fork points of the paid runs; new places per paid dollar; the rework rate (the share of function edits of the window that follow an earlier edit of the window); and the rule families that fired in none of the last `--last` scoreboard runs (empty until `run` has written the history). The alarm is branch conditions up 20% with no first gain in the window.

## alert

Exit 1, with a line per reason, when:

- the paid runs started today (run ids dated today) cost more than 20 USD;
- a paid run of today has `harness_dirty`;
- `deaths_per_1000f` or `calls_per_1000f` of the primary run rose by more than 50% and by at least 0.5 against the previous scoreboard line (history lines without a primary run are skipped);
- branch conditions rose 20% over two batches while no component of the primary run's progress vector gained.

A run's own cost comes from its trace: a fork's `summary.json` dollars include its parent's.
