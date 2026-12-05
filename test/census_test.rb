require_relative 'test_helper'
require 'digest'
require 'json'
require 'tmpdir'
require 'fileutils'
require 'koholint/trace'
require 'koholint/viewer/census'

class CensusTest < Minitest::Test
  STATE = { 'hp' => 24, 'max_hp' => 24, 'game_mode' => 0x0B, 'inventory' => Array.new(10, 0) }.freeze

  def make_run(root, id, flow:, c16:, parent: nil, death: false)
    dir = File.join(root, id)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'manifest.json'), JSON.generate('flow_version' => flow, **(parent ? { 'parent' => parent } : {})))
    trace = Koholint::Trace.new(File.join(dir, 'trace.jsonl'))
    trace.emit(:perception, frame: 100, state: STATE.merge('room_id' => 241, 'map_id' => 0), state_hash: 'h')
    trace.emit(:perception, frame: c16, state: STATE.merge('room_id' => 242, 'map_id' => 0), state_hash: 'h')
    trace.emit(:decision, frame: c16 + 5, decision_point: 'choose_skill', input: {}, options: [], choice: {}, justification: 'x', confidence: 1.0, agent: 'claude', latency_ms: 0, cost_usd: 0.5)
    trace.emit(:notable, frame: c16 + 10, kind: 'death', detail: 'hp 0') if death
    trace.emit(:stop, frame: c16 + 100, reason: 'dollars')
    dir
  end

  def test_a_run_is_set_beside_the_medians_of_the_from_boot_runs_of_its_flow_and_never_its_own
    Dir.mktmpdir do |root|
      runs = [make_run(root, '20261201-000000-aaaa', flow: 'flow-9', c16: 700), make_run(root, '20261201-000001-bbbb', flow: 'flow-9', c16: 900),
              make_run(root, '20261201-000002-cccc', flow: 'flow-9', c16: 5000, parent: { 'id' => '20261201-000000-aaaa', 'frame' => 650 }),
              make_run(root, '20261201-000003-dddd', flow: 'flow-9', c16: 300)]
      census = Koholint::Viewer::Census.new(File.join(root, '.cache'))
      result = census.for(runs.last, runs)
      assert_equal ['flow-9', 2], result.values_at(:flow, :runs)
      c16 = result[:stages].find { |stage| stage[:id] == 'c16' }
      assert_equal({ id: 'c16', label: 'C16', na: false, reached: 2, median: 800, min: 700, max: 900, frame: 300, bound: false }, c16)
      assert(result[:stages].find { |stage| stage[:id] == 'dungeon' }[:na])
    end
  end

  def test_a_flow_with_too_few_from_boot_runs_falls_back_on_the_latest_flow_that_has_enough
    Dir.mktmpdir do |root|
      runs = [make_run(root, '20261201-000000-aaaa', flow: 'flow-9', c16: 700), make_run(root, '20261201-000001-bbbb', flow: 'flow-9', c16: 900),
              make_run(root, '20261201-000002-cccc', flow: 'flow-8', c16: 400), make_run(root, '20261201-000003-dddd', flow: 'flow-8', c16: 500),
              make_run(root, '20261201-000004-eeee', flow: 'flow-10', c16: 600), make_run(root, '20261201-000005-ffff', flow: 'flow-10', c16: 650)]
      result = Koholint::Viewer::Census.new(File.join(root, '.cache')).for(runs.last, runs)
      assert_equal ['flow-9', 'flow-10', 2], result.values_at(:flow, :own_flow, :runs)
    end
  end

  def test_a_lap_measures_each_arm_from_its_trace_and_checks_the_criterion_hash
    Dir.mktmpdir do |root|
      folder = File.join(root, 'KOHO-1')
      parent = { 'id' => '20261201-000000-aaaa', 'frame' => 650 }
      base = make_run(folder, '20261201-000001-bbbb', flow: 'flow-9', c16: 900, parent:)
      cand = make_run(folder, '20261201-000002-cccc', flow: 'flow-9', c16: 700, parent:, death: true)
      File.write(File.join(folder, 'criterion.md'), "C16 in 2 of 3 forks\n")
      sha = Digest::SHA256.file(File.join(folder, 'criterion.md')).hexdigest
      lap = { lap: 3, thread: 'KOHO-1', pr: 'kaderate/koholint#9', criterion: { file: 'criterion.md', sha256: sha },
              arms: [{ run: File.basename(base), role: 'baseline' }, { run: File.basename(cand), role: 'candidate' }, { run: 'gone', role: 'candidate' }], verdict: 'open' }
      File.write(File.join(folder, 'lap.json'), JSON.generate(lap))
      find = ->(id) { [base, cand].find { |dir| File.basename(dir) == id } }
      laps = Koholint::Viewer::Census.new(File.join(root, '.cache')).laps([folder], find)
      assert_equal 1, laps.size
      got = laps.first
      assert_equal [[], 3, 'kaderate/koholint#9', 'open'], got.values_at(:errors, :lap, :pr, :verdict)
      assert_equal [true, true, "C16 in 2 of 3 forks\n"], got[:criterion].values_at(:found, :matches, :text)
      assert_equal [350, 0.5, 1, 0, 'C16', 900, 100], got[:arms][0].values_at(:frames, :usd, :new_places, :deaths).push(got[:arms][0][:stage][:label], got[:arms][0][:stage][:frame], got[:arms][0][:model_share])
      assert_equal [1, 1], got[:arms][1].values_at(:deaths, :new_places)
      refute got[:arms][0][:stage][:inherited], 'C16 reached after the fork'
      assert_equal({ run: 'gone', role: 'candidate', ref: nil, found: false }, got[:arms][2])

      File.write(File.join(folder, 'criterion.md'), "C16 in 1 of 3 forks\n")
      refute Koholint::Viewer::Census.new(File.join(root, '.cache')).laps([folder], find).first[:criterion][:matches]
    end
  end

  def test_a_lap_json_missing_its_fields_is_shown_with_every_error_named
    errors = Koholint::Viewer::Census.lap_errors({ 'pr' => '164', 'criterion' => { 'file' => '../x', 'sha256' => 'abc' }, 'arms' => [] })
    assert_equal ['pr must be "owner/repo#N" or null', 'criterion must be { file, sha256 }', 'criterion file must stay in the lap folder',
                  'arms must be a non-empty list of { run, role }', 'verdict must be a string'], errors
    assert_equal ['lap.json must be an object'], Koholint::Viewer::Census.lap_errors([])
  end
end
