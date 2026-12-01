require_relative 'test_helper'
require 'koholint/agents/context'
require 'koholint/candidates'
require 'koholint/explore_log'
require 'koholint/game_state'
require 'koholint/objectives'
require 'koholint/policies/delegated'
require 'koholint/skills/registry'
require 'koholint/talk_log'

class IslandSheetTest < Minitest::Test
  NullTrace = Struct.new(:events) { def emit(*, **) = nil }

  def state(room_id: 18)
    Koholint::GameState.new(frame: 0, room_id:, map_id: 0, x: 88, y: 80, hp: 24, dialog_state: 0, game_mode: 0x0B, game_submode: 7, milestone: :none, item_b: 4)
  end

  # 18/0 entered from the left, its right side found unreachable from that landing on two visits, its up side never tried.
  def log_with_a_cut
    log = Koholint::ExploreLog.new
    walk = ->(from, to, direction) { log.note({ skill: 'walk', params: { direction: }, from: { room: from, map: 0, row: 3, col: 5 }, to: { room: to, map: 0, row: 3, col: 5 } }) }
    2.times do
      walk.(17, 18, 'right')
      log.absorb({ from: { room: 18, map: 0 }, unreachable: ['right'], survey: { sides: { up: [{ row: 0, col: 4 }], right: [{ row: 3, col: 9 }, { row: 4, col: 9 }] }, doors: [] } })
      walk.(18, 17, 'left')
    end
    log
  end

  def test_the_sheet_lists_sides_never_crossed_and_ways_given_up_routes_ignored
    log = log_with_a_cut
    log.note({ skill: 'walk', params: { direction: 'down' }, from: { room: 17, map: 0, row: 3, col: 5 }, to: { room: 33, map: 0, row: 3, col: 5 } })
    log.absorb({ from: { room: 33, map: 0 }, survey: { sides: { down: [{ row: 7, col: 4 }] }, doors: [] } })
    assert_equal [[33, 0], [18, 0]], log.sheet([33, 0]).map { |each| each[:place] }, 'nearest first'
    entry = log.sheet([17, 0]).find { |each| each[:place] == [18, 0] }
    assert_equal [[:up, 1], [:right, 2]], entry[:sides]
    assert_equal [{ kind: :no_path, came: :left, via: :right }], entry[:given]
  end

  def test_a_side_picked_from_the_sheet_is_routed_to_over_spent_cuts
    log = Koholint::ExploreLog.new
    walk = ->(from, to, direction) { log.note({ skill: 'walk', params: { direction: }, from: { room: from, map: 0, row: 3, col: 5 }, to: { room: to, map: 0, row: 3, col: 5 } }) }
    [[17, 18, 'right'], [18, 19, 'right'], [19, 18, 'left'], [18, 17, 'left']].each { |hop| walk.(*hop) }
    2.times do
      walk.(17, 18, 'right')
      log.absorb({ from: { room: 18, map: 0 }, unreachable: ['right'] })
      walk.(18, 17, 'left')
    end
    walk.(17, 18, 'right')
    log.absorb({ from: { room: 18, map: 0 }, unreachable: ['right'] })
    assert_nil log.route([18, 0], goal: [19, 0])
    assert_equal [19, 0], log.route([18, 0], goal: [19, 0], lift: true)[:goal]
  end

  def test_the_sheet_is_capped_to_the_nearest_places
    sheet = Array.new(Koholint::Agents::Context::ISLAND_PLACES + 3) { |i| { place: [i, 0], sides: [[:up, 1]], given: [] } }
    block = Koholint::Agents::Context.island_block(sheet, held: [], texts: {}).first
    assert_includes block, "side-#{Koholint::Agents::Context::ISLAND_PLACES - 1}-0-up"
    refute_includes block, "side-#{Koholint::Agents::Context::ISLAND_PLACES}-0-up"
  end

  def test_a_push_given_up_is_forgotten_once_its_cell_is_walked
    log = Koholint::ExploreLog.new
    log.note({ skill: 'walk', from: { room: 18, map: 0, row: 3, col: 5 }, to: { room: 18, map: 0, row: 3, col: 5 }, failed_push: { row: 3, col: 6, direction: 'right' } })
    assert_equal [:push], log.sheet([18, 0]).flat_map { |each| each[:given].map { |way| way[:kind] } }
    log.absorb({ from: { room: 18, map: 0 }, crossed: [[3, 5, 'right']] })
    assert_empty log.sheet([18, 0])
  end

  def test_the_block_names_each_side_as_a_candidate_with_the_texts_read_there_and_what_is_held
    sheet = [{ place: [18, 0], sides: [[:up, 1]], given: [{ kind: :push, cell: [3, 4], direction: 'up', context: { 'held' => [] } }] }]
    block = Koholint::Agents::Context.island_block(sheet, held: ['shield'], texts: ->(_) { ["C'est bien\ntrop lourd"] }).first
    assert_includes block, 'Held now: shield.'
    assert_includes block, '- side-18-0-up: place 18-0, up side never crossed (1 cell open on its edge)'
    assert_includes block, 'a push up at (3,4) did not move (held then: nothing)'
    assert_includes block, %(texts read there: "C'est bien trop lourd")
    assert_empty Koholint::Agents::Context.island_block([], held: [], texts: {})
  end

  def test_sides_are_candidates_listed_only_in_the_sheet_and_followed_there
    sides = Koholint::Candidates.sides([{ place: [18, 0], sides: [[:up, 1]], given: [] }])
    assert_equal ['side-18-0-up'], sides.map { |side| side[:id] }
    assert_empty Koholint::Candidates.lines(sides)

    objectives = Koholint::Objectives.new(trace: NullTrace.new([]))
    policy = Koholint::Policies::Delegated.new(client: nil, registry: Koholint::Skills::Registry.default, objectives:, manual: '')
    objectives.start(frame: 0, title: sides.first[:title], predicate: sides.first[:predicate], candidate: 'side-18-0-up', target: sides.first[:target])
    assert_equal({ choice: { skill: 'explore', params: {} }, aim: { place: [18, 0], lift: true } }, policy.send(:follow_choice, state(room_id: 17)))
    assert_equal({ choice: { skill: 'explore', params: { direction: 'up' } } }, policy.send(:follow_choice, state))
  end

  def test_every_text_read_in_a_place_is_kept_once
    talk = Koholint::TalkLog.new
    2.times { talk.read([18, 0], 'Trop lourd') }
    talk.read([18, 0], ' ')
    assert_equal ['Trop lourd'], talk.texts_in([18, 0])
    assert_empty talk.texts_in([19, 0])
  end
end
