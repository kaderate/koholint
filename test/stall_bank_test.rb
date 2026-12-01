require 'minitest/autorun'
require 'json'
require 'tmpdir'
require 'fileutils'
require 'koholint'
require 'koholint/trace'
require_relative '../tools/scoreboard/bank'

class StallBankTest < Minitest::Test
  STATE = { 'hp' => 24, 'max_hp' => 24, 'milestone' => 'shield', 'game_mode' => 0x0B, 'game_submode' => 7, 'item_a' => 0, 'item_b' => 4, 'x' => 40, 'y' => 40,
            'inventory' => Array.new(10, 0) }.freeze
  ID = '20261201-000001-aaaa'.freeze

  def setup
    @root = Dir.mktmpdir
    @dir = File.join(@root, 'runs', ID)
    FileUtils.mkdir_p(File.join(@dir, 'prompts'))
    File.write(File.join(@dir, 'manifest.json'), JSON.generate('flow_version' => 'flow-9'))
    trace = Koholint::Trace.new(File.join(@dir, 'trace.jsonl'))
    [[10, 1], [50, 2], [90, 3], [100, 3], [140, 2], [180, 3], [220, 4], [260, 5]].each do |frame, room|
      trace.emit(:perception, frame:, state: STATE.merge('frame' => frame, 'room_id' => room, 'map_id' => 0), state_hash: 'h')
    end
    trace.emit(:objective, frame: 100, id: 'obj-1', status: 'started', title: 'x', predicate: { kind: 'new_place' })
    trace.emit(:decision, frame: 100, decision_point: 'choose_objective', input: STATE.merge('frame' => 100, 'room_id' => 3, 'map_id' => 0), options: [], choice: {},
                          justification: 'x', confidence: 1.0, agent: 'claude', latency_ms: 0, cost_usd: 0.01)
    File.write(File.join(@dir, 'prompts', '100-choose_objective.txt'), "Phase: playing\n\nCandidate objectives (give one id):\n- place-2-0: go to place 2-0\n- exit-up: leave by the up side\n\nFinished objectives:\n")
  end

  def teardown = FileUtils.rm_rf(@root)

  def entry(**changes)
    { 'id' => 'aaaa-100', 'run' => ID, 'lineage' => ID, 'frame' => 100, 'point' => 'choose_objective', 'place' => [3, 0], 'screen' => 'D1', 'class' => 'direction',
      'stall' => { 'from' => 90, 'to' => 200 }, 'source' => 'test' }.merge(changes.transform_keys(&:to_s))
  end

  def write_bank(*entries)
    path = File.join(@root, 'bank.json')
    File.write(path, JSON.generate('about' => 'test', 'states' => entries))
    path
  end

  def test_the_committed_bank_is_valid
    states = Scoreboard::Bank.load
    assert_operator states.size, :>=, 20
    assert_equal states.size, states.map { |state| state['lineage'] }.size
    assert_operator states.map { |state| state['lineage'] }.uniq.size, :>=, 2
  end

  def test_load_refuses_a_wrong_label_a_frame_outside_the_stall_and_duplicates
    error = assert_raises(Scoreboard::Bank::Invalid) { Scoreboard::Bank.load(write_bank(entry(screen: 'A1'), entry(id: 'b', frame: 300), entry(id: 'b'))) }
    assert_match(/aaaa-100: screen A1/, error.message)
    assert_match(/b: frame outside its stall/, error.message)
    assert_match(/duplicate ids b/, error.message)
  end

  def test_every_state_resolves_to_its_decision_line
    assert_empty Scoreboard::Bank.resolve_errors(entry, @dir)
    assert_match(/no choose_objective decision at frame 140/, Scoreboard::Bank.resolve_errors(entry(frame: 140), @dir).first)
    assert_match(/decision in \[3, 0\]/, Scoreboard::Bank.resolve_errors(entry(place: [2, 0], screen: 'C1'), @dir).first)
    assert_match(/not found/, Scoreboard::Bank.resolve_errors(entry, nil).first)
    assert_equal @dir, Scoreboard::Bank.dir_for(entry, [File.join(@root, 'runs')])
  end

  def test_the_way_out_and_the_dead_ends_come_from_what_the_run_did_afterwards
    events = Koholint::Trace.read(File.join(@dir, 'trace.jsonl'))
    outcome = Scoreboard::Bank.outcome(entry, events)
    assert_equal [[4, 0]], outcome[:escape]
    assert_equal [[2, 0]], outcome[:after]
    assert_equal 'toward', Scoreboard::Bank.score(entry, [4, 0], outcome)
    assert_equal 'dead', Scoreboard::Bank.score(entry, [2, 0], outcome)
    assert_equal 'neutral', Scoreboard::Bank.score(entry, [3, 0], outcome)
    assert_equal 'neutral', Scoreboard::Bank.score(entry, :unknown, outcome)
    stuck = Scoreboard::Bank.outcome(entry, events.reject { |event| event['frame'] >= 220 })
    assert_nil stuck[:escape]
    assert_equal 'dead', Scoreboard::Bank.score(entry, [2, 0], stuck)
  end

  def test_a_choice_aims_at_a_place_a_side_or_here
    log = Koholint::ExploreLog.new
    bank = Scoreboard::Bank
    assert_equal [2, 0], bank.target(entry, { 'candidate' => 'place-2-0' }, log)
    assert_equal :unknown, bank.target(entry, { 'candidate' => 'exit-up' }, log)
    assert_equal [3, 0], bank.target(entry, { 'candidate' => 'person-t117' }, log)
    assert_equal [7, 0], bank.target(entry, { 'title' => 'go', 'predicate' => { 'kind' => 'reach_place', 'place' => [7, 0] } }, log)
    assert_equal :unknown, bank.target(entry, { 'title' => 'go', 'predicate' => { 'kind' => 'new_place' } }, log)
    assert_equal [3, 0], bank.target(entry, { 'skill' => 'explore', 'params' => { 'direction' => 'up' } }, log)
    assert_equal [3, 0], bank.target(entry, { 'skill' => 'walk', 'params' => {} }, log)
  end

  def test_the_replay_rebuilds_the_memory_before_the_decision
    row = Scoreboard::Bank.replay(entry, @dir)
    assert_equal 'aaaa-100', row[:id]
    assert_kind_of Array, row[:reachable]
    assert_match(/model chooses|fallback|route|zero cap|loop break/, row[:harness])
    assert_equal %w[place-2-0 exit-up], row[:recorded]
  end

  def test_scored_answers_are_summed_per_class
    rows = [{ 'id' => 'aaaa-100', 'score' => 'toward', 'usd' => 0.02 }, { 'id' => 'aaaa-100', 'score' => 'dead', 'usd' => 0.03 }, { 'id' => 'aaaa-100', 'score' => nil, 'usd' => 0 }]
    summary = Scoreboard::Bank.summary([entry], rows).first
    assert_equal({ class: 'direction', states: 1, answers: 2, toward: 1, neutral: 0, dead: 1, mean: 0.0, usd: 0.05 }, summary)
  end
end
