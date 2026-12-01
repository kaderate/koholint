require 'minitest/autorun'
require 'json'
require 'tmpdir'
require 'fileutils'
require 'stringio'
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
    assert_equal 'model', row[:harness]
    assert_equal 'none', row[:probe]
    assert_equal %w[place-2-0 exit-up], row[:recorded]
  end

  def test_the_prefix_keeps_what_ended_at_the_decision_frame_and_drops_what_the_answer_started
    events = [{ 'type' => 'objective', 'frame' => 100, 'status' => 'abandoned', 'id' => 'obj-1' }, { 'type' => 'objective', 'frame' => 100, 'status' => 'started', 'id' => 'obj-2' },
              { 'type' => 'goal', 'frame' => 100 }, { 'type' => 'decision', 'frame' => 100, 'decision_point' => 'choose_objective' }]
    assert_equal [events.first], Scoreboard::Bank.prefix(entry, events)
  end

  def test_choose_stops_starting_calls_at_the_dollar_cap_and_records_the_spend
    client = Object.new
    calls = 0
    client.define_singleton_method(:call) do |**|
      calls += 1
      Koholint::Agents::Reply.new({ 'candidate' => 'place-2-0', 'justification' => 'x' }, 0.5, 1, nil, nil)
    end
    history = File.join(@root, 'history.jsonl')
    out = StringIO.new
    rows = Scoreboard::Bank.choose([entry], roots: [File.join(@root, 'runs')], samples: 5, model: 'stub', max_dollars: 1.0, history:, parallel: 1, client:, out:)
    assert_equal 2, calls
    assert_equal %w[dead dead], rows.map { |row| row['score'] }
    assert_match(/1.0 USD at most/, out.string)
    line = JSON.parse(File.readlines(history).last)
    assert_equal ['bank', 1.0], line.values_at('kind', 'usd')
    assert_raises(Scoreboard::Run::Refused) do
      Scoreboard::Bank.choose([entry], roots: [File.join(@root, 'runs')], samples: 1, model: 'stub', max_dollars: 20.0, history:, daily_cap: 20.0, client:, out:)
    end
  end

  def test_an_unknown_way_an_archived_run_crossed_into_a_place_new_to_this_run_scores_toward_with_the_atlas
    outcome = { escape: nil, after: [] }
    choice = { 'candidate' => 'side-5-0-down' }
    way = Scoreboard::Bank.way_of(entry, choice)
    assert_equal [[5, 0], :down], way
    assert_equal :unknown, Scoreboard::Bank.target(entry, choice, Koholint::ExploreLog.new)
    atlas = ->(seen) { { ways: { [[5, 0], :down] => Set[[21, 0]] }, way:, seen: } }
    assert_equal 'toward', Scoreboard::Bank.score(entry, :unknown, outcome, atlas: atlas.([[1, 0]]))
    assert_equal 'neutral', Scoreboard::Bank.score(entry, :unknown, outcome, atlas: atlas.([[21, 0]]))
    assert_equal 'neutral', Scoreboard::Bank.score(entry, :unknown, outcome)
  end

  def test_scored_answers_are_summed_per_class
    rows = [{ 'id' => 'aaaa-100', 'score' => 'toward', 'usd' => 0.02 }, { 'id' => 'aaaa-100', 'score' => 'dead', 'usd' => 0.03 }, { 'id' => 'aaaa-100', 'score' => nil, 'usd' => 0 }]
    summary = Scoreboard::Bank.summary([entry], rows).first
    assert_equal({ class: 'direction', states: 1, answers: 2, toward: 1, neutral: 0, dead: 1, mean: 0.0, usd: 0.05 }, summary)
  end
end
