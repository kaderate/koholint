require_relative 'test_helper'
require 'tmpdir'
require_relative '../tools/scoreboard/needs'

class ScoreboardNeedsTest < Minitest::Test
  RACCOON = { 'room' => 81, 'map' => 0 }.freeze
  POWDER = "J'suis un raton-laveur espiègle. Et j'aime pas du tout c'qu'est poudreux..."

  def write(dir, events)
    File.write(File.join(dir, 'trace.jsonl'), events.map { |event| "#{JSON.generate(event)}\n" }.join)
  end

  def test_a_need_is_rebuilt_from_an_old_trace_opened_offered_taken_and_closed
    perception = { 'type' => 'perception', 'frame' => 10, 'state' => { 'room_id' => 81, 'map_id' => 0, 'game_mode' => 0x0B, 'game_submode' => 7, 'milestone' => 'sword' } }
    talked = { 'type' => 'action', 'frame' => 20, 'skill' => 'talk_to', 'params' => { 'row' => 3, 'col' => 7 },
               'result' => { 'talked' => true, 'stopped_by' => 'done', 'from' => RACCOON, 'entity' => { 'type' => 63, 'slot' => 1 } } }
    said = { 'type' => 'dialogue', 'frame' => 30, 'place' => [81, 0], 'text' => POWDER, 'source' => 'agent', 'page' => 1 }
    offered = { 'type' => 'decision', 'frame' => 40, 'decision_point' => 'choose_objective', 'options' => [{ 'candidate' => 'need-81-0-t63-i12' }] }
    started = { 'type' => 'objective', 'frame' => 41, 'id' => 'obj-3', 'status' => 'started', 'candidate' => 'need-81-0-t63-i12', 'autopilot' => true }
    achieved = { 'type' => 'objective', 'frame' => 60, 'id' => 'obj-3', 'status' => 'achieved' }
    given = { 'type' => 'action', 'frame' => 70, 'skill' => 'use_item', 'params' => {}, 'result' => { 'stopped_by' => 'dialogue', 'item' => 12, 'from' => RACCOON } }

    Dir.mktmpdir do |dir|
      write(dir, [perception, talked, said, offered, started, achieved, given])
      need, = Scoreboard::Needs.run(dir)

      assert_equal({ run: File.basename(dir), place: [81, 0], label: 'B6', person: 63, item: 12, name: 'magic powder', form: 'magic powder',
                     quote: "Et j'aime pas du tout c'qu'est poudreux...", opened: 30, offered: 40,
                     taken: [{ frame: 41, objective: 'obj-3', autopilot: true, outcome: 'achieved' }], closed: 70, outcome: 'given' }, need)
      assert_match(/B6 person 63 magic powder .*opened 30, offered 40, taken 41 obj-3 autopilot achieved, given 70/, Scoreboard::Needs.table([need]))
    end
  end

  def test_a_trace_without_a_need_lists_none
    Dir.mktmpdir do |dir|
      write(dir, [{ 'type' => 'perception', 'frame' => 1, 'state' => {} }])
      assert_empty Scoreboard::Needs.run(dir)
      assert_equal 'no need opened', Scoreboard::Needs.table([])
    end
  end
end
