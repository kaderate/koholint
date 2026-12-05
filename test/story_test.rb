require_relative 'test_helper'
require 'fileutils'
require 'tmpdir'
require 'zlib'
require 'koholint/viewer/story'

class StoryTest < Minitest::Test
  RUNS = File.expand_path('../runs', __dir__)
  SWORD = '20261111-194737-9ba1'.freeze

  def test_a_run_reads_as_frames_of_decisions_objectives_places_and_items_from_its_fork
    story = Koholint::Viewer::Story.build(File.join(RUNS, SWORD))
    assert_equal [SWORD, 'flow-37', 52_200], story.values_at(:run, :flow, :fork)
    assert_operator story[:end], :>, story[:fork]
    assert(story[:decisions].all? { |row| row[0] >= story[:fork] && row[5].size <= Koholint::Viewer::Story::THOUGHT_CAP })
    assert(story[:marks].all? { |frame, _, _| frame >= story[:fork] })
    assert_includes story[:marks], [60_404, 'item', 1]
    assert_equal [[3906, [4]], [60_404, [1, 4]]], story[:held]
    assert_equal story[:trail].map(&:first), story[:trail].map(&:first).sort
    assert(story[:trail].each_cons(2).all? { |(_, a), (_, b)| a != b })
  end

  def test_pieces_of_one_text_in_one_place_merge_into_the_whole_text
    pieces = [{ frame: 1, place: [163, 16], text: 'Salut A !', speaker: 'Tarkin' },
              { frame: 2, place: [163, 16], text: 'Salut A ! T es réveillé...' },
              { frame: 3, place: [163, 16], text: 'Salut A !' },
              { frame: 9, place: [40, 0], text: 'Une autre voix' }]
    merged = Koholint::Viewer::Story.merged(pieces)
    assert_equal [['163/16', 'Salut A ! T es réveillé...', 'Tarkin'], ['I3', 'Une autre voix', nil]],
                 merged.map { |talk| talk.values_at(:place, :text, :speaker) }
  end

  def test_the_story_is_cached_until_the_trace_changes
    Dir.mktmpdir do |root|
      FileUtils.cp_r(File.join(RUNS, SWORD), root)
      dir = File.join(root, SWORD)
      trace = File.join(dir, 'trace.jsonl')
      File.write(trace, Zlib::GzipReader.open("#{trace}.gz", &:read))
      File.delete("#{trace}.gz")
      first = Koholint::Viewer::Story.for(dir)
      assert_same first, Koholint::Viewer::Story.for(dir)
      File.open(trace, 'a') { |file| file.puts(JSON.generate(frame: first[:end] + 10, type: 'objective', id: 'x', title: 'Go', status: 'started')) }
      second = Koholint::Viewer::Story.for(dir)
      refute_same first, second
      assert_equal first[:end] + 10, second[:end]
    end
  end

  def test_the_story_says_who_set_the_objective_who_plays_and_where_link_entered_a_house
    Dir.mktmpdir do |root|
      dir = File.join(root, '20261204-000000-abcd')
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, 'manifest.json'), JSON.generate(flow_version: 'flow-1'))
      File.write(File.join(dir, 'world.json'), JSON.generate(places: { '163-16' => { place: [163, 16], name: "Marine's house" } }))
      seen = ->(frame, room, map) { { type: 'perception', frame:, state: { room_id: room, map_id: map, game_mode: 11, game_submode: 7, hp: 24, max_hp: 24 } } }
      decide = ->(frame, agent, why, **more) { { type: 'decision', frame:, agent:, justification: why, decision_point: 'choose_skill', choice: { skill: 'explore', params: {} }, cost_usd: 0.0 }.merge(more) }
      events = [seen.(10, 242, 0), { type: 'place_card', frame: 10, place: [242, 0], exits: { up: [[0, 1]], left: [[3, 0]] } },
                { type: 'lead', frame: 20, id: 'lead-1', claim: 'The owl waits in the forest' },
                { type: 'goal', frame: 30, text: 'Meet the owl' },
                { type: 'objective', frame: 30, id: 'obj-1', status: 'started', title: 'Go to place 176-0', candidate: 'place-176', because: 'lead-1', target: { place: [176, 0] } },
                decide.(30, 'claude', 'go north to the owl', cost_usd: 0.02,
                        options: [{ id: 'skill-explore', label: 'explore', picked: true }, { id: 'skill-walk', label: 'walk', picked: false }, { id: 'thing-0', label: 'at (1,4): sign: read' }]),
                decide.(40, 'delegated', 'automatic dialogue advance'),
                decide.(50, 'delegated', 'walk right in at most one frame: try another side', rule: 'zero_cap'),
                seen.(60, 163, 16),
                { type: 'objective', frame: 70, id: 'obj-1', status: 'achieved' },
                { type: 'objective', frame: 70, id: 'obj-2', status: 'started', title: 'Explore the nearest untried exits', autopilot: true },
                decide.(70, 'delegated', 'autopilot: explore again (1/6)', autopilot: true),
                { type: 'place_name', frame: 65, place: [163, 16], name: 'Tool shop' },
                { type: 'notable', frame: 80, kind: 'stuck', detail: '6 results' },
                { type: 'notable', frame: 9000, kind: 'not_ready_wait' }]
      File.write(File.join(dir, 'trace.jsonl'), events.map { |event| JSON.generate(event) }.join("\n") << "\n")
      story = Koholint::Viewer::Story.build(dir)
      assert_equal({ strategy: [[30, 70, 'model_menu', nil], [70, 9000, 'harness', nil]],
                     decision: [[30, 40, 'model', nil], [50, 70, 'harness', 'zero cap (zero_watch)'], [70, 9000, 'harness', 'autopilot explore chain']],
                     mechanic: [[40, 50, 'mechanical', nil]] }, story[:lanes])
      assert_equal [30, 'started', 'Go to place 176-0', false, 'obj-1', 'model_menu', 'The owl waits in the forest', 'A12'], story[:objectives].first
      assert_equal 'harness', story[:objectives].last[5]
      assert_equal [[30, 'Meet the owl']], story[:goals]
      assert_equal [30, 'model', nil, 'choose_skill', 'explore', 'go north to the owl', 0.02, 'C16', nil, { n: 3, skills: 2, picked: 'explore', items: ['at (1,4): sign: read'] }],
                   story[:decisions].first
      assert_equal ['zero cap (zero_watch)', 'zero_cap', nil], story[:decisions][1].values_at(2, 8, 9)
      assert_nil story[:decisions].last[8], 'a trace written before rule ids still reads'
      assert_equal(%w[model harness harness], story[:decisions].map { |row| row[1] })
      assert_equal({ id: [163, 16], grid: false, kind: 'interior', door: 'C16', exits: {}, said: [[65, 'Tool shop']] }, story[:places]['163/16'])
      assert_equal({ 'up' => 10, 'left' => 10 }, story[:places]['C16'][:exits])
      assert_includes story[:marks], [80, 'stuck', '163/16']
      assert_includes story[:marks], [60, 'stall', 9000]
      assert_equal({ instruments: nil, dungeon_maps: 0 }, story[:progress])
    end
  end
  def test_on_a_fork_a_screen_seen_in_the_prefix_is_not_new_and_its_stall_counts_as_measure_does
    Dir.mktmpdir do |root|
      dir = File.join(root, '20261204-000000-fork')
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, 'manifest.json'), JSON.generate(flow_version: 'flow-1', parent: { id: '20261203-000000-base', frame: 100 }))
      seen = ->(frame, room) { { type: 'perception', frame:, state: { room_id: room, map_id: 0, game_mode: 11, game_submode: 7, hp: 24, max_hp: 24 } } }
      events = [seen.(10, 242), seen.(50, 241), seen.(120, 242), seen.(150, 241), seen.(200, 226), seen.(9000, 226)]
      File.write(File.join(dir, 'trace.jsonl'), events.map { |event| JSON.generate(event) }.join("\n") << "\n")
      story = Koholint::Viewer::Story.build(dir)
      assert_equal [[200, 'place', 'C15']], story[:marks].select { |mark| mark[1] == 'place' }
      assert_equal [[200, 'stall', 9000]], story[:marks].select { |mark| mark[1] == 'stall' }
    end
  end
end
