# $0 stub gates

A gate forks a checkpoint run and plays it for 12000 frames with a stub in place of the model (`stub.rb`), so it costs nothing and gives the same numbers at the same code. The gate then checks five numbers against `expected.json` for the run's `flow_version`.

The stub picks a souvenir first, else a person or thing Link holds other items for, else a new place. When that person or thing is in another place, an untried exit of the current place (not the assumed way back) comes before it. It tries the objective's person (`talk_to`, then `touch`), closes map and menu screens, and explores otherwise.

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

`test/gates_test.rb` fails while the current `FLOW_VERSION` has no numbers in `expected.json`, so a flow bump lands with its gates played. A change to the play flow either keeps every number or states the change in its pull request and adds the new numbers to `expected.json` under its `flow_version`.

## Expected numbers

`expected.json` holds them per `flow_version` and gate; what moved a number is in the pull request that moved it.

flow-130 moved respawn-171 to 62 calls at ≤8 hp: explore leaves 189/10 sooner, enemies further on are in other phases and one extra 4 hp hit crosses the 8 hp line, so the stub's wait loop in 162/14 after the delivery counts as low-hp calls. No hole and no fall; the delivery still happens, 55 frames earlier.

What each number counts, from the fork frame on:
- **calls:** decisions the stub answered.
- **calls at ≤8 hp:** those taken at 8 hp or less.
- **hp lost:** health drops between decisions.
- **deaths:** `death` notables.
- **first delivery:** the frame of the first `use_item` that opened a dialogue.

## Reading a fork

- `ruby tools/gates/metrics.rb RUN_DIR` prints the five numbers.
- `ruby tools/gates/timeline.rb RUN_DIR` prints one line per decision, objective, and damaging or blocked action.
