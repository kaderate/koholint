require 'fileutils'
require 'json'
require 'koholint/trace'
require 'koholint/game_state'
require 'koholint/perception'
require 'koholint/items'

module Koholint
  module Summary
    STALL_FRAMES = 3600
    PLACE_STALL_FRAMES = 4000
    INTRO_PLACES = 2
    HP_PER_HEART = Perception::HP_PER_HEART.to_f
    DIAGNOSTIC_NOTABLE_KINDS = %w[damage death frontier_first grid_overlay_stuck lead_leak lead_rejected not_ready_wait revisit stuck unknown_mode].freeze
    TERMINAL = %w[achieved abandoned failed].freeze
    DETERMINISTIC_AGENTS = %w[start_game walk_and_talk engine learner].freeze
    FILE = 'summary.json'.freeze
    VERSION = 12
    LEAD_TIERS = %w[high normal low tip].freeze
    MANIFEST_KEYS = %w[flow_version tag harness_sha prompts_sha model autopilot capabilities].freeze

    module_function

    # Spans between places new to a run; the intro (title, name entry, opening dialogues) is not a stall: spans count from the frame the run has
    # seen INTRO_PLACES places, or from the fork frame when its prefix already has them. A span of PLACE_STALL_FRAMES or more is a stall.
    def place_spans(new_frames, last, start:, before:)
      from = before >= INTRO_PLACES ? start : new_frames[INTRO_PLACES - before - 1]
      from ? [from, *new_frames.select { |frame| frame > from }, last].each_cons(2).to_a : []
    end

    def progress?(event)
      case event['type']
      when 'notable' then !DIAGNOSTIC_NOTABLE_KINDS.include?(event['kind'])
      when 'objective' then true
      else false
      end
    end

    def for(run) = from_events(Trace.read(File.join(run.dir, 'trace.jsonl')), since: run.manifest.dig('parent', 'frame') || 0)

    def model_call?(event)
      event['type'] == 'decision' && !DETERMINISTIC_AGENTS.include?(event['agent']) &&
        !(event['agent'] == 'delegated' && !event['prompt_sha'] && event['cost_usd'].to_f.zero?)
    end

    def write(dir)
      path = File.join(dir, FILE)
      File.write("#{path}.tmp", "#{JSON.pretty_generate(record(dir))}\n")
      File.rename("#{path}.tmp", path)
    rescue StandardError
      FileUtils.rm_f("#{path}.tmp")
      raise
    end

    def record(dir)
      manifest = read_json(File.join(dir, 'manifest.json'))
      events = Trace.read(File.join(dir, 'trace.jsonl'))
      base = from_events(events)
      frames = base[:frames]
      calls = events.select { |e| model_call?(e) }
      latencies = latencies(events)
      objectives = events.select { |e| e['type'] == 'objective' }
      unexhausted = unexhausted_departures(events)
      {
        v: VERSION, run_id: File.basename(dir), **MANIFEST_KEYS.to_h { |key| [key.to_sym, manifest[key]] },
        frames:, dollars: base[:cost_usd].round(6), calls: calls.size,
        calls_per_1000f: per_1000(calls.size, frames), usd_per_1000f: per_1000(base[:cost_usd], frames),
        latency_ms: { median: percentile(latencies, 0.5), p90: percentile(latencies, 0.9) },
        highest_milestone: base[:highest_milestone], milestones: milestones(events), held: held(events), places_seen: visited_places(events).size,
        objectives: { count: objectives.map { |e| e['id'] }.uniq.size, achieved: objectives.select { |e| e['status'] == 'achieved' }.map { |e| e['id'] }.uniq.size },
        stop_reason: events.reverse_each.find { |e| e['type'] == 'stop' }&.fetch('reason'),
        symptoms: symptoms(unexhausted), starred: File.exist?(File.join(dir, 'star.json')),
        cost_by_skill: cost_by_skill(calls), decisions_by_agent: events.select { |e| e['type'] == 'decision' }.map { |e| e['agent'] }.tally,
        usage: usage(events).merge(left_with_unexhausted_people: unexhausted.size),
        capability_uses: capability_uses(events, since: manifest.dig('parent', 'frame').to_i),
        puzzles: puzzles(events)
      }
    end

    # One milestone per first gain of an item or of one of its forms, named from the current catalogue; a milestone item (shield,
    # sword) first perceived without its item_gained (older traces, a fork at the gain frame) counts from that perception.
    def milestones(events)
      gains = events.select { |event| event['type'] == 'item_gained' }.uniq { |event| [event['item'].to_i, event['form']] }
      perceived = events.filter_map { |event| [event.dig('state', 'milestone').to_s, event['frame']] if event['type'] == 'perception' && event['state'].is_a?(Hash) }
                        .uniq(&:first).filter_map do |milestone, frame|
        id = Items.catalogue.find { |_, item| item['milestone'] == milestone }&.first
        { 'item' => id, 'frame' => frame } if id && gains.none? { |gain| gain['item'].to_i == id && !gain['form'] }
      end
      (gains + perceived).sort_by { |gain| gain['frame'].to_i }.map { |gain| { name: Items.gain_name(gain), frame: gain['frame'] } }
    end

    # The items held at the last perceived state, by id, each named by its form in that state.
    def held(events)
      state = events.reverse_each.find { |event| event['type'] == 'perception' && event['state'].is_a?(Hash) }&.fetch('state') or return []
      Items.held_ids(state).sort.map { |id| Items.name(id, state) }
    end

    # World-model breaks the exit graph raised (one per id), per place and kind; all stay open until a bench resolves them.
    def puzzles(events)
      raised = events.select { |event| event['type'] == 'puzzle' }.uniq { |event| event['id'] }
      by_place = raised.group_by { |event| event['place'].join('-') }.transform_values { |list| list.map { |event| event['kind'] }.tally }
      { open: raised.size, by_place: }
    end

    # Uses of learned capabilities per id@version, chosen or run by a moving skill (its clears), and how many changed the target cell's object id.
    def capability_uses(events, since: 0)
      events.each_with_object({}) do |event, uses|
        next unless event['type'] == 'action' && event['frame'] >= since && event['result'].is_a?(Hash)

        [event['result'], *Array(event['result']['clears'])].each do |result|
          capability = result['capability'] or next
          row = uses["#{capability['id']}@#{capability['version']}"] ||= { uses: 0, cleared: 0 }
          row[:uses] += 1
          row[:cleared] += 1 if result.key?('object_before') && result['object_before'] != result['object_after']
        end
      end
    end

    def symptoms(unexhausted)
      return [] if unexhausted.empty?

      [{ kind: 'left_with_unexhausted_people', count: unexhausted.size, evidence: unexhausted }]
    end

    def unexhausted_departures(events)
      require 'koholint/talk_log'
      people = {}
      place = nil
      events.each_with_index.filter_map do |event, index|
        people[event['place']] = Array(event['people']).reject { |person| person['verified'] == false }.map { |person| person['type'] }.uniq if event['type'] == 'place_card'
        now = perceived_place(event) or next
        left = place
        place = now
        next if left.nil? || left == now || people.fetch(left, []).empty?

        log = TalkLog.from_events(events.first(index))
        waiting = people[left].reject { |type| log.last_status(place: left, entity: type) == :exhausted }
        { frame: event['frame'], place: left, people: waiting } unless waiting.empty?
      end
    end

    def cost_by_skill(calls)
      calls.group_by { |e| skill_of(e) }.sort.to_h { |skill, group| [skill, { calls: group.size, usd: group.sum { |e| e['cost_usd'].to_f }.round(6) }] }
    end

    def skill_of(decision)
      choice = decision['choice']
      skill = choice['skill'] if choice.is_a?(Hash) && decision['decision_point'] != 'choose_objective'
      (skill || decision['decision_point']).to_s
    end

    def usage(events)
      started = events.select { |e| e['type'] == 'objective' && e['status'] == 'started' }
      leads = events.select { |e| e['type'] == 'lead' }.map { |e| e['importance'] }.tally
      talks = events.select { |e| e['type'] == 'action' && e['skill'] == 'talk_to' }
      seen = {}
      { goal_changes: [events.count { |e| e['type'] == 'goal' } - 1, 0].max,
        leads: LEAD_TIERS.to_h { |tier| [tier.to_sym, leads[tier] || 0] },
        lead_rejected: events.count { |e| e['type'] == 'notable' && e['kind'] == 'lead_rejected' },
        objectives_by_kind: started.map { |e| (e['predicate']['kind'] if e['predicate'].is_a?(Hash)) || 'unknown' }.tally,
        because_used: started.count { |e| e['because'] },
        talks: talks.size,
        talks_to_known: talks.count { |e| seen.key?(target = [talk_place(e), e['params']&.values_at('row', 'col')]) || !(seen[target] = true) },
        dialogues: events.select { |e| e['type'] == 'dialogue' }.map { |e| [e['frame'], e['place']] }.uniq.size,
        not_ready_frames: events.sum { |e| e['type'] == 'perception' ? e['not_ready_frames'].to_i : 0 },
        not_ready_waits: events.count { |e| e['type'] == 'notable' && e['kind'] == 'not_ready_wait' },
        deaths: events.count { |e| e['type'] == 'notable' && e['kind'] == 'death' },
        damage_events: events.count { |e| e['type'] == 'notable' && e['kind'] == 'damage' },
        stuck_events: events.count { |e| e['type'] == 'notable' && e['kind'] == 'stuck' },
        frontier_first: events.sum { |e| e['type'] == 'notable' && e['kind'] == 'frontier_first' ? Array(e.dig('detail', 'firings')).size : 0 },
        chests_opened: events.count { |e| e['type'] == 'chest_opened' },
        rupees: events.reverse_each.find { |e| e['type'] == 'perception' && e.dig('state', 'rupees') }&.dig('state', 'rupees'),
        **autopilot(events.select { |e| e['type'] == 'decision' }) }
    end

    def autopilot(decisions)
      chains = decisions.chunk_while { |a, b| a['autopilot'] && b['autopilot'] }.select { |chain| chain.first['autopilot'] }
      { autopilot_decisions: decisions.count { |e| e['autopilot'] }, chain_max: chains.map(&:size).max || 0 }
    end

    def talk_place(action)
      from = action['result'].is_a?(Hash) ? action['result']['from'] : nil
      from.is_a?(Hash) ? from.values_at('room', 'map') : nil
    end

    def visited_places(events) = events.filter_map { |event| perceived_place(event) }.uniq

    def perceived_place(event)
      state = event['state']
      return nil unless event['type'] == 'perception' && state.is_a?(Hash)

      game = GameState.new(game_mode: state['game_mode'], game_submode: state['game_submode'])
      [state['room_id'], state['map_id']] unless %i[loading boot].include?(game.phase)
    end

    def per_1000(value, frames) = frames.positive? ? (value * 1000.0 / frames).round(6) : nil

    def latencies(events)
      events.select { |e| e['type'] == 'decision' && e['agent'] == 'claude' && e['latency_ms'].is_a?(Numeric) && e['latency_ms'].positive? }.map { |e| e['latency_ms'] }
    end

    def percentile(samples, fraction) = samples.empty? ? nil : samples.sort[((samples.size - 1) * fraction).ceil]

    def read_json(path)
      value = JSON.parse(File.read(path))
      value.is_a?(Hash) ? value : {}
    rescue SystemCallError, JSON::ParserError
      {}
    end

    def from_events(events, since: 0)
      frames = events.map { |e| e['frame'] }.max || 0
      state = events.reverse_each.find { |e| e['type'] == 'perception' }&.fetch('state')
      {
        health: health(events, state, frames),
        hearts: state && state['hp'] / HP_PER_HEART,
        max_hearts: state && state['max_hp'] / HP_PER_HEART,
        objective: current_objective(events),
        last_notable: events.reverse_each.find { |e| e['type'] == 'notable' && progress?(e) }&.slice('kind', 'detail'),
        highest_milestone: highest_milestone(events),
        frames: frames,
        **cost(events, since:)
      }
    end

    def cost(events, since: 0)
      inherited, own = events.select { |e| e['type'] == 'decision' }.partition { |e| e['frame'] < since }
      { cost_usd: own.sum { |e| e['cost_usd'].to_f }, **(since.positive? ? { inherited_cost_usd: inherited.sum { |e| e['cost_usd'].to_f } } : {}) }
    end

    def highest_milestone(events)
      seen = events.filter_map { |e| e['state']&.fetch('milestone', nil) if e['type'] == 'perception' }
      seen.max_by { |m| Perception::MILESTONES.index(m.to_sym) || 0 }
    end

    def health(events, state, frames)
      return 'stopped' if events.last && events.last['type'] == 'stop'
      return 'dead' if state && state['max_hp'].positive? && state['hp'].zero?

      last_progress = events.select { |e| progress?(e) }.map { |e| e['frame'] }.max || 0
      frames - last_progress >= STALL_FRAMES ? 'stalled' : 'progressing'
    end

    def current_objective(events)
      current = nil
      events.each do |event|
        next unless event['type'] == 'objective'

        current = event['status'] == 'started' ? event['id'] : (current == event['id'] ? nil : current)
      end
      current
    end
  end
end
