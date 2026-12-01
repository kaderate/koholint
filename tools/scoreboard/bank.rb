require 'json'
require 'koholint'
require 'koholint/agents/claude_cli'
require 'koholint/atlas'
require 'koholint/config'
require 'koholint/objectives'
require 'koholint/policies/delegated'
require 'koholint/skills/registry'
require 'koholint/trace'
require_relative 'diagnose'
require_relative 'measure'
require_relative 'runs'

module Scoreboard
  # The stall-state bank (data/stall_states.json): decision states frozen in runs, the memory and harness rebuilt at each under the current code,
  # and the model asked again from the prompt the run recorded there, each answer scored against what the run did afterwards.
  module Bank
    DATA = File.expand_path('../../data/stall_states.json', __dir__)
    FIELDS = %w[id run lineage frame point place screen class stall source].freeze
    POINTS = %w[choose_objective choose_skill].freeze
    SCORES = { 'toward' => 1, 'neutral' => 0, 'dead' => -1 }.freeze
    NullTrace = Struct.new(:events) { def emit(*, **) = nil }
    Invalid = Class.new(StandardError)

    module_function

    def load(path = DATA)
      states = JSON.parse(File.read(path)).fetch('states')
      errors = states.flat_map { |entry| entry_errors(entry) }
      dup = states.map { |entry| entry['id'] }.tally.select { |_, count| count > 1 }.keys
      errors << "duplicate ids #{dup.join(', ')}" unless dup.empty?
      raise Invalid, errors.join('; ') unless errors.empty?

      states
    end

    def entry_errors(entry)
      id = entry['id']
      return ["#{id}: fields #{(FIELDS - entry.keys) | (entry.keys - FIELDS)}"] unless entry.keys.sort == FIELDS.sort
      return ["#{id}: point #{entry['point']}"] unless POINTS.include?(entry['point'])

      errors = []
      errors << "#{id}: class #{entry['class']}" unless Diagnose::CLASSES.include?(entry['class'])
      errors << "#{id}: screen #{entry['screen']} is not the label of #{entry['place']}" unless entry['screen'] == Koholint::Atlas.label(entry['place'])
      errors << "#{id}: frame outside its stall" unless entry['frame'].between?(*entry['stall'].values_at('from', 'to'))
      errors
    end

    def dir_for(entry, roots = Runs::ROOTS) = Runs.dirs(roots).find { |dir| File.basename(dir) == entry['run'] }

    # The trace line a state names: the decision of its point at its frame, in its place, with the prompt the run recorded for it.
    def resolve_errors(entry, dir)
      return ["#{entry['id']}: run #{entry['run']} not found"] unless dir

      decision = decision_of(entry, Koholint::Trace.read(File.join(dir, 'trace.jsonl')))
      return ["#{entry['id']}: no #{entry['point']} decision at frame #{entry['frame']}"] unless decision

      errors = []
      errors << "#{entry['id']}: decision in #{place_of(decision)}" unless place_of(decision) == entry['place']
      errors << "#{entry['id']}: no recorded prompt" unless File.file?(prompt_path(entry, dir))
      errors
    end

    def decision_of(entry, events)
      events.find { |event| event['type'] == 'decision' && event['frame'] == entry['frame'] && event['decision_point'] == entry['point'] && event['agent'] == 'claude' }
    end

    def place_of(decision) = decision['input'].values_at('room_id', 'map_id')

    def prompt_path(entry, dir) = File.join(dir, 'prompts', "#{entry['frame']}-#{entry['point']}.txt")

    # What the policy knew when it asked: every event before the decision, less the objective and goal its answer wrote at that frame.
    def prefix(entry, events)
      index = events.index { |event| event['type'] == 'decision' && event['frame'] == entry['frame'] && event['decision_point'] == entry['point'] }
      events.first(index).reject { |event| event['frame'] == entry['frame'] && %w[objective goal].include?(event['type']) }
    end

    def policy(events, frame)
      Koholint::Policies::Delegated.new(client: nil, registry: Koholint::Skills::Registry.default,
                                        objectives: Koholint::Objectives.resume(trace: NullTrace.new, events:, frame:),
                                        memory: Koholint::Policies::Memory.from_events(events))
    end

    def game_state(decision) = Koholint::GameState.new(**decision['input'].transform_keys(&:to_sym).slice(*Koholint::GameState.members))

    def name(place) = place && Koholint::Atlas.label(place)

    # The memory and the harness at the state under this checkout: reachable places, places with untried work, what the loop break and the
    # zero cap would answer, and the candidates the menu would hold (the current screen's own exits need its grid, which only a replay has).
    def replay(entry, dir)
      events = Koholint::Trace.read(File.join(dir, 'trace.jsonl'))
      before = prefix(entry, events)
      decision = decision_of(entry, events)
      state = game_state(decision)
      agent = policy(before, entry['frame'])
      log = agent.instance_variable_get(:@explore_log)
      place = state.place
      reachable = log.hops(place).keys - [place]
      untried = [place, *reachable].select { |at| log.work?(at) }
      zero = agent.send(:zero_cap, Koholint::DecisionPoint.choose_skill(Koholint::Skills::Registry.default), state, {})
      loop_break = agent.send(:loop_break, Koholint::DecisionPoint.choose_objective, state, {})
      route = log.route(place)
      fallback = log.least_visited(place) unless route
      candidates = begin
        agent.send(:build_candidates, state, {}).map { |candidate| candidate[:id] }
      rescue StandardError => e
        ["error: #{e.class}"]
      end
      { id: entry['id'], screen: entry['screen'], class: entry['class'], reachable: reachable.map { |at| name(at) }, untried: untried.map { |at| name(at) },
        route: name(route&.dig(:goal)), fallback: name(fallback&.dig(:goal)), harness: harness_line(zero, loop_break, route, fallback),
        candidates:, recorded: recorded_candidates(File.read(prompt_path(entry, dir))) }
    end

    def table(rows)
      lines = rows.map do |row|
        "| #{row[:id]} | #{row[:screen]} | #{row[:class]} | #{row[:reachable].size} | #{row[:untried].join(' ')} | #{row[:harness]} | #{row[:candidates].join(' ')} |"
      end
      ['| state | screen | class | reachable | untried work | harness | candidates (rebuilt, no grid) |', '|---|---|---|---|---|---|---|', *lines].join("\n")
    end

    def harness_line(zero, loop_break, route, fallback)
      return "loop break: #{loop_break[:justification]}" if loop_break
      return "zero cap: #{zero[:justification]}" if zero
      return "route to untried work in #{name(route[:goal])}" if route
      return "no untried work reachable: the fallback goes to #{name(fallback[:goal])}" if fallback

      'no untried work reachable and no fallback: the model chooses'
    end

    def recorded_candidates(prompt)
      block = prompt[/^Candidate objectives.*?\n(.*?)(?:\n\n|\z)/m, 1].to_s
      block.lines.filter_map { |line| line[/\A- ([^:]+):/, 1] }
    end

    # Where the run went from the state: the places it entered until the first place new to it, and the ones on the way out (from the last time it
    # stood on the state's place). Without a new place before the run ends, every place it entered afterwards was a dead end.
    def outcome(entry, events)
      sequence = events.filter_map { |event| [event['frame'].to_i, Measure.place_of(event)] if event['frame'].to_i >= entry['frame'] && Measure.place_of(event) }
      seen = events.filter_map { |event| Measure.place_of(event) if event['frame'].to_i < entry['frame'] }.uniq
      visits = sequence.map(&:last).chunk_while { |a, b| a == b }.map(&:first)
      first_new = visits.index { |place| !seen.include?(place) }
      return { escape: nil, after: visits.uniq - [entry['place']] } unless first_new

      last_here = visits.first(first_new).rindex(entry['place']) || -1
      escape = visits[(last_here + 1)..first_new].uniq
      { escape:, after: visits.first(first_new).uniq - escape - [entry['place']] }
    end

    # Where a choice aims: a place, a side of the state's place (resolved over the whole run's crossings, later ones included) or the state's place.
    def target(entry, choice, later_log)
      place = entry['place']
      return side(place, choice.dig('params', 'direction'), later_log) || place if choice['skill'] == 'explore' && choice.dig('params', 'direction')
      return later_log.route(place)&.dig(:goal) || place if choice['skill'] == 'explore'
      return place if choice['skill']

      id = choice['candidate'].to_s
      return [Integer(::Regexp.last_match(1)), Integer(::Regexp.last_match(2))] if id =~ /\Aplace-(\d+)-(\d+)\z/
      return side(place, id.delete_prefix('exit-'), later_log) || :unknown if id.start_with?('exit-')
      return later_log.ways(place)[[Integer(::Regexp.last_match(1)) - 1, Integer(::Regexp.last_match(2))]] || :unknown if id =~ /\Adoor-(\d+)-(\d+)\z/

      predicate = choice['predicate'].to_h
      return predicate['place'] if predicate['place'] && id.empty?
      return :unknown if id.empty? && %w[new_place leave_place].include?(predicate['kind'])

      place
    end

    def side(place, direction, log) = Koholint::Geometry::OPPOSITE.key?(direction.to_s.to_sym) ? log.ways(place)[direction.to_s.to_sym] : nil

    # toward: a place on the run's way out; dead: a place the run entered afterwards that was not on it; neutral: the state's place, an unknown way or
    # anything else.
    def score(entry, aim, outcome)
      return 'neutral' if aim == :unknown || aim == entry['place']
      return 'toward' if outcome[:escape]&.include?(aim)
      return 'dead' if outcome[:after].include?(aim)

      'neutral'
    end

    def schema(entry)
      point = entry['point'] == 'choose_objective' ? Koholint::DecisionPoint.choose_objective : policy([], 0).instance_variable_get(:@skill_point)
      [point, Koholint::Agents::Prompts.system_for(point)]
    end

    def client(model)
      command = Koholint::Config.get('CLAUDE_COMMAND').to_s.strip
      Koholint::Agents::ClaudeCli.new(model:, command: command.empty? ? 'claude' : command, lenient: %w[plan])
    end

    # Asks the model samples times per state from the recorded prompt, in parallel, and scores each answer; stops starting calls once max_dollars is spent.
    def choose(states, roots:, samples:, model:, max_dollars:, parallel: 6, out: $stdout)
      jobs = states.flat_map { |entry| Array.new(samples) { |k| [entry, k] } }
      spent = 0.0
      lock = Mutex.new
      results = []
      prepared = states.to_h do |entry|
        dir = dir_for(entry, roots)
        events = Koholint::Trace.read(File.join(dir, 'trace.jsonl'))
        [entry['id'], { prompt: File.read(prompt_path(entry, dir)), outcome: outcome(entry, events), log: Koholint::ExploreLog.from_events(events), schema: schema(entry) }]
      end
      Array.new(parallel) do
        Thread.new do
          while (job = lock.synchronize { jobs.shift if spent < max_dollars })
            entry, k = job
            ready = prepared[entry['id']]
            point, system = ready[:schema]
            reply = client(model).call(system:, prompt: ready[:prompt], schema: point.json_schema)
            row = scored(entry, k, reply, ready)
            lock.synchronize do
              spent += reply.cost_usd.to_f
              results << row
              out.puts JSON.generate(row)
            end
          end
        end
      end.each(&:join)
      results
    end

    def scored(entry, sample, reply, ready)
      choice = reply.output.is_a?(Hash) ? reply.output.transform_keys(&:to_s) : nil
      row = { 'id' => entry['id'], 'sample' => sample, 'usd' => reply.cost_usd.to_f.round(4), 'error' => reply.error }
      return row.merge('score' => nil) unless choice

      aim = target(entry, choice, ready[:log])
      row.merge('choice' => choice.slice('candidate', 'title', 'predicate', 'skill', 'params'), 'aim' => aim.is_a?(Array) ? name(aim) : aim.to_s,
                'score' => score(entry, aim, ready[:outcome]), 'justification' => choice['justification'].to_s[0, 200])
    end

    def summary(states, rows)
      by_class = states.group_by { |entry| entry['class'] }
      by_class.map do |klass, group|
        ids = group.map { |entry| entry['id'] }
        scored = rows.select { |row| ids.include?(row['id']) && row['score'] }
        tally = scored.map { |row| row['score'] }.tally
        { class: klass, states: group.size, answers: scored.size, toward: tally.fetch('toward', 0), neutral: tally.fetch('neutral', 0), dead: tally.fetch('dead', 0),
          mean: scored.empty? ? nil : (scored.sum { |row| SCORES[row['score']] }.to_f / scored.size).round(2), usd: rows.select { |row| ids.include?(row['id']) }.sum { |row| row['usd'] }.round(2) }
      end
    end
  end
end
