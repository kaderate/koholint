require_relative 'support/delegated_helpers'

class RevisitPolicyTest < Minitest::Test
  include DelegatedHelpers

  DARK = [27, 42, 9].pack('C3')
  LIGHT = [154, 158, 63].pack('C3')
  TARKIN = { slot: 1, type: 63, x: 120, y: 80, cell: [4, 7], kind: :npc, verified: true, moves: false }.freeze

  def text_page(width)
    rows = Array.new(96) { |y| y < 48 ? [DARK * 0, LIGHT * 160].join : Array.new(160) { |x| (y == 60 && x.between?(20, 20 + width - 1)) || (y == 70 && x.between?(30, 30 + width - 1)) ? LIGHT : DARK }.join }
    rows.map { |row| row.unpack('a3' * 160).map { |pixel| pixel * 4 }.join * 4 }.join
  end

  def setup_revisit(skill:, entities: [TARKIN], goal: objective)
    @client = ScriptedClient.new(objective: goal, skill:)
    @objectives = Koholint::Objectives.new(trace:)
    @talk_log = Koholint::TalkLog.new
    @people = entities
    Koholint::Policies::Delegated.new(client: @client, registry: Koholint::Skills::Registry.default, objectives: @objectives, manual: 'notes', memory: Koholint::Policies::Memory.new(talk_log: @talk_log))
  end

  def context(page = nil) = { grid:, dialogue_shot: -> { SHOT }, dialogue_rgb: -> { page || PAGE }, entities: -> { @people } }

  def step(policy, at, page = nil) = policy.decide(policy.decision_point_for(at), at, context(page))

  def converse(policy, page, from:)
    2.times do |i|
      at = state(frame: from + (i * 30), milestone: :shield, **OPEN)
      result = step(policy, at, page)
      assert_equal 'advance_dialogue', result[:choice][:skill]
      policy.after_action(choice: result[:choice], outcome: { stopped_by: 'done' }, state: at, frame: at.frame + 30)
    end
    waited = step(policy, state(frame: from + 100, milestone: :shield), page)
    assert_equal 'wait', waited[:choice][:skill]
    policy.after_action(choice: waited[:choice], outcome: { stopped_by: 'done' }, state: state(frame: from + 110, milestone: :shield), frame: from + 110)
    step(policy, state(frame: from + 110, milestone: :shield), page)
  end

  def talked(policy, result, frame)
    policy.after_action(choice: result[:choice], outcome: { stopped_by: 'done', talked: true, entity: { type: 63, slot: 1, kind: 'npc' } },
                        state: state(frame:, milestone: :shield), frame:)
  end

  def exhaust_before_the_shield
    stamp = Koholint::Dialogues.stamp(milestone: :none, items: [], leads: 0)
    2.times { @talk_log.remember(place: [163, 16], cell: [4, 7], text: 'Hello, take this.', stamp:, entity: 63, conversation: 'e' * 16) }
  end

  def test_a_closed_chest_is_opened_without_a_model_call_only_when_a_route_reaches_the_cell_below
    chest = { object: 160, cell: [5, 4], kind: :chest, verified: true, faces: [:up] }
    p = setup_revisit(skill: [walk, walk], entities: [])
    at = context.merge(objects: -> { [chest] })
    p.prepare(at)
    step(p, state)
    opened = p.decide(p.decision_point_for(state(frame: 120)), state(frame: 120), at)
    assert_equal [{ skill: 'talk_to', params: { row: 5, col: 4 } }, 'delegated'], opened.values_at(:choice, :agent)
    assert_match(/\Aopen chest at \(5,4\), round 1/, opened[:justification])

    p = setup_revisit(skill: [walk, walk], entities: [])
    at = context.merge(objects: -> { [chest] }, grid: walled)
    p.prepare(at)
    step(p, state)
    asked = p.decide(p.decision_point_for(state(frame: 120)), state(frame: 120), at)
    assert_equal 'claude', asked[:agent], 'a wall across row 4 cuts Link off from the cell below the chest'
  end

  # Row 4 is wall from side to side; Link stands above it.
  def walled
    beliefs = Koholint::Vision::Beliefs.new
    %i[up down left right].each do |direction|
      { 'floor' => :yes, 'wall' => :no }.each do |look, result|
        beliefs.record(appearance: look, action: :walk, direction:, result:, method: 'test', context: Koholint::Vision::Capabilities.new, frame: 1, source: 'test')
      end
    end
    cells = Array.new(8) { |row| Array.new(10) { row == 4 ? 'wall' : 'floor' } }
    Koholint::Vision::Grid.new(cells:, static_sprites: {}, beliefs:, capabilities: Koholint::Vision::Capabilities.new)
  end

  def test_a_chest_that_did_not_answer_is_no_work_for_the_rest_of_the_visit
    chest = { object: 160, cell: [5, 4], kind: :chest, verified: true, faces: [:up] }
    p = setup_revisit(skill: [walk, walk, walk], entities: [])
    at = context.merge(objects: -> { [chest] })
    p.prepare(at)
    step(p, state)
    opened = p.decide(p.decision_point_for(state(frame: 120)), state(frame: 120), at)
    assert_equal 'talk_to', opened[:choice][:skill]
    p.after_action(choice: opened[:choice], outcome: { stopped_by: 'no_path', talked: false }, state: state(frame: 130), frame: 130)
    later = p.decide(p.decision_point_for(state(frame: 140)), state(frame: 140), at)
    assert_equal 'claude', later[:agent]
    refute_match(/chest: closed, opens when Link walks up into it from \(6,4\) and presses A\n/, @client.calls.last[:prompt])
    assert_includes @client.calls.last[:prompt], 'from (6,4) and presses A, no known route to that cell'
  end

  def test_a_chest_objective_is_followed_with_talk_to_and_ends_once_the_chest_is_open
    chest = { object: 160, cell: [5, 4], kind: :chest, verified: true, faces: [:up] }
    objects = [chest]
    p = setup_revisit(skill: [walk], entities: [])
    at = context.merge(objects: -> { objects })
    p.prepare(at)
    @objectives.note_text('Something already read')
    @objectives.start(frame: 100, title: 'Open the chest at (5,4)', predicate: { kind: 'new_text' }, target: { kind: 'chest', place: [163, 16], cell: [5, 4] })
    assert_equal({ choice: { skill: 'talk_to', params: { row: 5, col: 4 } } }, p.send(:follow_choice, state))
    objects = [chest.merge(object: 161, open: true)]
    refute @objectives.note_text('Something already read')
    p.observe(state(frame: 200), frame: 200)
    assert_nil @objectives.current
    assert_equal :achieved, @objectives.history.last[:outcome]
  end

  ITEM = { slot: 2, type: 49, x: 88, y: 96, cell: [5, 5], kind: :npc, verified: true, moves: false, pickup: 1 }.freeze

  # Run conf-i (KOHO-215), 242/0 at 28667: the owl scene cut the touch toward the item, and the model read its text and explored up, away from the item.
  def test_a_text_read_where_the_item_of_the_open_objective_lies_gives_way_to_walking_up_to_it
    [[[163, 16], [ITEM], { skill: 'touch', params: { row: 5, col: 5, type: 49 } }], [[162, 16], [], { skill: 'explore', params: { 'direction' => 'up' } }]].each do |place, entities, expected|
      read = ok('skill' => 'explore', 'params' => { 'direction' => 'up' }, 'transcription' => 'Come and see me in the forest.', 'speaker' => 'Owl')
      p = setup_revisit(skill: [read], entities:)
      @objectives.start(frame: 100, title: 'Take the item at (5,5)', predicate: { kind: 'new_text' }, candidate: 'item-t49',
                        target: { kind: 'person', place:, type: 49, cell: [5, 5], pickup: true })
      result = converse(p, text_page(40), from: 230)
      assert_equal expected, result[:choice]
      assert_equal 'Come and see me in the forest.', result[:transcription].first[:text]
      assert_equal 1, @client.calls.size
      next refute(result[:autopilot]) unless expected[:skill] == 'touch'

      assert_equal [true, 'claude', 'touch'], [result[:autopilot], result[:agent], result[:decision_point].registry.names.join]
      assert_includes result[:justification], "replaces the model's choice explore"
      assert_equal 'pickup_follow', result[:rule]
      assert_includes @client.calls.last[:prompt], 'your skill choice is replaced by walking up to it'
      assert_equal({ choice: { skill: 'touch', params: { row: 5, col: 5, type: 49 } } }, p.send(:follow_choice, state(frame: 400)), 'an item target is followed with touch, not talk_to')
    end
  end

  def test_the_item_override_needs_a_closed_dialogue_the_item_on_screen_and_a_pickup_target
    p = setup_revisit(skill: [], entities: [ITEM])
    p.prepare(context)
    point = p.instance_variable_get(:@skill_point)
    model = { choice: { skill: 'explore', params: {} }, justification: 'because' }
    target = { kind: 'person', place: [163, 16], type: 49, cell: [5, 5], pickup: true }
    @objectives.start(frame: 100, title: 'Take the item at (5,5)', predicate: { kind: 'new_text' }, candidate: 'item-t49', target:)
    assert_equal({ skill: 'touch', params: { row: 5, col: 5, type: 49 } }, p.send(:override_for_pickup, model, point, state)[:choice])
    assert_nil p.send(:override_for_pickup, model, point, state(**OPEN)), 'a dialogue still open is advanced, not replaced'
    @people = []
    assert_nil p.send(:override_for_pickup, model, point, state), 'an item not on screen is not followed'
    @people = [ITEM]
    p = setup_revisit(skill: [], entities: [ITEM])
    p.prepare(context)
    @objectives.start(frame: 100, title: 'Talk to person (type 49)', predicate: { kind: 'new_text' }, candidate: 'person-t49', target: target.except(:pickup))
    assert_nil p.send(:override_for_pickup, model, point, state), 'a target without the pickup fact keeps the model choice'
  end

  def test_a_repeated_text_read_where_the_item_lies_gives_way_to_walking_up_to_it_without_pages
    first = ok('skill' => 'explore', 'params' => { 'direction' => 'up' }, 'transcription' => 'Come and see me in the forest.', 'speaker' => 'Owl')
    again = ok('skill' => 'explore', 'params' => { 'direction' => 'up' })
    p = setup_revisit(skill: [first, again], entities: [ITEM])
    @objectives.start(frame: 100, title: 'Take the item at (5,5)', predicate: { kind: 'new_text' }, candidate: 'item-t49',
                      target: { kind: 'person', place: [163, 16], type: 49, cell: [5, 5], pickup: true })
    talk = { choice: { skill: 'talk_to', params: { row: 5, col: 5 } } }
    item_talked = ->(frame) { p.after_action(choice: talk[:choice], outcome: { stopped_by: 'done', talked: true, entity: { type: 49, slot: 2, kind: 'npc' } }, state: state(frame:, milestone: :shield), frame:) }
    item_talked.(220)
    converse(p, text_page(40), from: 230)
    item_talked.(400)
    cached = converse(p, text_page(40), from: 410)
    assert_nil @client.calls.last[:images]
    assert_includes @client.calls.last[:prompt], 'repeated a text already read'
    assert_includes @client.calls.last[:prompt], 'your skill choice is replaced by walking up to it'
    assert_equal [{ skill: 'touch', params: { row: 5, col: 5, type: 49 } }, true], cached.values_at(:choice, :autopilot)
  end

  def test_the_revisit_fires_right_after_a_milestone_change_without_a_model_call
    sheet = ok('skill' => 'explore', 'params' => {}, 'transcription' => 'By the way, something was left on the beach.', 'speaker' => 'Tarkin')
    p = setup_revisit(skill: [walk, sheet, walk])
    exhaust_before_the_shield
    p.observe(state, frame: 100)
    step(p, state)
    _, before = decide(p, state)
    assert_equal ['walk', 'claude'], [before[:choice][:skill], before[:agent]]
    calls = @client.calls.size

    revisit = step(p, state(frame: 200, milestone: :shield))
    assert_equal [{ skill: 'talk_to', params: { row: 4, col: 7 } }, 'delegated', 0.0, false], revisit.values_at(:choice, :agent, :cost_usd, :fallback)
    assert_match(/\Arevisit npc: entity type 63 at \(4,7\), round 1/, revisit[:justification])
    assert_equal calls, @client.calls.size
    talked(p, revisit, 220)

    read = converse(p, text_page(40), from: 230)
    assert_equal calls + 1, @client.calls.size
    assert_equal 1, @client.calls.last[:images].size
    assert_equal [{ skill: 'talk_to', params: { row: 4, col: 7 } }, 'claude'], read.values_at(:choice, :agent)
    assert_includes read[:justification], "replaces the model's choice explore"
    assert_equal 'revisit_override', read[:rule]
    assert_equal ['Tarkin'], read[:transcription].map { |entry| entry[:speaker] }
    assert_match(/\A\h{16}\z/, read[:transcription].first[:conversation])
    assert_equal [{ npc: { place: [163, 16], type: 63, cell: [4, 7] }, round: 1, outcome: 'new' }], read[:notables].map { |note| note[:detail] }
    talked(p, read, 400)

    again = converse(p, text_page(40), from: 410)
    assert_equal calls + 2, @client.calls.size
    assert_nil @client.calls.last[:images]
    assert_includes @client.calls.last[:prompt], 'repeated a text already read (not sent again): By the way'
    assert_equal [[true, 'Tarkin']], again[:transcription].map { |entry| entry.values_at(:cached, :speaker) }
    assert_equal [[2, 'exhausted']], again[:notables].map { |note| note[:detail].values_at(:round, :outcome) }
    assert_equal 'walk', again[:choice][:skill]
    assert_includes @client.calls.last[:prompt], 'People on screen: Tarkin (4,7)'
    assert_includes @client.calls.last[:prompt], '- at (4,7): entity type 63 (npc, name Tarkin): talked to 2 times (dialogue opened 2)'
  end

  MARINE = { slot: 0, type: 62, x: 88, y: 64, cell: [3, 5], kind: :npc, verified: true, moves: false }.freeze

  def long_conversation(policy, page, from:)
    [0, 400, 800].each do |offset|
      at = state(frame: from + offset, **OPEN)
      result = step(policy, at, page)
      assert_equal 'advance_dialogue', result[:choice][:skill]
      policy.after_action(choice: result[:choice], outcome: { stopped_by: 'done' }, state: at, frame: at.frame + 30)
    end
    waited = step(policy, state(frame: from + 870), page)
    assert_equal 'wait', waited[:choice][:skill]
    policy.after_action(choice: waited[:choice], outcome: { stopped_by: 'done' }, state: state(frame: from + 880), frame: from + 880)
    step(policy, state(frame: from + 880), page)
  end

  def test_long_dialogues_never_let_link_leave_before_every_person_is_exhausted
    leave = ok('skill' => 'explore', 'params' => { 'direction' => 'down' }, 'transcription' => 'Words.')
    p = setup_revisit(skill: Array.new(8) { leave }, entities: [MARINE, TARKIN])
    talks = []
    step(p, state)
    result = step(p, state)
    frame = 100
    5.times do
      assert_equal 'talk_to', result[:choice][:skill], result[:justification]
      who = result[:choice][:params] == { row: 3, col: 5 } ? 62 : 63
      talks << who
      p.after_action(choice: result[:choice], outcome: { stopped_by: 'done', talked: true, entity: { type: who, slot: who - 62, kind: 'npc' } },
                     state: state(frame: frame + 20), frame: frame + 20)
      result = long_conversation(p, text_page(who == 62 ? 40 : 60), from: frame + 30)
      frame += 1000
      break if result[:choice][:skill] != 'talk_to'
    end
    assert_equal [62, 62, 63, 63], talks
    assert_equal 'explore', result[:choice][:skill]
    assert_equal %i[exhausted exhausted], [62, 63].map { |type| @talk_log.last_status(place: [163, 16], entity: type) }
  end

  def test_no_revisit_without_an_npc_entity_or_while_a_dialogue_is_open
    p = setup_revisit(skill: [walk, walk], entities: [TARKIN.merge(kind: :unknown)])
    step(p, state)
    assert_equal 'claude', step(p, state(frame: 200, milestone: :shield))[:agent]
    @people = [TARKIN]
    assert_equal 'advance_dialogue', step(p, state(frame: 300, milestone: :shield, **OPEN), text_page(10))[:choice][:skill]
  end

  def test_a_revisit_also_replaces_a_choose_objective_point
    p = setup_revisit(skill: [walk], goal: failing('no objective'))
    step(p, state(frame: 50), nil)
    assert_nil @objectives.current
    @client.calls.clear
    point = p.decision_point_for(state)
    assert_equal :choose_skill, point.name
    assert_equal ['talk_to', 'delegated'], p.decide(point, state, context).then { |r| [r[:choice][:skill], r[:agent]] }
    assert_empty @client.calls
  end

  def test_no_revisit_when_the_budget_is_nearly_exhausted
    budget = Koholint::Budget.new(frames: 1500, clock: ->(*) { 0 })
    p = Koholint::Policies::Delegated.new(client: (@client = ScriptedClient.new(objective: objective, skill: [walk, walk])), registry: Koholint::Skills::Registry.default,
                                          objectives: (@objectives = Koholint::Objectives.new(trace:)), manual: 'notes', budget:)
    @people = [TARKIN]
    step(p, state)
    assert_equal 'claude', step(p, state(frame: 200))[:agent]
  end

  def test_a_hit_no_longer_holds_the_revisit_and_it_keeps_no_objective_bookkeeping
    p = setup_revisit(skill: [walk, walk, walk])
    step(p, state)
    p.observe(state(frame: 150), frame: 150)
    p.observe(state(frame: 160, hp: 20), frame: 160)
    assert_equal 'delegated', step(p, state(frame: 200, hp: 20))[:agent]
    revisit = step(p, state(frame: 500, hp: 20))
    assert_equal 'delegated', revisit[:agent]
    attempts = @objectives.attempts_for_prompt.dup
    p.after_action(choice: revisit[:choice], outcome: { stopped_by: 'no_path', talked: false, blocked_at: { row: 4, col: 6, direction: :right } },
                   state: state(frame: 520, hp: 20), frame: 520)
    assert_equal attempts, @objectives.attempts_for_prompt
  end

  def test_a_reading_taken_while_the_dialogue_is_still_open_is_never_cached
    p = setup_revisit(skill: [ok('skill' => 'advance_dialogue', 'params' => {}, 'transcription' => 'Partial words.')], entities: [])
    step(p, state)
    40.times do |i|
      at = state(frame: 100 + (i * 30), **OPEN)
      p.after_action(choice: step(p, at, text_page(40))[:choice], outcome: { stopped_by: 'done' }, state: at, frame: at.frame + 30)
    end
    read = step(p, state(frame: 1300, **OPEN), text_page(40))
    assert_equal 5, @client.calls.last[:images].size
    refute(read[:transcription].any? { |entry| entry.key?(:conversation) })
    assert_nil @talk_log.pages_for(Koholint::Vision::DialogueShot.signature([Koholint::Vision::DialogueShot.text_rows(text_page(40))]))
  end

  def test_a_longer_reading_replaces_a_shorter_one
    @talk_log = Koholint::TalkLog.new
    @talk_log.store_pages('a' * 16, ['Hi'])
    @talk_log.store_pages('a' * 16, ['Hi there, friend'])
    @talk_log.store_pages('a' * 16, ['Hi'])
    assert_equal ['Hi there, friend'], @talk_log.pages_for('a' * 16)
  end

  class AutopilotSpy
    attr_reader :calls

    def initialize = (@calls = [])
    def acted(skill:, outcome:) = @calls << [skill, outcome]
    def model_called(**) = nil
    def next_choice(**) = nil
    def objective_hold(**) = 'spy'
  end

  def test_an_unread_sign_is_engaged_before_the_model_and_hidden_from_the_autopilot
    p = setup_revisit(skill: [walk, walk], entities: [])
    autopilot = AutopilotSpy.new
    p.instance_variable_set(:@autopilot, autopilot)
    signs = [{ object: 99, cell: [2, 3], kind: :sign, verified: true }]
    with_signs = context.merge(objects: -> { signs })
    p.prepare(with_signs)
    engage = p.decide(p.decision_point_for(state), state, with_signs)
    assert_equal [{ skill: 'talk_to', params: { row: 2, col: 3 } }, 'delegated'], engage.values_at(:choice, :agent)
    assert_match(/\Aengage sign at \(2,3\), round 1/, engage[:justification])
    assert_empty @client.calls
    p.after_action(choice: engage[:choice], outcome: { stopped_by: 'no_response', talked: false }, state: state(frame: 150), frame: 150)
    assert_empty autopilot.calls
    p.decide(p.decision_point_for(state(frame: 160)), state(frame: 160), with_signs)
    p.after_action(choice: { skill: 'talk_to', params: { row: 2, col: 3 } }, outcome: { stopped_by: 'no_response', talked: false }, state: state(frame: 200), frame: 200)
    asked = p.decide(p.decision_point_for(state(frame: 210)), state(frame: 210), with_signs)
    assert_equal 'claude', asked[:agent]
    assert_includes @client.calls.last[:prompt], '- at (2,3): sign: tried, no text yet'
    assert_equal [{ sign: { place: [163, 16], cell: [2, 3] }, round: 2, outcome: 'unreachable' }], asked[:notables].map { |note| note[:detail] }
  end
end
