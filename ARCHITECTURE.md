# Architecture

A map of Koholint v2: what each layer is, which files hold it, and how data moves. Change it in the same commit as a change
to a layer, a data flow or a run artifact. Keep it a map: how a skill or a harness rule behaves, flow by flow, belongs in
`docs/AGENT_SKILLS.md`; measured facts belong in `data/` with their provenance; history belongs in git (the long form of this file
is at 32d43b3). Design rationale: `docs/superpowers/specs/`. What remains: `ROADMAP.md`. Conventions: `AGENTS.md`.

## Principle

A deterministic engine plays Link's Awakening DX through the emu-gb emulator. It calls an agent only at **decision points**
and executes what the agent chose with deterministic **skills**. The agent knows the manual, the genre and how the game is
played, never a walkthrough: where to go is observed or read from in-game texts, and game facts are typed data with provenance.
The engine owns the loop, the budgets, the files of a run and the trace; agents never touch them.

```
            ┌────────────────────────── Engine (engine.rb) ───────────────────────────┐
 emulator ─▶│ Perception ─▶ Vision (grid, beliefs) ─▶ Policy.decide(decision point) ─▶ │
 (emu-gb)   │      ▲                                        │ choice                  │
            │      │                                        ▼                         │
            │      └──────── frames ◀──── Skill execution (goto, talk_to, press…) ────┤
            └──── Run (journal, trace, keyframes, saves, summary) ◀── Budget ─────────┘
```

## Layers

**Emulator and replay** — `emulator.rb` wraps emu-gb, headless and paused between engine steps. `input_log.rb` is the
append-only input journal; `replay.rb` rebuilds any state from boot; `keyframes.rb` and `canonical_save.rb` checkpoint it
(every 1800 frames, at the stop, on each `item_gained` and on each first ready frame in a new place; a fork that has to replay
keyframes the parent locally on the way and the frame before the fork, where the child resumes). Keyframes never feed
perception or decisions. `checkpoints.rb` and `data/checkpoints.json` name points of runs to branch from. The game is
deterministic, so *ROM + journal* is the whole run; time is the frame, and wall clock appears only in budgets, `pacer.rb` and
observability.

**Perception** — `perception.rb`, `addresses.rb`, `game_state.rb` and `data/addresses.json` read a typed `GameState` from RAM
(position, place, hp and pending damage, rupees, phase, items, readiness signals). Every address carries provenance and a
`verified_count`. `entities.rb` reads the 16 entity slots and the room object table and gives each a kind from
`data/entities.json` (`npc`, `enemy`, `creature`, `object`, `unknown`; objects: `sign`, `door`, `chest`, `stone`, …); an object id not listed there reads as an unknown cell,
so a door missing from it is only a frontier for explore and never a menu entry (object 227, the C7 cave entrance, until flow-133). A verified
`push` fact on an object (a stone's hold) or on a type (frames per cell for a creature that gives way to a walk with the shield raised)
makes its cell passable to goto and explore, and makes the moving skills keep pressing that long before they read blocked; the creatures
Link presses against (the cell ahead, or by pixels within a cell on his heading side) add their holds, since side by side they share one push.
A verified `pickup` fact on an npc type (the item id it gave) makes it an item lying on the ground: offered as `item-t<type>` and followed by touch,
also when a scene cut the walk: the model call that reads the scene's text keeps its reading, and its skill gives way to that touch.
`items.rb` and `data/items.json` name item ids, and the forms an id takes by a RAM field (id 12 is the mushroom, then the magic
powder once its count is positive); the engine's `ItemWatch` emits `item_gained` once per id and form. The engine also watches the room
objects every frame and emits `floor_gave_way` when a crumbling floor object turns into a hole; the skills see that object as
crumbling only in places where this was seen. `footing.rb` reads the game's crumble timer for the cell under Link's foot point,
and `Skills::Execution` steps every skill off that cell before it gives way, onto floor the grid reads walkable or another crumbling cell. The probes under `lib/koholint/probes/`
(`bin/koholint census …`) measure these files on throwaway copies; they are the only code that writes RAM.

**Game modes** — `modes.rb` and `data/modes.json` catalogue the game's screens by their mode tuple, each with the engine
phase it routes to (`boot`, `loading`, `playing`, `locked`, `dialogue`, `cutscene`, `menu`, `map`, `save`, `game_over` or
`unknown`), its inputs, options and provenance. `GameState#phase` resolves it; an unknown tuple emits one `notable`.

**Readiness gate** — `readiness.rb`: in `playing` and `loading` Link is ready when the `ready` signals of the play mode hold
for 2 frames. Before each iteration the engine steps journalled empty frames until ready (recorded as `not_ready_frames`) and
stops with `not_ready_stuck` after `Engine::NOT_READY_STUCK_FRAMES` (limits table below). Skills are never interrupted mid-scroll; the next iteration waits.

**Place cards** — `place_card.rb`: on the first ready frame of each visit of a place, the engine emits a `place_card` (people,
enemies, creatures, unknown entities, signs, objects, doors, chests, exits) and, from the policy's `frontier_at`, a `frontier` snapshot: the nearest
places with sides not crossed yet as the whole-island sheet ranks them (`at`, `sides`, `hops`), at most 10. `world.json` `places` is built from these cards and
the talk log.

**Vision** (`vision/`) — what RAM does not give. `screen_vision` and `screen_snapshot` read the screen; `grid_builder` probes
neighbouring cells (the only place that snapshots and restores the emulator) and builds the collision `grid`, where a cell whose
room object is catalogued as a hole is a hole whatever its look, and a sprite that stays put becomes a static object unless a live entity
slot (an enemy or a creature catalogued as moving) owns it; `beliefs` and
`world` accumulate per-place knowledge; `capabilities` records what Link can do; `dialogue_shot` crops dialogue boxes for the
model. Unknown cells are unknown, not walls.

**Navigation and skills** — `geometry.rb` holds the cell grid, pixel offsets and the one direction vocabulary
(`DIRECTIONS`/`DELTAS`/`OPPOSITE`, `VERTICAL_FIRST` for the order some probes keep, `in_grid?`, `step`).
`navigation/planner.rb` plans shortest paths over known cells around danger, holes and doubtful edges; `navigation/threat.rb`
is the threat interface; `navigation/stones.rb` searches the pushes that open a cell in a room of sliding stones. `skills/` holds the deterministic skills behind `skills/registry.rb`: `walk`, `goto`, `step`,
`talk_to`, `attack`, `explore`, `touch` (harness only), `press`, `advance_dialogue`, `wait`, the screen skills of `screens.rb`,
`use_item` and `guard`, the `shielded` wrapper, `clearing` (operational capabilities used by the moving skills) and
`composite` (learned capabilities). Every skill reports how it stopped (`done`, `blocked`, `no_path`, …).
`explore_log.rb` keeps per place what explore walked, the exits and doors tried and their destinations, surveys and the exit
graph, and cuts a way found unreachable from the landing Link entered by (dropped when Link leaves a room where a stone was pushed); `ledger.rb` counts blocked edges, `triggers.rb` forbids inputs that re-fire a scripted event, `talk_log.rb` remembers
what each person and sign said and which items were handed over where, `healers.rb` finds the places where a talk raised Link's hp and the largest hit measured, `hurts.rb` makes a type an enemy at its hit from the `hurts` facts of data/entities.json and the `hurt` notables of the lineage (the thing nearest Link when he lost hp), `revisit.rb` drives the harness's own talks to people, signs and chests, and `dialogues.rb`
stitches dialogue pages into texts. Their behaviour per flow is in `docs/AGENT_SKILLS.md`.

**Exit graph and puzzles** (`explore_log.rb`) — every crossing is an observation `(place, way) -> place`. A first crossing that
contradicts its hypothesis (the assumed way back, or the neighbouring screen from `data/geometry.json`) raises a `puzzle`
event; a second destination through the same way is a contradiction. Explore reads the same neighbouring screen to rank a place's untried
exits: one onto a screen the log already knows comes after the work toward an unseen one, and while a side onto an unseen screen has no
reachable exit yet, explore reads the frontier before taking any exit (each firing is traced as a `frontier_first` notable).
Routing reads it too: among places with untried work at the same hop distance, a route with no goal takes one whose untried side opens
onto an unseen screen (`ExploreLog#fresh?`), and exits onto known screens wait behind such a place one hop away unless Link entered
from it.

**Exit bench** (offline, `bench.rb`, `exits.rb`, `data/exits.json`) — `koholint bench exits` forks a run at each visit of a
puzzle place and measures each way with a `Bench::ExitTrial` policy and no model call. Trials keep their context and lineage;
`verified` needs agreeing trials from 2 root lineages. Measured edges fill only ways a run never crossed and join the exits
digest.

**Capability learning** (offline, `learn.rb`, `capabilities.rb`, `skills/composite.rb`, `data/capabilities.json`) —
`koholint learn` proposes uncatalogued room objects that blocked Link, tries each held item on them in forks with a
`Learn::Trial` policy, and records hypotheses that become `validated` after successes in 2 places. `koholint capability
publish|retire` moves an entry to or from `operational`, which changes the capabilities digest; operational entries become
`Composite` skills offered while their object is on screen and their item held.

**Souvenirs** (offline build, `souvenirs.rb`, `data/souvenirs.json`) — `koholint souvenirs` rebuilds from the sealed bundles
only the texts people said through a talk, each with the first sighting per run (run, frame, items the reader held), every run counted
from its fork frame; a test keeps the committed file equal to a rebuild. Each run records in its manifest the cutoff of what it may
remember (sightings in runs created before its parent, outside its parent's sibling arms and their forks) and its digest; the agent policy
receives those texts, and `candidates.rb` turns one naming a held item into a souvenir candidate. Souvenirs never count as texts read.

**Decision points and policies** — `decision.rb` defines the points (`choose_objective`, `choose_skill`, `move`, macros) with
their output schema and validation; `DecisionPoint.harness_choice` builds every answer the harness gives in place of the model.
Every policy inherits the no-op hooks of `policies/base.rb` (`observe`, `prepare`, `decision_point_for`, `after_action`,
`note_card`, `offered_candidates`, `offered_skills`, `frontier_at`, `cancel`), so the engine calls them without probing. A `decision` carries
the menu offered: the candidates of a `choose_objective`, and for a model `choose_skill` the skills (`skill-<name>`, `picked`) and the lines of
"Things on screen" of its prompt (`thing-N`, at most 12). Every harness answer of `Delegated#decide_with` (and the boot script) carries a
`rule` id named at the branch that gave it (26 ids: `zero_cap`, `loop_break`, `autopilot_fight`, `autopilot_explore`, `revisit`, `pickup_follow`...);
the viewer labels a decision with the `Koholint::Deciders` family, the id in its tooltip, and the id alone where no family names it. A
model `choose_skill` menu marks the model's own pick even when the harness replaced it. The place card's frontier is read before `decide`
sets that step's exit context and bench, so at a context change its `hops` use the previous step's: a trace field only, play never reads it.
- `policies/delegated.rb` is the agent policy. Its memory is rebuilt from the trace in one object,
  `Policies::Memory.from_events` (ledger, triggers, talk log, explore log, leads, place cards, loop and zero watches, and each gained item's name words
  read from its pickup text, `Items.pickup_names`, the candidates whose objective stalled and the `hurt` notables). Its
  concerns are mixed in from `policies/delegated/`: `dialogue.rb` (pages, sheets, cached readings), `waits.rb` (screens,
  locks, hemmed), `outcomes.rb` (what each result teaches the memory) and `guidance.rb` (loop breaks and zero caps, which aim only at places with untried work, objective
  follow-up, alerts). Before asking the model it lets the harness answer: screen waits, game over, dialogue advance, lock and
  settle waits, revisits, hemmed probes, loop breaks, zero caps, the explore autopilot (`autopilot.rb`, which also takes a
  visible heart below full health, fights on sight, only with the sword on A or B, through a `fight` hook in the skill context that explore checks every frame the enemies one strike or two
  verified strikes kill and the moving creatures a hit left in an enemy's slot; its fight memories live for the session, so a resume or a fork
  starts with none) and automatic
  objectives. An invalid answer falls back to a wait; the limits table below stops a run that keeps failing.
- `policies/start_game.rb` runs the intro and wraps the policy of every CLI run, forwarding the hooks to it.
- `policies/walk_and_talk.rb` is the deterministic baseline.
- `loop_watch.rb` and `zero_watch.rb` detect loops across places, and skills that keep ending at once or moves that walk no cell.

**Candidates** — `candidates.rb` builds the `choose_objective` menu: people, signs and unidentified things here, exits and
doors, chests, known places with untried work, people and signs of other places from their last card, unidentified things
seen still in one place, people who asked Link for something (`need` leads), people whose text named an item Link now holds
(`needs.rb`, from the talk log and the item names of `data/items.json`; taken once by the harness; `scoreboard needs` rebuilds them offline from a trace), places that leads point to, and souvenirs: a person whose
text in another branch names an item Link holds, in place of that person's own candidate. When no route reaches untried work it adds the sides of the whole-island sheet (`ExploreLog#sheet`:
the 12 nearest known places with a side never crossed or a way given up, routes ignored), listed in their own prompt block; a side picked
there is routed to with every cut lifted (`route(lift: true)`). Each candidate has an id, a label, a predicate and a `target`; an unknown id is a refusal.

**Objectives and leads** — `objectives.rb`: a short goal with a predicate the harness checks from memory (`leave_place`,
`reach_place`, `reach_cell`, `dialogue_closed`, `new_place`, `new_text`, …); the engine traces started, achieved, abandoned and
failed. A sign or chest objective ends on that sign's text or that chest open, an item lying on the ground (an entity with a verified `pickup` fact) on an item gained, never on another text met on the way. An objective with no measured progress (a place, a text or a shorter known route to its place, else a cell never walked) for 3600 frames is abandoned `stall`, and once Link has stood in its target's place only progress there counts; a place-naming one the model wrote itself, with no candidate, after 1800 frames without a place never visited. The agent's long-term `goal` is its own text. `leads.rb` holds claims the agent quotes from texts it read, with a status
derived from the objectives that followed them, and the place names; `lead_check.rb` drops a lead that names an item the text
does not (the walkthrough rule), withholds the claim of one naming a person, role or thing of `data/vocabulary.json` that no
text read names, and `koholint check-leads` audits traces for it.

**Agents** (`agents/`) — `context.rb` renders state for the model (grid map, neighbours, things on screen, goal, leads,
results, plan, and the whole-island sheet with the texts read in each place, `TalkLog#texts_in`), `prompts.rb` holds the system prompts, `claude_cli.rb` calls `claude -p` with a JSON schema and reports cost
and latency.

**Run storage** — `run.rb`: `runs/<id>/` holds `manifest.json` (flow version, ROM hash, harness sha and dirty flag, model,
autopilot, capabilities and exits digests, souvenirs cutoff and digest), `inputs.log`, `trace.jsonl` (events validated by `trace.rb`; a model `decision` under the autopilot carries `autopilot_hold`, a harness one its `rule`; the `notables` a skill's result returns are written as `notable` events after its `action`), `keyframes/`,
`save/`, `screens/` (one capture per place, observability only), `world.json` (`goal`, `leads`, `places`, `pickups`), `summary.json`
(written by `summary.rb` from the trace at every stop), `activity.json`, `suggestions.md`, `star.json` and `notes.md`; `prompts/` (what the agent saw at each decision, local only) and `run.lock` are not part of the run's content.
`budget.rb` enforces frames, minutes, dollars and steps. `archive.rb` keeps a light bundle per run in git. A run resumes only
with the same `flow_version`, ROM hash, capabilities digest, exits digest and souvenirs digest.

**Atlas** (`atlas.rb`) — what every run under one or more roots observed, merged per place, lead and flow, read only from what
the engine wrote; each fork counts from its fork frame. `Atlas.facts` lists every entry of the typed `data/` files with its status
and provenance. `koholint atlas` writes `tmp/atlas.json`; the viewer serves `/atlas`.

**Viewer** (`viewer.rb`, `viewer/`) — a small HTTP server. A `Follower` replays the watched run's journal and seeks by keyframe,
only while a page shows it (a `Registry` replay of a past run likewise only advances while asked for);
`Feed` and `Insights` derive status, feed, reasoning, objectives, leads, dialogues, recent skill calls, the world map and the cockpit from the trace
up to the shown frame; `page.html` draws them. `app.html` is the cockpit at `/`: `Island` merges the atlas of the runs root per screen
(captures, ways, deaths, heat, first gains, the open leads of the lineage holding the most items, the metro lines of the
lineages that reached something, every lead, the texts by voice) and `Story` reads one run as
frame-stamped objectives (with who set each: harness, model at the menu or model in its own words, and the lead behind it), goals, places
(battleship label, id, kind, the door a house was entered by, exit sides, the model's name for it), body, items, skills, play decisions (who, harness
rule, choice, cost), three lanes of who played (objective setter, skill chooser, mechanics), marks (new place, item, death, stuck, stall) and merged
dialogues; both are cached by trace mtime and size. Who decided comes from `lib/koholint/deciders.rb`, the classifier the scoreboard uses too.
`Census` sets a run beside the from-boot runs of its flow (else of the latest flow with at least 2): the funnel stages it reached against their medians,
with `Koholint::Funnel` (`lib/koholint/funnel.rb`, the per-run scan and per-flow summary that `tools/scoreboard/funnel.rb` prints), each run's result kept under
`.cache/census/` by trace mtime and size; it also reads the `lap.json` a lap thread leaves in its runs folder (PR, criterion file and its sha256, arms, verdict)
and measures every arm from its own trace, never from the file. Cost per place and the stall list are computed in the page from the story.
`DigestCache` keeps each run's atlas digest on disk under the first runs root's `.cache/digests/` (JSON, keyed by run path, trace mtime and size, and a hash of `lib/koholint/**/*.rb` and `data/*.json`) and the last
island in `.cache/island.json` (same hash; digests of deleted runs are pruned; a failed rebuild keeps the last island and is retried after 30 s), so a restart serves the last island at once and rebuilds it in the
background. `Explorer` takes a list of runs roots, each a directory or a glob expanded at every read, and merges their runs (the first root wins a duplicate id; the atlas already takes several roots). `Machines` lists the koholint processes of the computer (ps, the `run.lock` each holds per lsof, the trace tail). It never
writes game state; it writes only `star.json`, `summary.json`'s `starred`, `notes.md` and the first runs root's `.cache/`.

**CLI** — `cli.rb`, `bin/koholint`: `run`, `resume`, `fork`, `branch`, `verify`, `summary`, `watch`, `archive`, `star`,
`prune-heavy`, `atlas`, `souvenirs`, `census`, `ab-plan` and `ab-report` (`ab.rb`), `check-leads`, `check-pickups`, `learn`, `capability` and
`bench exits`. `docs/OPERATING.md` documents each.

**Measurement tools** (`tools/`, offline, outside `lib/`) — `tools/gates/` forks each checkpoint run of `gates.json`, plays it for 12000 frames with a stub in place of the model and compares five numbers (calls, calls at 8 hp or less, hp lost, deaths, first delivery) with `tools/gates/expected.json` for the current `FLOW_VERSION`; `test/gates_test.rb` fails while a flow has no numbers. `tools/scoreboard/` measures how far a run got and what it cost (progress vector, rates, harness rules fired), plays the standard run within a daily dollar cap, computes the pit index and alerts on the guardrails. Who made each decision (model, harness rule, replacement, mechanic, failed call) is `Koholint::Deciders` in `lib/`, shared with the viewer. `funnel.rb` (its per-run scan and per-flow summary are `Koholint::Funnel` in `lib/`, shared with the viewer census) reads every run under the runs roots in seconds and gives, per run and per flow (from-boot runs only), the first frame of each stage of `tools/scoreboard/funnel.json` (place, walked cells, item, first new place after a stage, dungeon map), each with its provenance and validated on load, plus places seen at fixed frames and dollars, and the model share (percent of play decisions, play frames and objectives decided by the model, the harness or a harness replacement of the model's choice). `needs.rb` rebuilds each need of a run (opened, offered, taken, closed) from its trace with the play code. The improvement loop's tools sit there too: `diagnose.rb` gives each stall of Measure a class (direction, override, skill...) from plain templates and ranks the stalls by dollars, `pair.rb` forks a run at a stall's start and resumes the candidate in 2 or 3 capped forks against a baseline, and `improvements.rb` validates `data/improvements.json`, the registry of candidates with the stall each targets, its trials and verdict. `bank.rb` is the offline decision bench over `data/stall_states.json`, model decisions frozen inside stalls of archived runs (run, frame, screen, class), each checked to resolve to its trace line: `bank` rebuilds the policy's memory from the trace before each decision under the current code and prints the reachable places, the untried work, a route probe, the policy's own decision chain stopped where it would call the model, and the menu, at no cost; `bank choose` sends each state's recorded prompt to the model a few times and scores every answer against the run's own way out of the stall. None of them changes how a run plays. Their commands and fields are in their READMEs.

## Loops

| Loop | Where | What drives it |
|---|---|---|
| Frames | `engine.rb` | readiness wait, then perception, decision, skill frames; the budget is checked after every frame |
| Skill | `skills/` | one input per frame until the skill reports how it stopped (`done`, `blocked`, `no_path`, …) |
| Decision | `policies/delegated.rb` (`decide_with`) | the harness answers first, in a fixed order; otherwise the model, validated, with a deterministic fallback |
| Objectives | `objectives.rb` | started, achieved, abandoned or failed from a predicate the harness checks; an objective without progress is abandoned (limits below) |
| Exploration | `skills/explore.rb`, `explore_log.rb` | frontier, exits and routes over the places walked; the exit graph raises `puzzle` events |
| Dialogue | `policies/delegated/dialogue.rb`, `talk_log.rb` | pages stitched into texts, a person exhausted after a talk that gives nothing new |
| Run life | `run.rb`, `keyframes.rb` | `run`, `resume`, `fork`, `branch`; keyframes and checkpoints; a resume checks the digests above |
| Measure | `tools/scoreboard/`, `tools/gates/` | `measure`, `funnel`, `diagnose`, `bank` over runs on disk; the $0 gates at every flow bump |
| Improvement | `data/improvements.json`, `tools/scoreboard/pair.rb` | a stall from `diagnose`, a candidate, capped forks against a baseline, a verdict in the registry; `learn` and `capability` for items on objects |
| CI | `.github/workflows/ci.yml` | `rake test:ci` on every change, the whole suite with the ROM in 4 shards unless only docs changed |

## Limits that stop or break a loop

Each row is checked against the code by `test/docs_test.rb`.

| Constant | Value | What it does |
|---|---|---|
| `Engine::AGENT_FAILURE_LIMIT` | 5 | consecutive fallbacks (invalid or failed answers) stop the run as `agent_failures` |
| `Engine::ENGINE_ERROR_LIMIT` | 5 | consecutive engine exceptions before the model call stop the run as `engine_errors` |
| `Engine::AGENT_REFUSAL_LIMIT` | 10 | consecutive refusals (an answer the harness rejects: unknown candidate, predicate already true…) stop the run as `agent_refusals`; a non-refused answer resets the count, autopilot decisions and engine errors leave it |
| `Engine::NOT_READY_STUCK_FRAMES` | 600 | frames not ready in a row stop the run as `not_ready_stuck` |
| `Engine::STUCK_UNKNOWN_FRAMES` | 600 | frames in an unknown mode stop the run as `unknown_mode_stuck` |
| `Objectives::STALL_FRAMES` | 3600 | frames without measured progress abandon an objective as `stall` |
| `Objectives::OWN_FRAMES` | 1800 | the same for a place-naming objective the model wrote itself, with no candidate |
| `LoopWatch::ENTRIES` | 4 | entries of a known place without a new place, within `LoopWatch::WINDOW_FRAMES`, make a loop break |
| `LoopWatch::WINDOW_FRAMES` | 3600 | the window of those entries |
| `ZeroWatch::LIMIT` | 3 | identical results of at most one frame in one place make the harness answer the next skill decision |
| `Autopilot::CHAIN_LIMIT` | 6 | harness explores in a row before the model decides again, or after `Autopilot::CHAIN_FRAMES` |
| `Autopilot::CHAIN_FRAMES` | 2400 | frames since the model's last call after which it decides again |
| `Keyframes::EVERY` | 1800 | frames between keyframes |
| `Readiness::STABLE_FRAMES` | 2 | frames the ready signals hold before Link counts as ready |

## Data flow of one decision

1. The engine waits for readiness, reads `GameState` and emits a `perception` event; vision updates the grid and beliefs; on a
   new place the engine emits its `place_card`.
2. The policy gets a decision point and a context. The harness may answer itself (`harness_choice`); otherwise the agent policy
   renders the context, calls the model and validates the answer, falling back deterministically when it is invalid.
3. The engine emits a `decision` event and runs the chosen skill frame by frame, appending every input to the journal.
4. The skill result becomes an `action` event, feeds the policy's memory (`after_action`) and the next context; objectives are
   re-evaluated. An explore result carrying `too_heavy` (a push the game answered with a dialogue, nothing else on screen able to
   speak) also goes to `grid_builder`, which records that cell's appearance as no way in that direction (an `affordance` of source
   `push`).
5. The budget is checked after every frame; at stop the engine saves, checkpoints, emits `stop` and writes `summary.json` and
   `world.json`.

## Invariants

- Only the engine writes `trace.jsonl`, `inputs.log` and `save/`; `verify` replays the journal and compares hashes. `Engine.new`
  reads the trace once, for the grid beliefs and its own resume state.
- Determinism: the same journal on the same ROM gives the same states. Agents are never called in replay.
- No walkthrough in code or prompts (how-to-play knowledge is allowed, see `AGENTS.md`); facts live in `data/` and a run's
  `world.json`, with provenance.
- A rule a script can check is a validator, not a paragraph.
- Playing and evolving the flow are separate: a run only emits `suggestions.md`.

## Where things are

| Need | Look at |
|---|---|
| Skill and harness behaviour, flow by flow | `docs/AGENT_SKILLS.md` |
| Commands, censuses, viewer and run storage | `docs/OPERATING.md` |
| Stub gates, scoreboard and pit index | `tools/gates/README.md`, `tools/scoreboard/README.md` |
| Measured facts and their provenance | `data/*.json`, `koholint atlas` facts |
| Design rationale (each spec carries a status line) | `docs/superpowers/specs/` |
| Measurements of agent runs | `docs/runs/` (`index.md` lists every archived run) |
| What all runs observed, per place, lead and flow | `koholint atlas`, the viewer's `/atlas` |
| What remains | `ROADMAP.md` |
| Conventions | `AGENTS.md` |
| Game manual digest given to the agent | `docs/AGENT_MANUAL.md` |
