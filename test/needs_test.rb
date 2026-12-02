require_relative 'test_helper'
require 'koholint/candidates'
require 'koholint/explore_log'
require 'koholint/needs'

class NeedsTest < Minitest::Test
  class OpenGrid
    def passable(*) = :yes
    def static_sprite(*) = nil
  end

  RACCOON = [81, 0].freeze
  HUT = [162, 14].freeze
  POWDER = "J'suis un raton-laveur espiègle. Et j'aime pas du tout c'qu'est poudreux..."

  def talk_log(texts)
    Koholint::TalkLog.new.tap do |log|
      texts.each { |place, entity, text, held| log.remember(place:, cell: [3, 7], text:, stamp: ['sword', held, 0], entity:) }
    end
  end

  def test_a_text_naming_an_item_not_held_opens_a_need_with_its_quote
    needs = Koholint::Needs.open(talk_log([[RACCOON, 63, POWDER, [1, 4]]]))

    assert_equal [{ place: RACCOON, entity: 63, cell: [3, 7], item: 12, form: 'magic powder', name: 'magic powder', quote: "Et j'aime pas du tout c'qu'est poudreux..." }], needs
  end

  def test_a_text_read_while_the_item_was_held_opens_none
    assert_empty Koholint::Needs.open(talk_log([[HUT, 64, 'Tu as la Poudre Magique!', [1, 4, 12]]]))
  end

  def test_a_sign_opens_none
    log = Koholint::TalkLog.new
    log.remember(place: RACCOON, cell: [1, 1], text: POWDER, stamp: ['sword', [1, 4], 0])

    assert_empty Koholint::Needs.open(log)
  end

  def test_a_new_text_from_that_person_while_holding_it_meets_the_need
    log = talk_log([[RACCOON, 63, POWDER, [1, 4]], [RACCOON, 63, POWDER, [1, 4, 12]]])
    assert_equal 1, Koholint::Needs.open(log).size

    log.remember(place: RACCOON, cell: [3, 7], text: 'Atchoum! Le passage est libre.', stamp: ['sword', [1, 4, 12], 0], entity: 63)
    assert_empty Koholint::Needs.open(log)
  end

  # KOHO-203 run 42f2, 250/29: a combat tip read before the sword, not a request.
  def test_a_milestone_item_never_opens_a_need
    assert_empty Koholint::Needs.open(talk_log([[[250, 29], 221, "Certains objets remplacent une épée lors d'un combat.", [4]]]))
  end

  def test_a_need_closes_once_that_person_took_the_item
    log = talk_log([[RACCOON, 63, POWDER, [1, 4]]])
    log.give(place: RACCOON, item: 12)

    assert_empty Koholint::Needs.open(log)
  end

  def test_the_watch_notes_each_need_opened_offered_taken_and_closed_once
    log = talk_log([[RACCOON, 63, POWDER, [1, 4]]])
    watch = Koholint::Needs::Watch.new
    use = { id: 'need-81-0-t63-i12', need: true, target: { kind: 'person', place: RACCOON, type: 63, cell: [3, 7], try: true, item: 12, name: 'magic powder' } }
    events = ->(notes) { notes.map { |note| [note[:kind], note[:detail][:event]] } }

    opened = watch.notes(talk_log: log, candidates: [], started: nil)
    assert_equal [%w[need opened]], events.(opened)
    assert_equal({ event: 'opened', place: RACCOON, person: 63, cell: [3, 7], item: 12, name: 'magic powder', form: 'magic powder', quote: "Et j'aime pas du tout c'qu'est poudreux..." }, opened.first[:detail])
    assert_empty watch.notes(talk_log: log, candidates: [], started: nil)

    taken = watch.notes(talk_log: log, candidates: [use], started: { id: 'obj-7', candidate: use[:id], target: use[:target], autopilot: true })
    assert_equal [%w[need offered], %w[need taken]], events.(taken)
    assert_equal({ event: 'taken', id: use[:id], objective: 'obj-7', autopilot: true, place: RACCOON, person: 63, item: 12, name: 'magic powder' }, taken.last[:detail])
    assert_empty watch.notes(talk_log: log, candidates: [use], started: nil)

    log.give(place: RACCOON, item: 12)
    closed = watch.notes(talk_log: log, candidates: [], started: nil)
    assert_equal [{ event: 'closed', place: RACCOON, person: 63, item: 12, name: 'magic powder', form: 'magic powder', outcome: 'given' }], closed.map { |note| note[:detail] }
  end

  def test_a_resumed_watch_does_not_note_again_what_the_trace_holds
    log = talk_log([[RACCOON, 63, POWDER, [1, 4]]])
    notes = Koholint::Needs::Watch.new.notes(talk_log: log, candidates: [], started: nil)
    events = notes.map { |note| JSON.parse(JSON.generate({ type: 'notable', kind: note[:kind], detail: note[:detail] })) }

    assert_empty Koholint::Needs::Watch.from_events(events).notes(talk_log: log, candidates: [], started: nil)
  end

  def test_a_short_name_matches_only_whole_words
    refute Koholint::Needs.says?(%w[archer], %w[arc])
    assert Koholint::Needs.says?(%w[un arc], %w[arc])
  end

  def test_the_menu_offers_to_use_the_item_only_once_it_is_held
    log = Koholint::ExploreLog.new
    log.absorb({ from: { room: 162, map: 14 }, exits: [{ row: 0, col: 5, direction: :up, outcome: :left, to: RACCOON }] })
    talk = talk_log([[RACCOON, 63, POWDER, [1, 4]]])
    build = ->(forms) { Koholint::Candidates.build(place: HUT, grid: OpenGrid.new, explore_log: log, talk_log: talk, leads: Koholint::Leads.new, forms:) }

    use = build.({ 1 => nil, 4 => nil, 12 => 'magic powder' }).find { |candidate| candidate[:id] == 'need-81-0-t63-i12' }
    assert use[:need]
    assert_equal({ kind: 'person', place: RACCOON, type: 63, cell: [3, 7], try: true, item: 12, name: 'magic powder' }, use[:target])
    assert_match(/use the magic powder Link holds on person \(type 63\) in place 81-0, 1 move away: they named it, « Et j'aime pas/, use[:label])
    refute(build.({ 1 => nil, 4 => nil }).any? { |candidate| candidate[:id].start_with?('need-81-0') })
    refute(build.({ 1 => nil, 4 => nil, 12 => nil }).any? { |candidate| candidate[:id].start_with?('need-81-0') }, 'the mushroom is not the powder the text named')
  end
end
