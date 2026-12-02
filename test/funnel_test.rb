require 'minitest/autorun'
require 'json'
require 'tmpdir'
require 'fileutils'
require 'koholint'
require 'koholint/trace'
require_relative '../tools/scoreboard/funnel'

class FunnelTest < Minitest::Test
  STATE = { 'hp' => 24, 'max_hp' => 24, 'game_mode' => 0x0B, 'inventory' => Array.new(10, 0) }.freeze

  def make_run(root, id, flow:, parent: nil)
    dir = File.join(root, id)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'manifest.json'), JSON.generate('flow_version' => flow, 'tag' => id[-4..], **(parent ? { 'parent' => parent } : {})))
    trace = Koholint::Trace.new(File.join(dir, 'trace.jsonl'))
    yield trace
    dir
  end

  def perceive(trace, frame, room, map = 0) = trace.emit(:perception, frame:, state: STATE.merge('room_id' => room, 'map_id' => map), state_hash: 'h')

  def walk(trace, frame, from, crossed) = trace.emit(:action, frame:, skill: 'explore', params: {}, result: { 'from' => { 'room' => from, 'map' => 0, 'row' => 5, 'col' => 6 }, 'to' => { 'room' => 241, 'map' => 0, 'row' => 0, 'col' => 7 }, 'crossed' => crossed })

  def beach(root, id = '20261202-000001-aaaa', flow: 'flow-9')
    make_run(root, id, flow:) do |trace|
      perceive(trace, 100, 163, 16)
      perceive(trace, 200, 225)
      walk(trace, 300, 225, [[5, 6, 'down'], [5, 7, 'right']])
      walk(trace, 400, 226, [[6, 6, 'down']])
      walk(trace, 500, 225, [[5, 6, 'down'], [6, 6, 'right']])
      perceive(trace, 600, 241)
      trace.emit(:place_card, frame: 700, place: [242, 0], people: [], enemies: [], signs: [], objects: [], exits: {})
      trace.emit(:decision, frame: 710, decision_point: 'choose_skill', input: { 'hp' => 24 }, options: [], choice: {}, justification: 'x', confidence: 1.0, agent: 'claude', latency_ms: 0, cost_usd: 0.25)
      trace.emit(:item_gained, frame: 800, item: 4, name: 'shield', place: [242, 0], held: [4])
      trace.emit(:item_gained, frame: 900, item: 1, name: 'sword', place: [242, 0], held: [1, 4])
      perceive(trace, 950, 241)
      perceive(trace, 1000, 144)
      trace.emit(:item_gained, frame: 1100, item: 12, name: 'mushroom', place: [144, 0], held: [1, 4, 12])
      trace.emit(:stop, frame: 1200, reason: 'dollars')
    end
  end

  def data = { 'places_at' => [150, 650, 5000], 'stages' => JSON.parse(File.read(Scoreboard::Funnel::DATA))['stages'] }

  def test_the_shipped_stages_validate
    assert_equal %w[sand b16 c16 sword after_sword a10 key_item dungeon], Scoreboard::Funnel.load['stages'].map { |stage| stage['id'] }
  end

  def test_a_run_reaches_each_stage_at_its_first_event
    Dir.mktmpdir do |root|
      result = Scoreboard::Funnel.run(beach(root), data)
      assert_equal({ 'sand' => 500, 'b16' => 600, 'c16' => 700, 'sword' => 900, 'after_sword' => 1000, 'a10' => 1000, 'key_item' => 1100, 'dungeon' => nil }, result[:stages])
      assert_equal [[], ['dungeon']], result.values_at(:held_by, :unknown)
      assert_equal({ 'sword' => 1, 'key_item' => 12 }, result[:items])
      assert_equal({ 150 => 1, 650 => 3, 5000 => nil }, result[:places_at])
      assert_equal [1200, 0.25], result.values_at(:frames, :usd)
    end
  end

  def test_a_stage_after_an_unreached_stage_is_unreached
    Dir.mktmpdir do |root|
      dir = make_run(root, '20261202-000002-bbbb', flow: 'flow-9') do |trace|
        perceive(trace, 100, 144)
        trace.emit(:item_gained, frame: 200, item: 12, name: 'mushroom', place: [144, 0], held: [12])
      end
      stages = Scoreboard::Funnel.run(dir, data)[:stages]
      assert_equal [nil, nil, nil], stages.values_at('sword', 'a10', 'key_item')
    end
  end

  def test_a_place_after_a_stage_counts_a_revisit
    Dir.mktmpdir do |root|
      dir = make_run(root, '20261202-000006-ffff', flow: 'flow-9') do |trace|
        perceive(trace, 100, 144)
        perceive(trace, 150, 145)
        trace.emit(:item_gained, frame: 200, item: 1, name: 'sword', place: [145, 0], held: [1])
        perceive(trace, 300, 145)
        perceive(trace, 400, 144)
      end
      assert_equal [200, nil, 400], Scoreboard::Funnel.run(dir, data)[:stages].values_at('sword', 'after_sword', 'a10')
    end
  end

  def test_an_item_held_without_its_gain_reads_as_an_upper_bound
    Dir.mktmpdir do |root|
      dir = make_run(root, '20261202-000007-abab', flow: 'flow-9', parent: { 'id' => 'old', 'frame' => 50 }) do |trace|
        perceive(trace, 100, 144)
        perceive(trace, 300, 145, 'item_a' => 1, 'item_b' => 0)
        perceive(trace, 400, 146)
        trace.emit(:item_gained, frame: 500, item: 12, name: 'mushroom', place: [146, 0], held: [1, 4, 12])
      end
      result = Scoreboard::Funnel.run(dir, data)
      assert_equal [300, 400, 500], result[:stages].values_at('sword', 'after_sword', 'key_item')
      assert_equal ['sword'], result[:held_by]
      table = Scoreboard::Funnel.table({ summary: [], runs: [result], data: })
      assert_includes table, '| <=300 | 400 |'
      assert_includes table, '| n/a |'
    end
  end

  def test_the_summary_counts_from_boot_runs_per_flow_and_takes_medians
    Dir.mktmpdir do |root|
      runs = [beach(root, '20261202-000001-aaaa'), beach(root, '20261202-000003-cccc', flow: 'flow-10'),
              make_run(root, '20261202-000004-dddd', flow: 'flow-10') { |trace| perceive(trace, 100, 225) },
              make_run(root, '20261202-000005-eeee', flow: 'flow-10', parent: { 'id' => 'x', 'frame' => 50 }) { |trace| perceive(trace, 100, 225) }]
      summary = Scoreboard::Funnel.summary(runs.map { |dir| Scoreboard::Funnel.run(dir, data) }, data)
      assert_equal [['flow-9', 1], ['flow-10', 2]], summary.map { |row| [row[:flow], row[:runs]] }
      assert_equal({ reached: 1, median: 900 }, summary.last[:stages]['sword'])
      assert_equal 0.13, summary.last[:usd]
      assert_equal({ na: true }, summary.last[:stages]['dungeon'])
      assert_equal({ runs: 1, median: 3 }, summary.last[:places_at][650])
    end
  end

  def decide(trace, frame, justification, agent: 'delegated', **extra)
    trace.emit(:decision, frame:, decision_point: 'choose_skill', input: { 'hp' => 24 }, options: [], choice: {}, justification:, confidence: 1.0, agent:, latency_ms: 0, cost_usd: 0.0, **extra)
  end

  def test_the_model_share_splits_play_decisions_frames_and_objectives
    Dir.mktmpdir do |root|
      dirs = [make_run(root, '20261202-000008-cdcd', flow: 'flow-9') do |trace|
        decide(trace, 0, 'boot script', agent: 'start_game')
        trace.emit(:objective, frame: 100, id: 'obj-1', status: 'started', title: 'Explore', predicate: { 'kind' => 'new_place' }, autopilot: true)
        decide(trace, 100, 'autopilot: explore again (1/3)')
        decide(trace, 400, 'Head north', agent: 'claude')
        trace.emit(:objective, frame: 500, id: 'obj-2', status: 'started', title: 'Talk', predicate: { 'kind' => 'new_text' }, candidate: 'person-3-5')
        trace.emit(:objective, frame: 500, id: 'obj-2', status: 'achieved', predicate: { 'kind' => 'new_text' })
        decide(trace, 500, 'automatic dialogue advance')
        decide(trace, 550, "revisit npc: entity type 62 at (3,5), round 1 (replaces the model's choice advance_dialogue)", agent: 'claude')
        decide(trace, 600, 'call cancelled', agent: 'claude', fallback: true)
        decide(trace, 630, 'map: waiting for the screen to settle')
        decide(trace, 900, 'new words')
        trace.emit(:stop, frame: 1000, reason: 'dollars')
      end, make_run(root, '20261202-000009-efef', flow: 'flow-9', parent: { 'id' => 'x', 'frame' => 200 }) do |trace|
        decide(trace, 100, 'Old choice', agent: 'claude')
        decide(trace, 200, 'loop in 1-0, 2-0: explore here')
        trace.emit(:stop, frame: 300, reason: 'dollars')
      end]
      own, fork = dirs.map { |dir| Scoreboard::Funnel.run(dir, data) }
      assert_equal({ decisions: { mechanical: 3, harness: 2, model: 1, replacement: 1, failed: 1 }, frames: { mechanical: 420, harness: 400, model: 100, replacement: 50, failed: 30 },
                     objectives: { harness: 1, model: 1 }, other: 1 }, own[:share])
      assert_equal({ decisions: { harness: 1 }, frames: { harness: 100 }, objectives: {}, other: 0 }, fork[:share])
      assert_equal [4, '25/50/25', '18/73/9', '50/50'], Scoreboard::Funnel.share_cells(own[:share])
      report = Scoreboard::Funnel.summary([own, fork], data)
      table = Scoreboard::Funnel.table({ summary: report, runs: [own, fork], data: })
      assert_includes table, '| flow-9 | 1 | 4 | 25/50/25 | 18/73/9 | 50/50 |'
      assert_includes table, "Harness decisions no family of Measure names ('other harness text', counted as harness): 1 (flow-9 1)."
      assert_includes table, '| 20261202-000009-efef | efef | flow-9 | x@200 | 1 | - | - | - |'
    end
  end

  def test_the_validator_names_each_broken_stage
    broken = { 'places_at' => [30, 10], 'stages' => [{ 'id' => 'a', 'kind' => 'place', 'source' => 's' }, { 'id' => 'a', 'kind' => 'teleport', 'source' => '' },
                                                     { 'id' => 'b', 'kind' => 'new_place', 'after' => 'zzz', 'source' => 's' }] }
    errors = Scoreboard::Funnel.errors(broken)
    assert_includes errors, 'places_at must be ascending positive integers'
    assert_includes errors, 'a: place missing'
    assert_includes errors, 'stage "a": id must be a new non-empty string'
    assert_includes errors, 'a: unknown kind "teleport"'
    assert_includes errors, 'a: source missing'
    assert_includes errors, 'b: after must name an earlier stage'
  end
end
