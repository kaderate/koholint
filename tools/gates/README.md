# $0 stub gates

A gate forks a checkpoint run and plays it for 12000 frames with a stub in place of the model (`stub.rb`), so it costs nothing and gives the same numbers at the same code. The gate then checks five numbers against `expected.json` for the run's `flow_version`.

The stub picks a souvenir first, else a person or thing Link holds other items for, else a new place. It tries the objective's person (`talk_to`, then `touch`), closes map and menu screens, and explores otherwise.

Run gates from the repository root, with `$KOHOLINT_ROM` set, one or two at a time:

| gate | checkpoint | command |
|---|---|---|
| respawn-171 | 20261124-191800-abbe @95758 | `caffeinate -dims ruby tools/gates/gate.rb respawn-171` |
| post-gain-172 | 20261124-191800-abbe @94304 | `caffeinate -dims ruby tools/gates/gate.rb post-gain-172` |
| sword-obtained | 20261111-194737-9ba1 @60404 | `caffeinate -dims ruby tools/gates/gate.rb sword-obtained` |
| no-sword-225 | 20261126-212221-6913 @35338 | `caffeinate -dims ruby tools/gates/gate.rb no-sword-225` |
| b16-seen-west | 20261202-031608-3fb8 @19291 | `caffeinate -dims ruby tools/gates/gate.rb b16-seen-west` |

- `all` plays them in turn.
- no-sword-225 starts in B15 (225/0) with no sword, among enemies (flow-113: no fight and no attack offer without the sword on A or B). Gates added later have numbers only from the flow that added them.
- `--root DIR` sets where the forks go (default `~/.capy/work/runs/gates`). Forks are kept there, about 2 MB each, and show in the viewer's `~/.capy/work/runs/*` runs glob; `--clean` deletes a fork that matched.
- `--check RUN_DIR` checks a fork already played. It refuses a fork of another checkpoint.
- Checkpoint runs are looked up under the `roots` of `gates.json`.
- The exit status is 0 when every number matches. It is 1 on a mismatch, or when the flow has no expected numbers yet.

The numbers repeat only at the same code and the same data. Unlike `bin/koholint fork`, the stub loads no exit bench (`data/exits.json`). It does load the current `data/capabilities.json`, `data/souvenirs.json` and `data/entities.json`, whose changes alter play without a flow bump. A data change that moves a number is stated like a flow change.

`test/gates_test.rb` fails while the current `FLOW_VERSION` has no numbers here, so a flow bump lands with its gates played. A change to the play flow either keeps every number or states the change in its pull request and adds the new numbers to `expected.json` under its `flow_version`.

## Expected numbers

| flow | gate | calls | calls at ≤8 hp | hp lost | deaths | first delivery |
|---|---|---:|---:|---:|---:|---:|
| flow-110 (0533699) | respawn-171 | 81 | 78 | 16 | 0 | 100019 |
| flow-110 | post-gain-172 | 63 | 0 | 4 | 0 | 99292 |
| flow-110 | sword-obtained | 74 | 54 | 8 | 1 | — |
| flow-111 (a07990bb) | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-111 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-111 | sword-obtained | 74 | 54 | 8 | 1 | — |
| flow-112 (9eeb962c) | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-112 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-112 | sword-obtained | 47 | 27 | 8 | 1 | — |
| flow-113 (aca4ffb7) | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-113 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-113 | sword-obtained | 47 | 27 | 8 | 1 | — |
| flow-113 | no-sword-225 | 16 | 2 | 24 | 1 | — |
| flow-114 (ed238902) | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-114 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-114 | sword-obtained | 47 | 27 | 8 | 1 | — |
| flow-114 | no-sword-225 | 16 | 2 | 24 | 1 | — |
| flow-115 (09663735) | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-115 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-115 | sword-obtained | 47 | 27 | 8 | 1 | — |
| flow-115 | no-sword-225 | 19 | 2 | 24 | 1 | — |
| flow-116 | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-116 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-116 | sword-obtained | 47 | 27 | 8 | 1 | — |
| flow-116 | no-sword-225 | 19 | 2 | 24 | 1 | — |
| flow-117 | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-117 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-117 | sword-obtained | 47 | 27 | 8 | 1 | — |
| flow-117 | no-sword-225 | 19 | 2 | 24 | 1 | — |
| flow-118 | respawn-171 | 69 | 0 | 12 | 0 | 100084 |
| flow-118 | post-gain-172 | 65 | 0 | 4 | 0 | 99292 |
| flow-118 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-118 | no-sword-225 | 19 | 5 | 24 | 1 | — |
| flow-119 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-119 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-119 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-119 | no-sword-225 | 19 | 5 | 24 | 1 | — |
| flow-120 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-120 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-120 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-120 | no-sword-225 | 19 | 5 | 24 | 1 | — |
| flow-121 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-121 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-121 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-121 | no-sword-225 | 19 | 5 | 24 | 1 | — |
| flow-122 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-122 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-122 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-122 | no-sword-225 | 19 | 5 | 24 | 1 | — |
| flow-123 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-123 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-123 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-123 | no-sword-225 | 22 | 3 | 24 | 0 | — |
| flow-124 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-124 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-124 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-124 | no-sword-225 | 22 | 3 | 24 | 0 | — |
| flow-125 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-125 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-125 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-125 | no-sword-225 | 22 | 3 | 24 | 0 | — |
| flow-126 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-126 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-126 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-126 | no-sword-225 | 10 | 0 | 4 | 0 | — |
| flow-127 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-127 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-127 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-127 | no-sword-225 | 10 | 0 | 4 | 0 | — |
| flow-127 | b16-seen-west | 95 | 0 | 0 | 0 | — |
| flow-128 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-128 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-128 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-128 | no-sword-225 | 20 | 14 | 20 | 0 | — |
| flow-128 | b16-seen-west | 95 | 0 | 0 | 0 | — |
| flow-129 | respawn-171 | 68 | 0 | 12 | 0 | 100084 |
| flow-129 | post-gain-172 | 64 | 0 | 4 | 0 | 99292 |
| flow-129 | sword-obtained | 33 | 6 | 4 | 0 | — |
| flow-129 | no-sword-225 | 20 | 14 | 20 | 0 | — |
| flow-129 | b16-seen-west | 95 | 0 | 0 | 0 | — |

flow-123 changes no-sword-225 only: explore pushes the B15 urchin through to the lower sand, goes on to C16 (242/0) at 37,794 and gains the sword at 41,177, with no death (flow-122: no sword, 1 death).

flow-124 keeps every number (the item pickup of type 49: its candidate, its touch follow and its objective end).

flow-125 keeps every number (the touch follow replaces the skill of a model call that reads a scene text where the objective's item lies).

flow-126 changes no-sword-225 only, and the gate loses its sword path: flow-125 entered C16 (242/0) at 37,837 and gained the sword at 41,177; flow-126 never enters C16 in the 12,000 frames. The first B15 explore no longer writes (6,7) as a wall, pushes on into the lower sand and stops on damage at (6,7) (flow-125: budget at (4,6)). That damage gives the stub a call and resets the explore chain, so the hand-off moves: on flow-125 the chain hit its 6/6 cap and the stub chose "go right" in B16 (241/0) and C16; on flow-126 the autopilot's nearest untried exit in B16 is the left one, to A16 (240/0), where explore stalls at (3,2) from 40,999 to the end (11 budgets of 600 frames, no push-fact creature there). The lower numbers (10 calls, 4 hp lost) come from that stall, not from a gain. Since flow-126 no gate reaches C16 or the sword without the sword in hand (ROADMAP.md).

flow-127 keeps every number. In no-sword-225 A16 is still unseen when the run enters B16 (38,314), so the exit onto it is not an exit onto a seen screen and the run still turns west; the B16 hand-off of conf-m and conf-n (A16 already seen) is covered by the gate flow-127 adds, b16-seen-west: conf-m entering B16 (241/0) at (0,7), no sword, A16 seen, C16 (242/0) not. On flow-126 code it goes west to A16 at 19,598 and reaches C16 only at 21,790 by way of B16 again, then leaves north and dies (24 calls, 7 at ≤8 hp, 16 hp lost, 1 death). On flow-127 it enters C16 at 19,422, and the stub's talk to the sword at (5,5) plays the owl scene. The stub never takes the item objective, though, and from (5,4) explore then stops `no_frontier` in one frame until the end. The 95 calls come from that stall, and flow-126 code stops the same way from the same state.

flow-128 changes no-sword-225 only, and the gate gets its sword path back. The new clause fires first in C15 (226/0) at 35,915: it walks the frontier instead of the reachable right exit and takes the same exit about 270 frames and 4 hp later (24 to 20 at 36,285). Link loses 4 more in B15 (37,120), so 8 of the 20 hp are lost before B16. The gate enters B16 (241/0) at (0,4) (x 78) at 37,863 with A16 (240/0) and C16 (242/0) both unseen; flow-127 took the left exit there and stalled in A16. flow-128 reads the frontier, nearest first from Link: two of its three B16 explores stop on damage (16 to 8 hp in 87 frames). It enters C16 at 38,291 and gains the sword at 40,851, then goes on to D16, E16, E15, F15, F16 and 254/16, with no death. The higher numbers (20 calls, 14 at ≤8 hp, 20 hp lost) come from those hits and from the rest of the 12,000 frames at 4 hp (one more hit in C16, 8 to 4).

flow-129 keeps every number. In respawn-171 and post-gain-172 Link holds item 12 as the mushroom while the raccoon of B6 (81/0) named the powder, so no need is actionable; a first build that matched the item under any form took that need at the fork frame and delivered 833 and 166 frames later (100,917 and 99,458), which is why a need is actionable only in the form its text named.

What each number counts, from the fork frame on:
- **calls:** decisions the stub answered.
- **calls at ≤8 hp:** those taken at 8 hp or less.
- **hp lost:** health drops between decisions.
- **deaths:** `death` notables.
- **first delivery:** the frame of the first `use_item` that opened a dialogue.

## Reading a fork

- `ruby tools/gates/metrics.rb RUN_DIR` prints the five numbers.
- `ruby tools/gates/timeline.rb RUN_DIR` prints one line per decision, objective, and damaging or blocked action.
