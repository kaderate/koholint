require_relative 'test_helper'
require 'tmpdir'
require 'json'
require 'koholint/summary'
require 'koholint/run'

class SummaryTest < Minitest::Test
  STATE = { 'hp' => 16, 'max_hp' => 24, 'milestone' => 'none', 'room_id' => 163, 'map_id' => 16 }.freeze

  def with_run
    Dir.mktmpdir do |dir|
      rom = File.join(dir, 'game.gbc')
      File.binwrite(rom, 'rom')
      yield Koholint::Run.create(root: dir, flow_version: 'f', budget: {}, rom_path: rom)
    end
  end

  def test_summary_is_derived_from_trace_only
    with_run do |run|
      t = run.trace
      t.emit(:perception, frame: 0, state: STATE, state_hash: 'h')
      t.emit(:decision, frame: 0, decision_point: 'move', input: {}, options: [], choice: {}, justification: 'j', confidence: 1.0,
                        agent: 'a', latency_ms: 5, cost_usd: 0.25)
      t.emit(:decision, frame: 30, decision_point: 'move', input: {}, options: [], choice: {}, justification: 'j', confidence: 1.0,
                        agent: 'a', latency_ms: 5, cost_usd: 0.5)
      t.emit(:objective, frame: 40, id: 'find-sword', status: 'started', predicate: 'item sword')
      t.emit(:notable, frame: 50, kind: 'new_room', detail: '163/16')
      t.emit(:perception, frame: 60, state: STATE, state_hash: 'h2')
      assert_equal({ health: 'progressing', hearts: 2.0, max_hearts: 3.0, objective: 'find-sword',
                     last_notable: { 'kind' => 'new_room', 'detail' => '163/16' }, highest_milestone: 'none',
                     frames: 60, cost_usd: 0.75 }, Koholint::Summary.for(run))
    end
  end

  def test_a_fork_reports_its_own_cost_and_the_inherited_cost_apart
    Dir.mktmpdir do |dir|
      rom = File.join(dir, 'game.gbc')
      File.binwrite(rom, 'rom')
      run = Koholint::Run.create(root: dir, flow_version: 'f', budget: {}, rom_path: rom, parent: { 'id' => 'p', 'frame' => 30 })
      decide(run.trace, 10, 'claude', 5, 4.0)
      decide(run.trace, 30, 'claude', 5, 1.5)
      decide(run.trace, 40, 'claude', 5, 0.5)
      assert_equal [2.0, 4.0], Koholint::Summary.for(run).values_at(:cost_usd, :inherited_cost_usd)
    end
  end

  def test_highest_milestone_keeps_the_best_perceived
    with_run do |run|
      run.trace.emit(:perception, frame: 0, state: STATE, state_hash: 'h')
      run.trace.emit(:perception, frame: 5, state: STATE.merge('milestone' => 'shield'), state_hash: 'h')
      run.trace.emit(:perception, frame: 9, state: STATE, state_hash: 'h')
      assert_equal 'shield', Koholint::Summary.for(run)[:highest_milestone]
    end
  end

  def test_health_is_stopped_after_a_stop_event
    with_run do |run|
      run.trace.emit(:stop, frame: 10, reason: 'frames')
      assert_equal 'stopped', Koholint::Summary.for(run)[:health]
    end
  end

  def test_health_is_dead_at_zero_hp
    with_run do |run|
      run.trace.emit(:perception, frame: 5, state: STATE.merge('hp' => 0), state_hash: 'h')
      assert_equal 'dead', Koholint::Summary.for(run)[:health]
    end
  end

  def test_health_is_stalled_without_notable_events_for_a_long_time
    with_run do |run|
      run.trace.emit(:perception, frame: 0, state: STATE, state_hash: 'h')
      run.trace.emit(:perception, frame: Koholint::Summary::STALL_FRAMES, state: STATE, state_hash: 'h')
      assert_equal 'stalled', Koholint::Summary.for(run)[:health]
    end
  end

  def test_a_diagnostic_notable_is_not_progress_and_not_last_notable
    with_run do |run|
      run.trace.emit(:perception, frame: 0, state: STATE, state_hash: 'h')
      run.trace.emit(:notable, frame: 10, kind: 'grid_overlay_stuck', detail: [1, 2])
      run.trace.emit(:perception, frame: 4000, state: STATE, state_hash: 'h')
      summary = Koholint::Summary.for(run)
      assert_equal 'stalled', summary[:health]
      assert_nil summary[:last_notable]
    end
  end

  def test_a_real_notable_after_a_diagnostic_is_progress
    with_run do |run|
      run.trace.emit(:perception, frame: 0, state: STATE, state_hash: 'h')
      run.trace.emit(:notable, frame: 3900, kind: 'new_room', detail: 'x')
      run.trace.emit(:notable, frame: 3950, kind: 'grid_overlay_stuck', detail: [1, 2])
      run.trace.emit(:perception, frame: 4000, state: STATE, state_hash: 'h')
      summary = Koholint::Summary.for(run)
      assert_equal 'progressing', summary[:health]
      assert_equal 'new_room', summary[:last_notable]['kind']
    end
  end

  def test_empty_trace_summary
    with_run do |run|
      assert_equal 'progressing', Koholint::Summary.for(run)[:health]
      assert_equal 0, Koholint::Summary.for(run)[:frames]
    end
  end

  PLAYING = STATE.merge('game_mode' => 0x0B, 'game_submode' => 7)

  def decide(trace, frame, agent, latency_ms, cost_usd, **extra)
    trace.emit(:decision, frame:, decision_point: 'choose_skill', input: {}, options: [], choice: {}, justification: 'j', confidence: 1.0,
                          agent:, latency_ms:, cost_usd:, **extra)
  end

  def test_model_calls_exclude_scripted_agents_and_free_delegated_advances
    with_run do |run|
      t = run.trace
      decide(t, 0, 'start_game', 0, 0.0)
      decide(t, 1, 'walk_and_talk', 0, 0.0)
      decide(t, 2, 'delegated', 0, 0.0)
      decide(t, 3, 'delegated', 0, 0.02, prompt_sha: 'a' * 64)
      decide(t, 4, 'claude', 4000, 0.01)
      decide(t, 5, 'claude', 0, 0.0, fallback: true)
      calls = Koholint::Trace.read(File.join(run.dir, 'trace.jsonl')).select { |e| Koholint::Summary.model_call?(e) }
      assert_equal [3, 4, 5], calls.map { |e| e['frame'] }
    end
  end

  def test_capability_uses_count_uses_and_cleared_objects_after_the_fork_frame
    use = ->(frame, effect, after) { { 'type' => 'action', 'frame' => frame, 'skill' => 'sword_on_object_92', 'params' => {}, 'result' => { 'capability' => { 'id' => 'sword-on-object-92', 'version' => 3 }, 'effect' => effect, 'object_before' => 92, 'object_after' => after, 'frames' => 70 } } }
    events = [use.(5, true, 4), use.(20, true, 4), use.(30, false, 92), { 'type' => 'action', 'frame' => 40, 'skill' => 'walk', 'params' => {}, 'result' => {} }]
    assert_equal({ 'sword-on-object-92@3' => { uses: 3, cleared: 2 } }, Koholint::Summary.capability_uses(events))
    assert_equal({ 'sword-on-object-92@3' => { uses: 2, cleared: 1 } }, Koholint::Summary.capability_uses(events, since: 10))
  end

  def test_record_derives_the_run_summary_from_manifest_and_trace
    with_run do |run|
      run.manifest.merge!('tag' => 'exp', 'model' => 'sonnet', 'harness_sha' => 'abc')
      run.write_manifest
      t = run.trace
      t.emit(:perception, frame: 0, state: STATE.merge('room_id' => 0, 'map_id' => 0, 'game_mode' => 1), state_hash: 'h')
      t.emit(:perception, frame: 10, state: PLAYING, state_hash: 'h')
      [1000, 3000, 2000, 5000].each_with_index { |ms, n| decide(t, 20 + n, 'claude', ms, 0.25) }
      decide(t, 30, 'start_game', 0, 0.0)
      t.emit(:objective, frame: 40, id: 'obj-1', status: 'started', predicate: {})
      t.emit(:objective, frame: 50, id: 'obj-1', status: 'achieved', predicate: {})
      t.emit(:objective, frame: 50, id: 'obj-1', status: 'achieved', predicate: {})
      t.emit(:objective, frame: 50, id: 'obj-2', status: 'started', predicate: {})
      t.emit(:perception, frame: 1000, state: PLAYING.merge('room_id' => 1, 'milestone' => 'shield'), state_hash: 'h')
      t.emit(:stop, frame: 2000, reason: 'dollars')
      assert_equal({ v: Koholint::Summary::VERSION, run_id: run.id, flow_version: 'f', tag: 'exp', harness_sha: 'abc', prompts_sha: run.manifest['prompts_sha'], model: 'sonnet',
                     autopilot: nil, capabilities: run.manifest['capabilities'], frames: 2000, dollars: 1.0, calls: 4, calls_per_1000f: 2.0, usd_per_1000f: 0.5,
                     latency_ms: { median: 3000, p90: 5000 }, highest_milestone: 'shield', milestones: [{ name: 'shield', frame: 1000 }], held: ['shield'], places_seen: 2,
                     objectives: { count: 2, achieved: 1 }, stop_reason: 'dollars', symptoms: [], starred: false,
                     cost_by_skill: { 'choose_skill' => { calls: 4, usd: 1.0 } }, decisions_by_agent: { 'claude' => 4, 'start_game' => 1 },
                     usage: { goal_changes: 0, leads: { high: 0, normal: 0, low: 0, tip: 0 }, lead_rejected: 0, objectives_by_kind: { 'unknown' => 2 },
                              because_used: 0, talks: 0, talks_to_known: 0, dialogues: 0, not_ready_frames: 0, not_ready_waits: 0, deaths: 0, damage_events: 0, stuck_events: 0, frontier_first: 0, needs: {},
                              chests_opened: 0, rupees: nil, autopilot_decisions: 0, chain_max: 0, left_with_unexhausted_people: 0 }, capability_uses: {},
                     puzzles: { open: 0, by_place: {} } },
                   Koholint::Summary.record(run.dir))
    end
  end

  def test_milestones_are_the_first_gains_named_by_the_catalogue_and_held_names_each_form
    events = [{ 'type' => 'item_gained', 'frame' => 3906, 'item' => 4, 'name' => 'shield' },
              { 'type' => 'item_gained', 'frame' => 91_615, 'item' => 12, 'name' => 'magic powder?' },
              { 'type' => 'item_gained', 'frame' => 100_134, 'item' => 12, 'name' => 'magic powder', 'form' => 'magic powder' },
              { 'type' => 'item_gained', 'frame' => 100_200, 'item' => 4, 'name' => 'shield' },
              { 'type' => 'perception', 'frame' => 100_300, 'state' => PLAYING.merge('item_a' => 1, 'item_b' => 12, 'inventory' => [4] + Array.new(9, 0), 'magic_powder' => 20) }]
    assert_equal [{ name: 'shield', frame: 3906 }, { name: 'mushroom?', frame: 91_615 }, { name: 'magic powder?', frame: 100_134 }], Koholint::Summary.milestones(events)
    assert_equal ['sword', 'shield', 'magic powder?'], Koholint::Summary.held(events)
    assert_empty Koholint::Summary.held([])
    sword = { 'type' => 'perception', 'frame' => 60_404, 'state' => PLAYING.merge('milestone' => 'sword') }
    assert_equal %w[shield sword mushroom? magic\ powder?], Koholint::Summary.milestones(events.insert(1, sword)).map { |milestone| milestone[:name] }
    assert_equal [{ name: 'shield', frame: 10 }], Koholint::Summary.milestones([{ 'type' => 'perception', 'frame' => 10, 'state' => PLAYING.merge('milestone' => 'shield') }])
  end

  def test_puzzles_are_counted_once_per_id_by_place_and_kind
    events = [{ 'type' => 'puzzle', 'id' => 'unexpected_arrival-81-0-up', 'kind' => 'unexpected_arrival', 'place' => [81, 0] },
              { 'type' => 'puzzle', 'id' => 'unexpected_arrival-81-0-up', 'kind' => 'unexpected_arrival', 'place' => [81, 0] },
              { 'type' => 'puzzle', 'id' => 'contradiction-81-0-left', 'kind' => 'contradiction', 'place' => [81, 0] },
              { 'type' => 'puzzle', 'id' => 'refuted-99-0-down', 'kind' => 'refuted', 'place' => [99, 0] }]
    assert_equal({ open: 3, by_place: { '81-0' => { 'unexpected_arrival' => 1, 'contradiction' => 1 }, '99-0' => { 'refuted' => 1 } } }, Koholint::Summary.puzzles(events))
  end

  def test_leaving_a_place_before_its_people_repeat_themselves_is_a_symptom
    house = PLAYING.merge('room_id' => 163, 'map_id' => 16)
    talk = lambda do |type, row, col, conversation|
      [{ 'type' => 'action', 'frame' => 0, 'skill' => 'talk_to', 'params' => { 'row' => row, 'col' => col },
         'result' => { 'talked' => true, 'stopped_by' => 'done', 'from' => { 'room' => 163, 'map' => 16 }, 'entity' => { 'type' => type } } },
       { 'type' => 'dialogue', 'frame' => 0, 'place' => [163, 16], 'text' => "Words of #{conversation}.", 'conversation' => conversation }]
    end
    events = [{ 'type' => 'perception', 'frame' => 10, 'state' => house },
              { 'type' => 'place_card', 'frame' => 10, 'place' => [163, 16], 'people' => [{ 'type' => 62, 'verified' => true }, { 'type' => 63, 'verified' => true }] },
              *talk.(62, 3, 5, 'm' * 16), *talk.(62, 3, 5, 'm' * 16), *talk.(63, 4, 7, 't' * 16),
              { 'type' => 'perception', 'frame' => 500, 'state' => PLAYING.merge('room_id' => 162, 'map_id' => 0) },
              { 'type' => 'perception', 'frame' => 600, 'state' => house }, *talk.(63, 4, 7, 't' * 16), *talk.(63, 4, 7, 't' * 16),
              { 'type' => 'perception', 'frame' => 900, 'state' => PLAYING.merge('room_id' => 162, 'map_id' => 0) }]
    assert_equal [{ frame: 500, place: [163, 16], people: [63] }], Koholint::Summary.unexhausted_departures(events)
    assert_equal [{ kind: 'left_with_unexhausted_people', count: 1, evidence: [{ frame: 500, place: [163, 16], people: [63] }] }],
                 Koholint::Summary.symptoms(Koholint::Summary.unexhausted_departures(events))
  end

  def test_write_stores_the_record_and_sees_a_star
    with_run do |run|
      File.write(File.join(run.dir, 'star.json'), '{}')
      Koholint::Summary.write(run.dir)
      summary = JSON.parse(File.read(File.join(run.dir, 'summary.json')))
      assert_equal [true, 0, nil, nil], summary.values_at('starred', 'calls', 'calls_per_1000f', 'stop_reason')
      assert_equal({ 'median' => nil, 'p90' => nil }, summary['latency_ms'])
    end
  end

  def talk(trace, frame, room, row, col)
    trace.emit(:action, frame:, skill: 'talk_to', params: { row:, col: }, result: { from: { room:, map: 16 } })
  end

  def test_record_measures_cost_by_skill_free_decisions_and_feature_usage
    with_run do |run|
      t = run.trace
      t.emit(:decision, frame: 0, decision_point: 'choose_objective', input: {}, options: [], choice: { title: 'x' }, justification: 'j',
                        confidence: 1.0, agent: 'claude', latency_ms: 5, cost_usd: 0.1)
      decide(t, 1, 'claude', 5, 0.2, choice: { skill: 'walk', params: {} })
      decide(t, 2, 'claude', 5, 0.3, choice: { skill: 'walk', params: {} })
      decide(t, 3, 'delegated', 0, 0.0, choice: { skill: 'advance_dialogue', params: {} })
      decide(t, 4, 'start_game', 0, 0.0)
      t.emit(:goal, frame: 5, text: 'a')
      t.emit(:goal, frame: 6, text: 'b')
      t.emit(:goal, frame: 7, text: 'c')
      t.emit(:lead, frame: 8, id: 'lead-1', place: [1, 16], source: nil, quote: 'q', claim: 'c', importance: 'high')
      t.emit(:lead, frame: 8, id: 'lead-2', place: [1, 16], source: nil, quote: 'q', claim: 'c', importance: 'normal')
      t.emit(:notable, frame: 8, kind: 'lead_rejected', detail: '1 leads')
      t.emit(:objective, frame: 9, id: 'obj-1', status: 'started', predicate: { kind: 'dialogue_closed' }, because: 'lead-1')
      t.emit(:objective, frame: 9, id: 'obj-1', status: 'achieved', predicate: { kind: 'dialogue_closed' })
      t.emit(:objective, frame: 9, id: 'obj-2', status: 'started', predicate: { kind: 'dialogue_closed' })
      talk(t, 10, 1, 2, 3)
      talk(t, 11, 1, 2, 3)
      talk(t, 12, 2, 2, 3)
      talk(t, 13, 1, 2, 4)
      t.emit(:dialogue, frame: 14, place: [1, 16], text: 'a', source: 'agent', page: 1)
      t.emit(:dialogue, frame: 14, place: [1, 16], text: 'b', source: 'agent', page: 2)
      t.emit(:dialogue, frame: 15, place: [1, 16], text: 'c', source: 'agent', page: 1)
      t.emit(:perception, frame: 60, state: PLAYING, not_ready_frames: 3)
      t.emit(:notable, frame: 99, kind: 'not_ready_wait', detail: { frames: 38, reason: 'transition' })
      t.emit(:perception, frame: 99, state: PLAYING, not_ready_frames: 38)
      t.emit(:notable, frame: 120, kind: 'damage', detail: 'hp 24 -> 20')
      t.emit(:notable, frame: 130, kind: 'damage', detail: 'hp 20 -> 0')
      t.emit(:notable, frame: 140, kind: 'death', detail: 'game over: save and continue')
      t.emit(:notable, frame: 150, kind: 'stuck', detail: '6 results in 165-16 without a new cell (1 times here)')
      t.emit(:notable, frame: 152, kind: 'frontier_first', detail: { place: [241, 0], firings: [{ cell: [3, 1], sides: ['right'], frame: 151 }, { cell: [3, 2], sides: ['right'], frame: 152 }] })
      t.emit(:notable, frame: 153, kind: 'need', detail: { event: 'opened', place: [81, 0], person: 63, item: 12 })
      t.emit(:notable, frame: 154, kind: 'need', detail: { event: 'offered', place: [81, 0], person: 63, item: 12 })
      t.emit(:perception, frame: 160, state: PLAYING.merge('rupees' => 12))
      t.emit(:chest_opened, frame: 170, place: [1, 16], cell: [2, 3])
      t.emit(:perception, frame: 180, state: PLAYING)
      record = Koholint::Summary.record(run.dir)
      assert_equal({ 'choose_objective' => { calls: 1, usd: 0.1 }, 'walk' => { calls: 2, usd: 0.5 } }, record[:cost_by_skill])
      assert_equal({ 'claude' => 3, 'delegated' => 1, 'start_game' => 1 }, record[:decisions_by_agent])
      assert_equal({ goal_changes: 2, leads: { high: 1, normal: 1, low: 0, tip: 0 }, lead_rejected: 1, objectives_by_kind: { 'dialogue_closed' => 2 },
                     because_used: 1, talks: 4, talks_to_known: 1, dialogues: 2, not_ready_frames: 41, not_ready_waits: 1,
                     deaths: 1, damage_events: 2, stuck_events: 1, frontier_first: 2, needs: { 'opened' => 1, 'offered' => 1 }, chests_opened: 1, rupees: 12, autopilot_decisions: 0, chain_max: 0,
                     left_with_unexhausted_people: 0 }, record[:usage])
    end
  end

  def test_usage_counts_autopilot_decisions_and_the_longest_chain
    with_run do |run|
      run.manifest['autopilot'] = true
      run.write_manifest
      t = run.trace
      pattern = [false, true, true, false, true, true, true, false]
      pattern.each_with_index do |free, frame|
        t.emit(:decision, frame:, decision_point: 'choose_skill', input: {}, options: [], choice: { skill: 'explore', params: {} }, justification: 'j',
                          confidence: 1.0, agent: free ? 'delegated' : 'claude', latency_ms: 0, cost_usd: free ? 0.0 : 0.1, **(free ? { autopilot: true } : {}))
      end
      record = Koholint::Summary.record(run.dir)
      assert_equal [5, 3], record[:usage].values_at(:autopilot_decisions, :chain_max)
      assert_equal [true, 3, { 'claude' => 3, 'delegated' => 5 }], [record[:autopilot], record[:calls], record[:decisions_by_agent]]
      assert_equal({ 'explore' => { calls: 3, usd: 0.3 } }, record[:cost_by_skill])
    end
  end

  def test_diagnostic_notables_are_not_progress
    %w[grid_overlay_stuck lead_leak lead_rejected not_ready_wait revisit unknown_mode].each { |kind| refute Koholint::Summary.progress?({ 'type' => 'notable', 'kind' => kind }), kind }
    assert Koholint::Summary.progress?({ 'type' => 'notable', 'kind' => 'other' })
  end
end
