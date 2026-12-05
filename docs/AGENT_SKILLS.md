# Agent skills

The skills, protocols and harness behaviours the agent works with. Versioned with the play flow (currently `flow-133`): update this page, not the README, when a flow changes. Layers and data flow are in [ARCHITECTURE.md](../ARCHITECTURE.md).


- Learned capabilities (`data/capabilities.json`, `bin/koholint capability list`): an `operational` entry is a composite of the skills below, offered in the skill schema and listed under "Learned skills" only while its trigger item is held (flow-49) and its object is on screen (today `sword_on_object_92 row col direction`: stand next to object 92, face it, use the sword, step into its cell). `explore` and `goto` also run it themselves when blocked facing such a cell, and the planner routes through those cells as a last resort. `learn` and `capability publish|retire` are offline commands.
- Between decisions the engine waits, with no input, until Link is ready (no screen scroll, door walk, jump or
  knockback, then 2 settled frames): the screen is never mapped and the model never called mid-scroll or mid-jump
  (`notable` `not_ready_wait` for waits over 5 frames; the run stops with `not_ready_stuck` after 600 frames).
- `explore [direction]` (relaunched by the autopilot after benign stops, see Running in [OPERATING.md](OPERATING.md)) explores by itself: it walks to the nearest
  untried border exit (a side never left from this place) or untried door (walking up into it), else toward the nearest
  place it has taken an exit to that still has untried exits or doors (the cells beside a learned hole, a look Link fell
  through more often than he walked onto it, are crossed by goto and explore only when no other route exists, a preference of
  the planner; flow-130 deleted the flow-67/70 rules that made them no frontier and kept frontier legs off them, so a frontier beside a
  hole or reached past one is work like any other); flow-72: a cell Link already walked into is never a frontier, even one explore treats as pushable (the cell of an uncleared capability target or of a still enemy), so explore no longer steps back and forth across it; flow-66: a door already walked through is never a frontier,
  even when it is no door object, and routes go through it like a door object;
  flow-55: or, if surveyed before the capability existed, a tile
  the capability has cleared elsewhere, listed with its source in the route's `clearable`; inferred from the trace when a run is forked or resumed, not during a live run's first visit), else to the nearest frontier (a known cell next to
  an unknown one) (with `direction`, only work on that side or a route to a place with work that lies that way, flow-114), steps out, re-plans, and returns to the model only at an event:
  `new_place`, `known_place` (a return to a place already seen), `dialogue`, `untried_object` (once per thing never talked to within 3 cells), `blocked`, `stalled` (3
  attempts in a row walked no new cell), `no_frontier` (with the exits already tried), `locked`, `damage`, `budget` (600 frames),
  `enemy` (an enemy to fight on sight with the sword on A or B, flow-90 and flow-113), `nothing_toward` (flow-114) or `fell` (Link starts to fall, flow-90).
  From inside an enemy contact zone a route may take any step that does not head toward an enemy within a cell of its touch
  (flow-73: judged from where he stands, not from his cell's centre). What it walked, the walls it found, the
  exits it tried and the things it offered are kept per place and rebuilt from the trace on resume. flow-56: a dialogue the game opens by
  itself while Link stands flush against his cell's edge during a leg or step (a rock too heavy to push) bars that edge for the rest of
  the call (in `blocked_edges`), so the place's `pending` work leaves out what lies only behind it; elsewhere it bars nothing.
- `goto row col` walks to a cell of the known grid by a shortest path with the fewest turns (stops `done`, `blocked`,
  `no_path`, ...; a result carries `blocked_at` when a move hit a wall; flow-51: a wall the grid believed open is avoided and the path planned again, up to 3 times, and the edges gone around are listed in `avoided`; flow-54: first it centres exactly and tries the edge once more, for stairs and narrow gaps; talk_to, attack and explore walk the same way); `step direction pixels` moves a few pixels;
  `talk_to row col` walks next to a person, faces them and presses A, trying other sides on no response; the person is
  the entity at or next to the cell, followed when it walks away, and may cover several cells; silent at talk reach, it
  tries once more pressed against the person (counted as contact only once Link stays still past the frames that follow A).
  `touch row col type` (flow-84) is the harness's own: it walks next to the thing and holds into it, one side after another,
  and reports `picked_up` from the item bytes between arrival and the game settling; you are never offered it.
- A scripted scene (Link held by `link_frozen`, e.g. a character arriving to speak, or something Link touches) stops any
  skill with `scene`; the harness waits through it until Link is free, advances its dialogues (past the 40-page cap once) and,
  after any lock, waits as long as the lock (up to 30 frames) before asking the model; `wait frames until_free` ends
  early when Link is free. Unidentified things on screen are offered as `examine-ROW-COL` (flow-88: picking a sprite one starts its objective, which the trace
  refused until then, so the pick fell back to a wait). flow-60: locks less than 30
  frames apart are one scene, so each release waits as long as the scene so far, up to 30 frames. The harness's settle wait
  (`wait frames until_held`) ends when Link is held again, and Link is not ready while health is still being added
  (`pending_heal`, reason `healing`): together these wait out the flickering hold of a healing scene.
- When Link is hemmed in (blocked with no movement in 4 directions at the same position), the harness waits 120 frames at
  a time with no model call, up to 1800 frames. flow-63: after each wait it steps 2 pixels (up, right, down, left in turn),
  so a hold that ends unseen hands Link back to the model after one wait.
- flow-57: `damage` means Link's health once the pending damage has drained (`pending_damage`, 0xDB94) fell: a hit stops a
  skill on its own frame with its whole loss, and the drain that follows (one unit every 2 frames) stops nothing.
- `attack row col` walks next to the enemy at or next to the cell, lines up within the measured sword reach, faces it
  and strikes with the sword's button until it dies (up to 6 strikes, walking up again after a knockback; flow-73: never
  from inside the enemy's touch, its `contact_px` or 9 px when unmeasured, plus 2, and when backing off is walled it lines
  up on the other axis); it stops
  `done` (`killed`), `damage`, `refused` (no sword on A or B), `no_target`, `target_gone` (flow-53: also when a knockback puts it off the grid), `no_kill`, `out_of_reach`, `hole`
  (a step would enter a hole that opened after the skill planned, as for every skill) or `frame_cap`, and reports `strikes` and `hits`. flow-61: its target is the thing nearest the cell (an enemy only on a tie),
  and when Link already stands on or next to the target's cell he strikes from there instead of walking to another cell
  next to it, which the pieces of a split enemy can all block. flow-65: after an attack that stops `done` or `target_gone`,
  the harness attacks the nearest other `enemy` within 2 cells itself, or an unidentified type already struck in this
  visit, never the slot just struck (it stays listed while it dies), with no model call. It hands back to the model when
  no target is left, health is below 2 hearts or a heart below its level at the last call, an attack stops any other
  way (a room change is one: `room_change` ends the chain), or after 8 attacks or 900 frames since that call (checked
  before each attack, so the last one may run past it). The viewer counts no autopilot decision as an objective attempt.
- A ledger counts blocked edges per place; an edge blocked twice is marked doubtful in the context. An objective that makes no
  measured progress for 3600 frames is abandoned `stall` (flow-115 below), with that cause in the finished list; one naming a place
  that the model wrote itself, with no candidate, after 1800 frames without a place never visited (flow-116 below).
- Dialogue pages are advanced automatically (one `decision` with agent `delegated` and cost 0 per page) and read once
  from page sheets.
- The agent writes a one-line `plan` that the next call sees; the live view shows its reasoning and plan under each
  decision.
- The agent sets its own long-term `goal`, restates or revises it at every objective (the context says when it was set) and, in the call that transcribes a text (dialogue, sign, object), extracts up
  to five leads (`quote`, `claim`, importance `high|normal|low|tip`, `tip` for how-to-play advice; flow-86: `need: true` when a person
  asks Link for something, kept only for a person's text); a lead whose quote is not in that transcription is
  dropped. Both are trace events (`goal`, `lead`), shown in the context and the live view and written to `world.json`;
  an objective can cite the lead behind it (`because`). A lead may carry `where` (a place id such as `161-0` or a name the agent gave).
  A lead is `open` until an objective follows it, `tested` once one is achieved and `refuted` after 2 that failed (a loop, stall,
  unreachable target or restart does not count); the context shows the status with the last 3 of those objectives and lists open leads first.
  flow-58: a text the game opens while Link presses toward something (the edge it bars) also becomes a `normal` lead on its own, whatever the agent
  extracts: its quote is the text read, its `source` and `contact` name the cell pressed toward and what is in it (a catalogued npc's type, else the
  object id, never an id Link has stood on in that place or one filling a tenth of the room, a ground kind), its `where` is the place, and its claim says only that contact with that thing opened the text.
  There is one such lead per thing and text (a text overlapping an earlier one about the same thing, or any lead already quoting it in that place, is dropped), at most 5 per place, and they never
  change the dialogue stamp, so they do not reopen people.
  flow-59: a lead whose claim or `where` names a catalogued item (name or alias) that neither any text the run has read (earlier texts, the whole
  transcription, earlier lead quotes) nor any item Link has ever held (`Items.held_ids`, cumulative) names is dropped (`LeadCheck.named`, the rule `check-leads` applies to traces) and recorded as a `lead_leak` notable, so it never reaches a prompt. flow-86: a claim naming a person, a role or a thing
  (`data/vocabulary.json`) that no text read names is withheld: the lead stays, and its quote is shown in place of the claim and of its `where` (only the place id the `where` resolves to, if any).
- At `choose_objective` the context lists candidate objectives with ids (`candidates.rb`): untried exits by side (`exit-up`) and doors
  (`door-R-C`) of this place (flow-84: a side known only as the way back you came in by says so and comes after them), people (`person-tT`, listed first) and unread signs (`sign-R-C`) here worth a visit, known places with untried exits
  (`place-R-M`), people and unread signs of other known places (from their place cards; flow-62: a person exhausted
  under other held items or another milestone is offered again, once; flow-86: an unidentified thing never tried, seen still in one cell
  on two looks while Link held other items, is offered among them as `examine-R-M-tT`, and a place whose only work is such a thing, still on its last two looks, is a place with work; a roaming one is not)
  and places tied to a lead by its `where`; flow-86: every person who asked for something (a lead marked `need`) and has not
  answered with a new text since, once Link holds other items than at the last talk with them (`need-tT` here, `need-R-M-tT` away, all of them),
  (`lead-N`), nearest first by moves over exits explore took (flow-69: never through a pocket, so a place routes cannot reach
  is not offered; a sign elsewhere is a `new_text` objective the autopilot walks to and reads, done only when that sign's text is read, not on arrival or on
  another text met on the way). The agent answers with `candidate` (or still a free title and predicate);
  the objective event carries `candidate` and its `target`, which the autopilot follows. While a person here is not
  exhausted, every candidate that leaves the place says `leaves unexhausted people here: ...`.
- The agent may name the current place (`place_name`, any call): a `place_name` trace event, shown in the context header,
  `world.json` `places` (`name`) and the viewer's map.
- Screens are modes of the catalogue `data/modes.json`: the context names the open screen, how to leave it, its inputs,
  cursor and options, and offers only the skills that work there. `open_menu`/`close_menu` (START), `menu_move slot`
  (inventory cursor 0-9), `menu_assign a|b` (swap the selected item with that button's item), `open_map`/`close_map`
  (SELECT, B), `choose_option option` (save and game-over screens); used elsewhere they stop with `wrong_mode`. An
  uncatalogued screen gets `press` and `wait` and a `notable` `unknown_mode` in the trace; 600 frames on it stop the
  run as `unknown_mode_stuck`. Options that quit to the title are refused. The game-over screen is answered by the harness, free: it
  continues with the first option that does not quit (`notable` `death`); a health drop emits a `notable` `damage` and
  the next prompt's health line shows the hearts lost since the last model call. Since flow-118 low health changes
  no route and replaces no choice of the model's: a death costs a respawn, not progress. Moves that walk no cell and end
  blocked count toward the zero cap (flow-119, below); a known place entered 4 times within 3600 frames
  with no new place emits a `notable` `stuck` (`loop: ...`) and a `LOOP` hint until a new place; the harness then explores toward
  the nearest place with untried work outside the loop (flow-66: the loop's places are not aimed at, only crossed); when none is left, the model chooses (flow-120).
- flow-74: the explore log keeps every destination seen through a way (a side or a door) and compares the first crossing of a way with
  the way back it assumed, else the screen next to it on the overworld map (16 rooms wide, measured). A crossing that lands elsewhere is a
  `puzzle` event (`unexpected_arrival`, `refuted`) and assumes no way back; a second destination through the same way is a `contradiction`,
  routed through (to its most observed destination) only when nothing else reaches the goal; a way back assumed from another map predicts nothing.
  The header shows the last two puzzles of the place once per visit as `PUZZLE (observed, not explained): ...` lines, and `summary.json` counts them per place and kind.
- flow-75: the offline exit bench (`koholint bench exits`) measures each way of a puzzle place from its keyframes; in the same milestone and
  held items, its edges fill the ways the run never crossed (`one lineage` marks an edge measured in a single run lineage), and the PUZZLE line
  says what it reached, which ways it did not reach, and whether every way reached and none led somewhere new (then the outcome depends on the
  context, with the leads read there). A `puzzle-R-M` candidate ("investigate ...") is offered first, at most once per run and context, while a
  puzzle place has an open lead about it and no conclusive bench in the current context.
- flow-76: while a place has an open puzzle (no conclusive bench in the current context), the header quotes every text read there in full,
  each once, as `TEXT READ HERE (quoted in full while a puzzle here is open): « ... »`: a lead keeps one sentence, and a low lead is never shown again.
  It appears at every objective decision there and at the first decision of each visit, newest texts first within 2,000 characters; a text cut
  by that budget ends with `... (cut)`.
- flow-78: explore treats a side known only as the assumed way back (never crossed) as an untried exit; it cuts a clearable object
  only on the way to an untried exit or door or an unknown cell that is not an object, and a cell Link stood in on an earlier visit is
  never a frontier. A way explore could not reach from the side Link came in by, on two visits, is no longer routed through from that side: the cut lasts until a new item or milestone, or until a crossing from that side takes the way (flow-84: a cut no
  longer expires after a number of visits, and a place entered through a door or a walk-in exit is entered by that way, so a way unreachable from that landing
  is cut too; flow-86 below adds landings reached without a crossing and the count of calls within one visit).
- flow-82: a stone (object 167) slides one cell when Link holds a direction into it for 32 frames and the cell beyond is floor; walk, goto and explore
  keep pressing that long before they report `blocked`, wait for it to land and stop `pushed`; goto routes and explore frontiers cross a stone only in a
  direction it slides, and the things on screen list such stones. Object 166 is a stone that does not move, and the room puts stones back on re-entry.
- flow-89: explore no longer routes through stones on the way to an exit. When an untried exit or door, or the way its route takes, is reached only
  by moving stones, it searches the pushes first (`Navigation::Stones`: breadth first over the stone positions of the live room objects, each stone
  sliding one cell onto floor and landing fixed, from the cells Link walks to) and makes the first push of the fewest that open it, as a `push`
  target, ranked by the exit or door it opens; it stops `pushed` and the next explore searches again on the fresh screen. The search stops at
  1000 states (the result then says `stone_search: cut short`). A push target passes the same filters as any target (blocked and doubtful edges,
  triggers). Before holding a push, Link steps to the stand's centre across the push, since a few pixels off the hold doubles or never ends; a
  push that still leaves its stone in place (`failed_push`) is never planned again in that visit. A room whose exit still needs a
  push keeps pending work. A stone ahead of an unknown cell is still a frontier. Leaving a visit that pushed a stone drops the room's cuts,
  since its stones are back on re-entry; the second-visit and spent-cut memories stay, so a way shut by anything else is cut
  again at its first finding, and a visit that pushed nothing lifts nothing. Cuts elsewhere are kept.
  Within a place, explore takes a side known only as the assumed way back (flow-78) after the place's other reachable untried exits, doors and frontiers;
  it is still a frontier, taken when nothing else here is reachable, before a route to another place. An explore that stops `no_frontier`
  in at most one frame is answered by the harness at the next decision, not after three, since from the same cell it would find none again.
- flow-111: damage teaches hostility, as typed data. A `hurts` fact on a data/entities.json entry (value = hit, `confidence`,
  `verified_count`, `source`; nothing in `lib/` writes it) and the run's own evidence,
  a `notable` of kind `hurt` when an action ends with an hp drop (the drop is its hit; rebuilt from the lineage trace on a resume or a
  fork): of everything within the census window (8 px across, 16 px down or up), the nearest takes it if its type already hurt, and
  otherwise only if Link is not within a cell of the reach of an enemy (catalogued, or a type that already hurt) and it is of kind
  `unknown` or `creature`, not a healer and not a type Link has talked with in the lineage (a wrong blame is never retired). Both
  make the type an enemy at its largest hit: routes and heal rules keep out of its reach, it is never a talk, try or examine target, the
  context lists it as "hurt Link for N" (flow-118 removed the refusal of a model attack on it at or below its hit). It replaces two rules: the
  session-only one-strike probe of flow-110 (`note_contact`, `probe_choice`, the attack's strike cap from the context) and the
  "no tries in a place that has hurt Link" of flow-107; a type that never hurt Link is tried there again.
- flow-133: room object 227, the dark cave entrance at (3,7) of C7 (98/0), is a door in `data/entities.json` (door census: walking up
  from the cell below enters 189/10; the same object at (3,3) of C5 (66/0) enters 179/17). Before, the grid read it as unknown: no door on the place card, no `door-3-7` in the menu, and
  explore reached it only as a frontier ranked after every fresh exit, so from-zero runs entered 189/10 only once all sides of C7 were
  crossed. Two model forks from conf-u 9bb3 45,970 (KOHO-255) entered 189/10 in 2 of 2 (main 0 of 2), one reached 172/10; their
  calls per new place were 3.1 x main's, spent on the chest of 189/10 behind its stone, which the criterion as amended (reach) does not judge.
- flow-132: routes prefer fresh sides. A route with no goal (`ExploreLog#search`), among places with untried work at the same hop
  distance, takes the first whose untried side, never crossed, opens onto a screen the log does not know (`ExploreLog#fresh?`), else
  the first as before; explore lets the local exits onto known screens wait behind such a place exactly one hop away, unless it is
  the place Link entered from (a fresh side he could not reach there is never marked, so two places could send him back and forth). Over three
  post-sword points on flow-131 (conf-s 845f 34,429, conf-t f2de 39,480, conf-o d3ae 33,572; 5,000 frames, Claude) it found 14 new
  places against main's 10 (mean of two forks per point), at 4.1 calls per new place against 5.2, and reached C7 (98/0) from conf-t
  where no main fork did; every arm there reached A10 (144/0) (KOHO-252).
- flow-131: once Link has stood in the place of an objective's target, only progress there keeps the objective: a place never
  visited, a shorter route or a text read elsewhere no longer restarts its stall clock (`Objectives#away?`). In conf-s
  (20261202-225355-845f) chest-2-7 in F15 (229/0), behind a rock too heavy to lift, lived 9,471 frames on D15, the cave 254/16 and
  a text read there; replayed with this rule it ends `stall` at 40,058, 3,737 frames after its pick (KOHO-250).
- flow-130: the cave 189/10 opens. Three changes, each needed on the chain of run 20261130-202218-7d93 at 63,251 (KOHO-245): frontiers
  beside a hole are frontiers and their legs may cross the hole margin (flow-67/70 rules deleted); the attack lineup no longer stops
  before a step toward a hole cell (flow-90 `hole_ahead?` deleted; type 25 enemies sit on holes); and a skill's step off floor that gives
  way counts a crumbling cell as floor to step onto even when the grid reads it passable unknown (`Footing#crumbling?` in
  `safe_floor?`): crumbling floor read unknown on every side, so Link stood on (1,3) through an attack until it gave way.
- flow-129: needs ledger (`needs.rb`). A text a person said that names an item of `data/items.json` (a name, alias or form; a
  one-word name of 5 letters or more also matches a word built on it, as "poudre" in "poudreux"), read while Link did not hold
  that item, is a need: the person, place and cell, the item and the sentence that names it, rebuilt from the talk log. Once Link
  holds the item and a known route reaches the person, the menu offers `need-R-M-tT-iI` ("use the <item> Link holds on <who>",
  at most 2, nearest first) with the souvenir target (talk holding it, then `use_item` facing them), and the harness takes it once
  before `auto_objective`, as it takes a souvenir; a loop break's drop is re-offered like a souvenir. A need is closed when that
  person gives a new text while Link holds the item, takes an item, or after 2 objectives on it. A need counts only while Link holds the item in the form its text named: the raccoon of B6 (81/0) names the powder, and Link holding the mushroom (the same item id) must not take that need, as a match under any form did at the fork frame of the respawn-171 and post-gain-172 gates. `scoreboard needs` rebuilds
  each need of a trace offline with this code (opened, offered, taken, closed).
- flow-128: while a side onto an unseen screen (or an untried door, keyed by its cell) has no exit any path reaches over the cells read
  so far, explore walks the frontier before taking any reachable exit, an exit onto an unseen screen included; as soon as every such side
  has a reachable exit, or the frontier is gone, the flow-127 order applies. Before, B16 (241/0) entered at (0,7) with A16 (240/0) and
  C16 (242/0) both unseen left by the reachable left exit, while the right exits lay past column 8, not read yet; the run (conf-p, 39,638)
  never came back to C16. Traced (no play change) as one `notable` `frontier_first` per explore that fired it: the place and each distinct
  firing (Link's cell, the sides still waiting, the frame).
- flow-127: explore ranks a reachable untried exit onto an overworld screen the run has already seen (the neighbouring screen of
  data/geometry.json) after the reachable untried exits onto unseen screens, and after the frontier while an untried exit onto an unseen
  screen is still out of reach over the cells read so far (an untried door no path reaches counts as such an exit: what lies behind it
  is never a seen screen); with nothing else left here it is still taken. Before, B16 (241/0) entered at
  (0,7) left by its left exit to A16 (240/0), seen 2,900 frames earlier, because its right exit onto C16 (242/0) lay past column 8, not
  read yet (conf-m 19291, conf-n 42504; C16 came 35,000 frames later in conf-m).
- flow-126: a moving skill's push hold counts every creature with a `push` fact that Link presses against, found by pixels (on his
  heading side, within a cell along and less than a cell across) as well as on the cell ahead, and their holds add up. Two urchins side by
  side move together at half speed (176 frames a cell against 89 for one, 0 hp in the emulator probe, KOHO-220), and one pushed part way still lies in Link's
  own cell. Before, explore's step gave up 2 px short after 148 frames on the pair (conf-l 32450) and after 8 still frames on the half-pushed
  one (conf-l, (4,6) down), and wrote B15's lower-sand cells (5,6) and (5,7) as walls for good.
- flow-125: when a scene cuts the walk to an item lying on the ground (the open objective's target carries a verified `pickup` fact and
  lies in this place), the model call that reads the scene's text keeps its transcription, leads and goal, but its skill choice is replaced
  by the autopilot follow (touch), and the prompt says so. Before, the reading call was always the model's: after the owl scene in C16 it
  chose "explore up" toward the owl's lead in conf-i 28667 and in both flow-124 branch forks; the forks got the sword only because enemies
  in C15 drove Link back, and conf-i died there at hp 4. The replacement ignores low hp and adjacent enemies by design (the heal, fight and
  hemmed checks never ran on that call): a pickup worth less than a one-heart risk would need its own condition.
- flow-124: an npc type with a verified `pickup` fact in data/entities.json (type 49: item gains with it on screen in two from-boot
  lineages, 1407 and f5ce) is listed as an item lying on the ground, taken by walking up to it, and offered as `item-t49` ("take the item
  lying at (r,c) ... walk up to it") instead of `person-t49`. The autopilot follows it with touch (a moving skill: it routes around a threat's
  reach and holds the shield near one; talk_to does neither, and lost 12 hp to the type 197 urchin in front of the item in conf-g and in the
  first fork), and its objective ends only when an item is gained, never on another text: in conf-g a scene that opened before Link reached the item (an owl, at two cells) gave the text that
  closed "Talk to person (type 49)" as achieved, and the model then left it as already talked to; conf-h skipped the "person" while it was
  looking for an item.
- flow-123: a creature with a verified `push` fact in data/entities.json (type 197, the urchin: 100 frames per cell with the shield
  raised, KOHO-184) gives way to a straight walk. Its cells are passable to goto and explore only with the shield held (the fact replaces
  flow-35's "still enemy" guess, which picked the same type), and a moving skill with that creature on the cell ahead keeps pressing
  for its frames before it reads blocked. Before, explore's step gave up after 48 frames, half a cell of push, and wrote the cell beyond
  the urchin as a wall for good (conf-d 35076, conf-e 38158: B15's lower sand never walked).
- flow-122: an objective whose target is a side of the whole-island sheet (`kind: 'side'`) is a valid trace event. Since flow-120 the trace
  refused it: the model's pick raised `InvalidEvent`, its decision fell back to a 30-frame wait and the objective ran with no `objective`
  event, so the trace, `diagnose` and the bank could not see that the model had picked a sheet side (conf-e 47141, side-208-0-down, 900
  frames before its death in D13).
- flow-121: a person is exhausted at the first talk that gives nothing new (a text or a conversation already read); the harness revisit
  reopens them on a milestone or an item change, the menu also on a new lead (unchanged since flow-115). The rule that needed 2 such talks in a row when the person cycled through older texts, and the `repeat` status it
  kept ("last talk repeated an older text, not exhausted yet"), are gone. The D12 kid cycles 4 tips, so he cost 6 harness talks of about
  400 frames each in all 10 from-zero runs, and Marine and Tarkin in the start house cost 3 more. Replayed over those 10 traces and the
  bank's fork: 1,521 to 2,477 frames of harness talks saved per run, nearly all before frame 14,000, and of the 47 later talks under the
  same items and milestone at a person this rule exhausts earlier, none gave a new text, an item, a milestone or a place.
- flow-120: when no reachable place has untried work, the harness no longer sends Link toward the reachable place entered least: the
  zero cap waits 120 frames and the loop break leaves the choice to the model with its `LOOP` hint. With one other reachable place (the
  common case) that fallback could only alternate between the two: 36 of 37 episodes of 4 or more such answers over 145 traces reached no
  new place, and the model's attempts to leave were walked back (27ab: 181 answers and 388 paid calls on C15/D15). Lap 12's test of this
  deletion alone failed its criterion at 1 of 2 counting points; it ships with the sheet below on that argument (the fallback never preceded
  progress), not on a rollout. Instead the `choose_objective` context gets a "Whole island" block built from the memory only, the 12 places
  nearest first (`Context::ISLAND_PLACES`, so a late run adds about 2-3 KB, not 8-10): each place with a side never crossed (a candidate
  `side-R-M-D`) and the ways given up there (no path from a landing, a landing that led nowhere, a push that did not move, a frontier that
  only opened a text, with the items held then when they differ; a push or text given up is forgotten once its cell is walked), the texts
  read in that place and the items held now, with one how-to-play line: something held or read may open a way given up. A side picked from it
  is followed by exploring toward place R-M with every cut lifted for that route, spent ones included, then toward that side; if no crossing
  Link made leads there, explore works from where he stands until the objective's stall clock ends it. Route search for untried work, cuts
  and pockets are otherwise unchanged. What the stall bank shows, at the 4 `choose_objective` states with no route (conf-b D14, 27ab D15
  twice, conf-c D13; 3 root lineages, about 3 independent states): the model picks from the sheet, 11 of 12 sonnet answers aim at a side an
  archived run crossed into a place the lineage had never entered, against about 5.9 of 12 for a uniform pick among the offered sides, and
  none at a dead end (main's 0 of 12 is zero by construction: its menu offered no such way). It does not show that Link gets out: only 3 of
  the 11 picks (conf-c D13, A11's up side) are routable from where he stands, after the cut lifting; at conf-b D14 no offered side is.
- flow-119: a walk, step, goto, touch or explore that walks no cell and ends `blocked`, `no_path`, `nothing_toward`, `no_frontier` or
  `stalled` counts in the zero cap's idle streak, not only an explore: the third on one visit of a place is answered by the harness (explore
  toward the nearest place with untried work, else a 120-frame wait). Moves that walk keep the count; an explore
  that walks, leaving, a new item, lead or goal, a longer non-move skill or the hemmed-in latch start it over. It replaces the six-fruitless-results
  `STUCK` prompt hint, which fired 5 times in conf-a's D15 left pocket while the model spent 125 calls pushing at 8 to 30 frames a call.
- flow-118: the low-health protections are gone, so the model's choice reaches the game at any health and a death costs a respawn:
  Link continues about 54 frames later at full health with his items, in the village or in the same dungeon room, and every place,
  lead and memory of the run is kept (4 runs, 7 deaths). Removed: at one heart or less, the contact zones grown by a cell and never
  crossed (walk's `danger` stop, goto's contact-zone `no_path` cause, the heart walk's wider zones; flow-68), the disengage walk
  (flow-68), the zero-frame cap's retreat by the side Link came in (at any health when a hostile was in touch, flow-100), its waits at one heart and the guarded place (flow-98, flow-100),
  the dangerous places a route to work or a fallback never entered and the model's choice they handed back (flow-106, flow-108), the
  `held_back` stop of an aimed explore at or below the lineage hit (flow-108), and the refusal of a model attack on a type that hurt
  Link at or below its hit (flow-111). Kept: heal detours to a known healer and their re-offer, heart pickups, the raised shield, the
  harness's own abstention from fights, tries and touches at one heart, and the zero-frame cap's routes and waits at any health.
- flow-117: the harness no longer makes an objective of a person whose recorded text names an item Link holds (flow-97: talk to them
  holding it, then `use_item`); no run, fork or gate ever fired it. Such a person stays a `person-` or `need-` candidate the model may pick,
  and a souvenir naming a held item is still taken up by the harness (flow-102).
- flow-116: a model's own objective no longer switches off the harness's exit taking. An objective naming a place (`reach_place`,
  `reach_cell`, `leave_place`) that the model wrote itself, with no candidate, lives only on a place never visited: 1800 frames
  without one (from its start or its last new place) and it is abandoned `stall` ("no new place in 1800 frames"); a shorter route, a
  new text or a cell never walked no longer keeps it. The harness then starts "Explore the nearest untried exits" at once instead of
  a paid `choose_objective`, and takes its first `explore` itself, whatever the model's last skill stopped on. Candidates and harness
  objectives keep the flow-115 measure. Pair-b 391b (flow-115, from b32c@13322): obj-7, reach_cell (5,9) of D12, lived 4901 frames
  over D12, C12 and B12, held the autopilot 14 times, and found its first new place (D11) 3263 frames after its start.
- flow-115: an objective expires on no measured progress, and leads no longer reopen people. Progress is a place never visited, a
  text never read, a new shortest known route (hops over the explore log) to the objective's place, or, for an objective naming no
  place, a cell never walked; after 3600 frames without any the objective is abandoned `stall`, and the model may not set the same
  place-naming predicate again within 3600 frames of that stall, whose candidate is not offered in that window either. It replaces the stall on an unchanged position (1800 frames), the keep-alive of dialogues and
  locked phases, and the `unreachable` counts of blocked results and `no_path` stops. A person whose last talk left their texts
  exhausted is not talked to again by the harness until a milestone or an item changes. b32c (flow-112): obj-7 "reach D12 column 9"
  lived 6364 frames over C11, C12, D11 and D12, and new leads reopened Marine and Tarkin four times (2093 frames, texts already read).
- flow-114: `explore(direction)` is truthful. It takes only untried exits and frontiers on that side of the place, else a route over
  the known graph to the nearest place with work whose screen lies that way on the map grid (detours allowed; an interior lies where
  the screen it opens from lies; no pocket or retreat fallback). Work here keeps every kind explore knows (clearable objects, stone
  pushes, frontiers), filtered by side. With neither, it moves nowhere and stops `nothing_toward`, its `cause` naming the nearest work, e.g.
  "no untried work toward right; the nearest is on the way to 65-0: the left exit at (4,0)". The direction was only a tie-break in
  the first non-empty candidate class (2c93 98500 and d871 101068: asked right, went left). Explores the harness issues after a benign stop carry no direction; one that follows an `exit` objective carries its side. `nothing_toward` counts as stuck like `no_frontier`.
- flow-113: no fight without a sword. The harness fights on sight only with the sword on A or B, so explore no longer stops `enemy`
  without one, and `attack` is offered to the model only while the sword is on A or B,
  the same condition, so an unequipped sword cannot loop into refusals. The autopilot's tries and touches of unknown things also wait where a strike would be refused (Link at or
  below the measured hit, or in a place dangerous at his health). A raised shield pushes the urchin (type 197) aside at about
  6 frames per pixel; flow-123 holds explore's step that long.
- flow-112: one heart or less no longer holds the autopilot (the flow-68 `low health` hold is gone); the one-heart walls, walk's
  `danger` stop and the disengage walk stay, the harness neither tries nor touches an unknown thing at one heart or less, and a health
  drop still hands the next decision to the model (`hp dropped`). A decision
  the model takes while the autopilot is on records why the autopilot did not choose (`autopilot_hold` on the `decision` event).
- flow-110: a hit that leaves an enemy's slot to another type (`target_gone`) marks the spot: creatures catalogued as moving there at the
  next look (in the struck slot, or on the cell the enemy stood on) are fought on sight as enemies until each is struck once. This fight memory is kept for the session (a resume or a fork starts with none).
  A sprite owned by a live entity slot (an enemy or a creature catalogued as moving), within the census window and covering the entity's
  cell, never becomes a static object, so a parked creature no longer walls its cell off; a solid one is left to the loop watch.
- flow-109: once a heal is over, the objective it set aside is taken up again at the next objective choice, before a loop
  break and outside the two re-offers (a lead still goes back to the menu), and that acts on any pending loop detection. A loop
  break never replaces a heal while Link's hp is at or below the health the heal set out at.
- flow-108: the harness walks an objective's way (its autopilot following a target, the heal detour) only through places whose
  measured hit stays below Link's health: with a safe known way it takes that one, with none the model chooses, its context listing
  the dangerous places with their hits. The model's own choices may still cross them. At or below the lineage hit, an aimed explore
  whose route exit is out of reach from where Link stands stops (`held_back`) instead of going after local work, and the objective
  is abandoned (`unreachable`), so the model chooses next.
- flow-106: danger is measured per place: the largest hp drop between two decisions in each place, read back from the trace. A place whose measured hit is at or above Link's health is
  never entered, as a hop or a destination, by a route to work (the harness's loop, zero-frame and guarded redirects, explore's own
  search for work, explore following such a redirect) or by the least-visited fallback, and never left into by a pocket or retreat
  side; an objective's route may still cross it. When those places are the only ways left, or the way back leads into one, the
  zero-frame cap hands the choice to the model once per spot instead of waiting or retreating, its context listing those places
  with their hits; at the same spot again it waits its bounded 120 frames, never retreating into such a place.
- flow-105: survival comes first at every objective and skill choice, before the loop break: at or below the largest hp drop
  between two decisions measured on the lineage (read back from the trace), Link goes to the nearest place where a talk healed him
  by a known way through no place where enemies were seen, whatever the objective, with no model call, and the autopilot follows
  that heal whatever stops it or hurts Link; the flow-101 rule (one heart or less on a way through enemies) still applies. The two
  detours count again after each heal by a talk. A lead set aside by a heal goes back to the menu, never to a harness-alone take.
- flow-104: a dialogue that stops explore's walk to an exit or a door counts that way as unreachable from the landing, so a
  second such stop cuts it (as a dialogue on a frontier already did). An attack that did not hurt Link (`done`, `target_gone`,
  `hole`, `out_of_reach`) leaves an objective's target for the autopilot to follow, through the wait after it; damage still
  hands the choice back. Path skills blocked from one spot count their blocked direction toward the hemmed latch, and an explore
  that finds no frontier without walking keeps the count, so a scene that holds Link (the heal) is waited out without calls.
- flow-103: item 12 is named by its form: the mushroom while the magic powder count (0xDB4C) is 0, the magic powder once it is
  positive. The context's items line shows the form, and the mushroom turning into the powder emits `item_gained` (with `form`)
  and a keyframe, though the id was gained before.
- flow-102: a reachable souvenir naming an item Link holds by the words of its pickup text is taken up by the harness before
  the model is asked, as a lineage text naming a held item is: talk with it held, then use it. Each souvenir is taken once
  (read back from the trace on resume); a drop is offered again by the flow-101 re-offer rules.
- flow-101: explore never plans a walk into a stone on screen, even one whose look was walked on after a push emptied its cell, so
  the stone search's pushes open the way. At one heart or less, an objective whose route crosses a place where enemies were seen
  first goes to the nearest place where a talk healed Link (read from the hp rises after a dialogue), up to twice, and the heal
  objective holds until Link's hp rises, however many people the place shows. Sent back by the same side of a place twice within 3000 frames, the third time
  marks the place guarded: the objective is set aside and explore heads for work elsewhere. A need or souvenir objective a loop break,
  heal detour or guard set aside is offered again once per drop, up to twice, while the menu still offers it. The heal
  detours, retreats and re-offers are read back from the trace on resume. A souvenir is retired once its item, used in
  its place, opened a dialogue and left both buttons. A frontier whose walk opened a dialogue twice, on any visits, is no work there.
- flow-100: when explore found no way out while a hostile's contact zone reached Link's cell or a neighbour, the harness sent
  explore back by the side Link came in at once, at any health (once per cell, until Link changed place or healed); flow-118 removed it,
  so the zero-frame cap answers that case with its 120-frame wait. Fight on sight also takes an enemy whose two sword hits are verified, not only one-strike ones. A cell
  doubted on every side (two blocked attempts per side) forgets those doubts: Link stands on it, so it was a hold such as a healing scene, not four walls.
  Above half health one `damage` stop in a place no longer ends fights there: verified enemies are still fought until a second one or half health.
- flow-99: souvenirs. A text a person said in another branch (`data/souvenirs.json`, the run's `souvenirs` cutoff) whose words hold the
  name of an item Link holds, by flow-97's rule or a name of `data/items.json` that the item's observed pickup text quotes, read by
  someone who did not hold it, from a person this lineage never heard say it nor talked to holding the item, at a place this lineage's
  own routes reach, becomes candidate `souvenir-<place>-t<type>`: its label quotes the text as a souvenir of another playthrough, never
  heard in this one, and its target is a delivery: talk holding the item, then use it; only that item used after the talk ends the objective. It takes the slot of the candidate for
  the same place and person or thing; with none it joins the people here or ends the list. Souvenirs appear nowhere else in the context
  and never count as texts read for leads. A picked candidate whose target is still to try is not refused for its place being reached.
  A pickup name is the capitalised words right after an article in the first sentence; one letter is no name, and a text opened more
  than 600 frames before the gain names nothing.
- flow-98: at one heart or less, when explore finds no way out of a place (every route crosses a hostile's contact zone), the harness
  sends explore back by the side Link came in, as from a closed pocket: at once while a hostile's contact zone reaches Link's cell or
  a neighbour, else after three waits at the same cell that changed nothing; once per cell until Link changes place or heals above
  one heart, so a way back out of reach too falls back to the waits. A disengage step takes Link farther from every enemy in
  touch, never into or beside another hostile's contact zone, and never in a direction the grid or a blocked walk from that cell shows
  walled (kept across model calls; a danger stop is not a wall); with no such step, none is taken. An enemy an attack only could not
  reach is fought on sight again once it comes within a cell, twice a visit at most.
- flow-97: an item gained takes its name from its pickup text, the first text transcribed at its place after it shows as held (within
  600 frames, never an earlier text): the first run of capitalised words of its first sentence, past the first word (`Items.name_words`;
  the same rule rebuilds it from the trace on resume). After a gain, the people and unidentified things of other places this lineage
  never read are all candidates past the cap of four, nearest first, then those of places no known route reaches yet, nearest on the
  map; without a gain the cap holds. A candidate no known route reaches whose objective stalled is not offered again until a route to
  it appears. A step of explore a hostile knocked Link back from just before it failed
  (`knocked_edges` in the result) is barred for that call only: it is no wall, no blocked edge and no tried exit, and the place's work
  stays pending; from the third knock on that step in one visit it is learned like any failed step.
- flow-96: an examine- objective is achieved only once the thing at its place is tried: talk_to first, then touch when the talk drew
  no answer (an answered talk, or a dialogue that opens as Link walks up to it, is a try); the agent is told so; the autopilot follows each of those steps once, even when the model's own explore brought Link
  there. The walk probe records a way, like a wall, only from a start lined up with the row or column
  it crosses (Link sliding under a rock on a row edge read as a way into it), and a dialogue the game opens while explore pushes flush
  against a cell, with no person or unidentified thing on screen and no object ahead that could have spoken (`too_heavy` in the
  result), records that cell's appearance as no way in that direction. A talk or touch tries the thing only when it reached it, and
  the autopilot makes those two steps at any health.
- flow-95: a still sprite stands only on the cells holding at least half of it each way (a person straddling a cell edge evenly still
  stands on both sides), and never on the cell Link stands on, so a speaker that stops a few pixels into his cell no longer walls him in.
- flow-94: below full health (`health < max_hp`, one heart or less included) the harness walks to a heart on screen with no model call, right after
  the disengage step and before any fight: the nearest entity whose catalogued `heals` is verified (type 45), visible (a still sprite on its cell,
  whose background tile was walked before; a heart hidden under a pot or a bush has no sprite) and outside every enemy contact zone (a cell wider at
  one heart or less, as the planner draws them then), by a safe touch of its slot, which walks to a cell beside it on a route that never
  crosses a contact zone (or gives up) and holds into it; any heal settles a touch at once, so no other side is tried, and the touch ends
  `target_gone` when the slot stops holding the heart with no heal counted. A pickup that ends `done` or `target_gone` keeps the
  autopilot chain going, as if the touch had not happened. Each slot is aimed at once per visit of a place, 2 at most per visit.
- flow-93: an attack strikes from reach: its walk ends as soon as the target is inside the sword's measured reach, and once the target has
  come closer between two frames the lineup no longer backs off, since backing off from an enemy that walks at Link never opens the gap;
  it turns to face it and strikes. A route never aims at a place whose untried ways are all cut off from the side the route lands by,
  whatever that place's survey left pending (a lifted cut counts as open); an assumed way back no path reaches is reported unreachable
  like any other untried exit, so it is cut from that landing too; the result lists it as `held` as well, and a held way back is never
  dropped from the graph, since health returning or an enemy leaving can open it again (one a route found out of reach on two dead-end
  visits is still dropped, as before). The lineup forgets an approaching enemy when it turns to another target. Object 176 is a hole like 174 and 175.
- flow-91: no skill stands on floor that gives way past its time. The game counts the frames the cell under Link's foot point
  (`link_foot`, 4 px below him) has been crumbling floor (`crumble_timer`), starts over when that cell changes and drops the cell
  into a hole at its `give_way` value (40 for object 223). While the game is in play, every skill's step (goto, explore, touch with
  its hold and settle, talk_to, wait, walk and the attack lineup; never a menu or a dialogue) checks it first from the skill's second
  frame on: when the shortest step that takes the foot point onto another floor cell (crumbling floor included, since the
  count starts over there; never a hole, live ones included) would just fit in the frames left, Link takes that step to the end, and a
  step that leaves him in place for 2 frames is retried another way. A step that would put the foot point into a hole that opened after
  the skill planned ends the skill (`hole`). The autopilot never tries an untried object cell a catalogued enemy stands on. An unaimed explore
  whose only reachable way on is the side Link came in by, after the routes it preferred proved unreachable, reports `dead_end`, so
  that landing becomes a pocket.
- flow-90: holes and crumbling floor are read from the live room objects. Objects 174 and 175 are holes wherever they appear
  (the grid's `hole_objects`, never walked, with their margin); object 223 is a floor that becomes a hole when Link stands on it
  about half a second, and the room restores it on re-entry; it counts as crumbling in a place only once one of its cells there was
  seen turning into a hole (the engine traces `floor_gave_way` once per place and object), since the same object also fills cells
  outside the walls of rooms where it never gives way. Above one heart, with the sword on A or B, the harness fights on sight with no model call:
  the nearest `enemy` within 32 px whose `sword_hits` is 1, or 2 when verified (flow-100; explore stops `enemy`, a stop the autopilot treats as benign), up to
  8 attacks per call, never while Link's footprint (his measured row band) covers a crumbling cell, never again in the visit of a place where an
  attack stopped `damage` twice, or once at half health or below (above it only enemies with verified sword hits; flow-100; model calls in between included), and never again a slot an attack missed there (`blocked`, `no_path`, `out_of_reach`, `no_kill`, `hole`)
  or the slot just struck; a fight on sight never starts the flow-65 chain of fights after a kill.
  The attack strikes from where Link stands when its target is within 2 cells of him, turns to any enemy that comes nearer than its
  target within 2 cells (flow-130: its lineup no longer refuses a step toward a hole cell, so an enemy sitting on a hole is struck from beside it). Explore stops `fell` as soon as Link starts to fall.
  An untried exit or door that no path reaches and that is not the way back is reported `unreachable`, so it is cut, except in a
  room with crumbling floor, whose holes come and go. The least-visited place explore heads for skips one whose landing from here
  is a pocket.
- flow-81: a closed treasure chest (object 160) is untried work like an unread sign, but only while a route on the current grid reaches the cell below it:
  the revisit opens it with `talk_to` (walk up into it from below, then A; no model call, 2 rounds per chest), it is a `chest-R-C` objective candidate
  (`chest-R-M-R-C` for a place where one was seen reachable), and the things on screen list each chest as open or closed with the cell to open it from
  (or `no known route to that cell`). A chest that gave no response stays off the work list for the rest of that visit, and a chest objective ends once its chest is open. The Items line gives the rupee count (`rupees: N`). The engine traces `chest_opened` and summary.json counts it.
- flow-80: when every place with untried work is reachable only through cut ways, explore routes through the oldest cut not yet tried
  instead of stopping `no_frontier`; each cut is tried once until a new item or milestone. Three explores that find no frontier and walk
  no cell on one visit of a place (moves between them do not count; a new item, lead or goal, or a longer non-move skill starts over)
  are answered by the harness: it explores toward the nearest place with untried work, else waits. The autopilot also goes on exploring after a dialogue that brought no new lead or goal, after an arrival while
  the objective's target cannot be followed from here, and steps up through a door when your `goto` ended on the cell right below it.
- flow-86: a place reached without a crossing from where Link was (a continue after a game over, a jump) is entered by a landing of its own
  (`:landed`), never by the stale entry of an earlier visit. A way explore finds unreachable from a landing is cut from that landing when it is
  found on two visits, or on `CUT_CALLS` (3) calls within one visit; the count starts over on each new visit and when Link crosses that way from
  that landing, which also lifts the cut. A cut lasts for the context (items and milestone) otherwise.
- flow-79: an uncatalogued entity (kind unknown) on screen whose type no `talk_to` ever aimed at in this place, and the objects an
  `untried_object` stop named, are tried once by the autopilot with `talk_to` (nearest first, no model call, at most 6 per visit, outside the chain caps) before it
  explores on; results show as `(autopilot) talk_to`. A place whose last card lists such an entity counts as untried work for explore's
  route, like an untried exit. `world.json` lists, per place, each unknown type's `tries`, `answered` (a dialogue opened) and `moved`
  (talk_to had to chase it) in `unknown_types`, and the `items_gained` there.
- flow-83: a still uncatalogued entity whose `talk_to` try gave nothing (`no_response`, `no_path`, `frame_cap`, `blocked`,
  `target_free`) and which is still in the cell the try aimed at is touched once per visit by the harness
  (`touch`, nearest first, no model call, sharing the 6 tries per visit), because a thing that does not answer may still be
  picked up. A pickup is read from the item bytes alone (the inventory and the rupee count), between Link's arrival next to
  it and the game settling there (no text box, Link free and controllable; a scene or a text in between is read as usual and
  the bytes are judged once it has settled, within 900 frames of arrival), so nothing met on the way counts. The harness
  explores on afterwards either way. `world.json` counts each type's `touched` and `picked_up`
  in `unknown_types` and keeps a top-level `pickups`: every type a touch picked something up from, with each touch as
  provenance, `observed` from one place and `verified` from 2.
- flow-77: entering a place with an open puzzle and texts read there, with no objective of yours current, ends the harness's own objective
  and asks you once for the next objective with those texts in the header; whatever comes back, the harness takes over again after that
  one ask. It asks again only after a new text was read there or with a new item or milestone. A loop hint is dropped once Link is
  outside the looped places. When `puzzle-R-M` is a candidate, the texts read in that place are quoted beside it
  (`TEXT READ IN R-M ...`, same budget). An objective you write is no longer replaced by a loop break during its first 1,800 frames.
- The context header lists the items on A and B and in the inventory slots (`data/items.json` names; a `?` marks a name
  not measured yet). `use_item item [button] [frames]` uses a held item (assigning it through the START menu to `button`,
  default B, when it is on no button); `guard frames [direction]` raises the shield (Link walks at full speed and turns
  while guarding). A new item, or a held item that takes a new form (the mushroom becoming the magic powder), emits
  `item_gained` in the trace, with `form` for the latter, and the context names the item by its form.
- Scrolling dialogue pages are stitched into one text; the context remembers what each person said and whether talking
  again is worth it; `new_text` is an objective predicate; the live view lists the dialogues read.
- People on screen come from the game's entity table in RAM (`entities.rb`): the context lists each entity with its cell,
  type id and measured kind (`data/entities.json`), sprites without an entity as a fallback, and the names people gave
  (`speaker`, asked in the transcription call); creatures (measured to give no dialogue) and unidentified entities are
  listed apart for information and are never offered as people to talk to. People are remembered by (place, entity type), so a person who moved
  keeps their memory.
- On arrival in a place, before the model is called, people and signs are engaged deterministically (`revisit.rb`, no
  model call to decide it): when a verified `npc` of the current place is not exhausted for the current world stamp
  (milestone, items held, number of high and normal leads; a place visited does not count; once a person's texts ran out, only a
  milestone or an item reopens them, flow-115) or a verified sign was never read, the policy issues `talk_to` itself (agent `delegated`,
  cost 0), lets the pages advance, and repeats until a conversation gives nothing new (flow-121; a sign is read once), at
  most 6 rounds per person, 2 per sign, 1800 frames of free play per stamp and 2700 per visit (frames spent in
  dialogue pages or locked are not counted, so long dialogues never cut it short), 3 stamps per visit (counted by milestone and items, not leads), or 2 failed
  talks per visit; while one is due it replaces any choice, so no exit (model, autopilot, harness objective) happens first; never when hurt, hemmed, or near a hostile or moving unknown entity (a measured `creature` that gives no dialogue does not count); each round is
  a `notable` `revisit` event (`{npc|sign, round, outcome}`). Each new place also gets a `place_card` (people, enemies,
  creatures, signs, objects, exits) kept in `world.json` `places`. A conversation is identified by a signature of its pages' text pixels; a conversation
  already read is not sent to the model again (its stored text is reused, `dialogue` events with `cached: true`).
- Answers and fallbacks: an invalid model answer falls back deterministically to a 30-frame wait, and an engine exception before the model call is an `engine_error` fallback counted apart; how many in a row stop the run is in the limits table of `ARCHITECTURE.md`. Autopilot decisions leave both counts untouched; loop and stall abandonment still apply to them.
- Screens and locks: once the run has played, a menu, map, save or uncatalogued screen goes to the model with its own skills only, after a
  deterministic wait while it is still opening. A `cutscene` (the dying animation included) waits like `locked`, in waits that end the frame
  Link is free (flow-50). A hold that outlasts the 900-frame wait cap emits one `notable` `lock_cap`, and the model decides from then on.
- Dialogue caps: a dialogue that reaches its page or frame cap is sent as sheets once and advanced on (the model's choice is replaced while the
  box is open); only a second cap of the same dialogue hands the pages to the model. A dialogue that opens with no current objective is
  advanced before a new objective is asked for.
- Leads in the context: every `high` lead, the `normal` ones of the current place and the 4 newest tips, never `low` ones. A lead dropped
  because its quote is not in the transcription is counted in a `notable` `lead_rejected`; duplicates are dropped by quote. A lead stops being
  a `lead-N` candidate once refuted or once an achieved objective reached the place it points to. `new_text` compares the stitched text
  whitespace-insensitively with the texts read before in the run.
- Loop break (flow-44, flow-47): at the next skill or objective decision after a loop detection, once per detection, the harness abandons the
  current objective (reason `loop`) and starts its own new-place objective; when no known place has untried work, it does not act (flow-120).
- Zero cap (flow-45): after 3 identical results of at most one frame in one place (same skill and stop), the harness answers the next skill
  decision itself with a `notable` `stuck`: it explores toward the nearest place with untried work, unless its own explore already came back
  instantly in this streak, else it waits 120 frames; its own answers keep the count until a result takes more than a frame or the place changes.
- Autopilot details beyond OPERATING's Running section: a `known_place` stop does not count in the 6-explore chain, but a third return to the
  same place goes back to the model; an objective with a `target` is followed from the first skill decision after the model's call, and a new
  goal from that call does not hold it.
- A skill that ends its move with Link off the grid (a border crossing whose room id changes only after the scroll) waits up to 120 frames for
  the room change. A capability that ran on an object without clearing it is recorded in the explore log (`failed_clears`), and that cell is no
  longer a frontier there. Revisits of people wait while a surveyed place still has untried work.

