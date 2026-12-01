require 'fileutils'
require 'json'
require 'time'
require 'koholint'
require 'set'
require 'koholint/agents/claude_cli'
require 'koholint/agents/context'
require 'koholint/talk_log'
require 'koholint/atlas'
require 'koholint/autopilot'
require 'koholint/config'
require 'koholint/objectives'
require 'koholint/policies/delegated'
require 'koholint/skills/registry'
require 'koholint/trace'
require_relative 'diagnose'
require_relative 'measure'
require_relative 'run'
require_relative 'runs'

module Scoreboard
  # Decision states frozen in stalls (data/stall_states.json): the memory rebuilt at each, and the model asked again from its recorded prompt.
  module Bank
    DATA = File.expand_path('../../data/stall_states.json', __dir__)
    FIELDS = %w[id run lineage frame point place screen class stall source].freeze
    POINTS = %w[choose_objective choose_skill].freeze
    SCORES = { 'toward' => 1, 'neutral' => 0, 'dead' => -1 }.freeze
    # The policy's prompt size (Context.build max_chars): a run trims the manual first to fit the sheet.
    MAX_CHARS = 9000
    NullTrace = Struct.new(:events) { def emit(*, **) = nil }
    Invalid = Class.new(StandardError)
    Asked = Class.new(Exception)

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

    # What the policy knew when it asked: every event before the decision, less the objective start and goal its answer wrote at that frame.
    def prefix(entry, events)
      index = events.index { |event| event['type'] == 'decision' && event['frame'] == entry['frame'] && event['decision_point'] == entry['point'] }
      events.first(index).reject { |event| event['frame'] == entry['frame'] && (event['type'] == 'goal' || (event['type'] == 'objective' && event['status'] == 'started')) }
    end

    # The policy at the decision with its open objective, which resume would drop, adopted by a fresh autopilot.
    def policy(events, frame, memory: Koholint::Policies::Memory.from_events(events))
      objectives = Koholint::Objectives.resume(trace: NullTrace.new, events:, frame:)
      closed = events.select { |event| event['type'] == 'objective' && event['status'] != 'started' }.map { |event| event['id'] }
      open = events.select { |event| event['type'] == 'objective' && event['status'] == 'started' && !closed.include?(event['id']) }.last
      if open
        fields = open.slice('title', 'candidate', 'autopilot').transform_keys(&:to_sym)
        objectives.start(frame: open['frame'], predicate: symbols(open['predicate']), target: symbols(open['target']), **fields)
      end
      autopilot = Koholint::Autopilot.new
      autopilot.adopt(objectives.current)
      Koholint::Policies::Delegated.new(client: nil, registry: Koholint::Skills::Registry.default, objectives:, memory:, autopilot:)
    end

    def symbols(hash) = hash&.to_h { |key, value| [key.to_sym, value] }

    # The policy's own decision chain at the state, stopped where it would call the model.
    def harness(entry, events, state)
      agent = policy(events, entry['frame'])
      agent.define_singleton_method(:ask) { |*| raise Asked }
      point = entry['point'] == 'choose_objective' ? Koholint::DecisionPoint.choose_objective : agent.instance_variable_get(:@skill_point)
      "harness: #{agent.decide(point, state, {})[:justification]}"
    rescue Asked
      'model'
    end

    def game_state(decision) = Koholint::GameState.new(**decision['input'].transform_keys(&:to_sym).slice(*Koholint::GameState.members))

    def name(place) = place && Koholint::Atlas.label(place)

    # The memory at the state under this checkout, a route probe, the policy's own chain up to the model, and the menu without the screen's grid.
    def replay(entry, dir)
      events = Koholint::Trace.read(File.join(dir, 'trace.jsonl'))
      before = prefix(entry, events)
      state = game_state(decision_of(entry, events))
      memory = Koholint::Policies::Memory.from_events(before)
      log = memory.explore_log
      place = state.place
      reachable = log.hops(place).keys - [place]
      untried = [place, *reachable].select { |at| log.work?(at) }
      looped = Array(memory.loop_watch.pending_hint&.dig(:places)).map { |at| at.split('-').map(&:to_i) }
      route = log.route(place, skip: looped)
      candidates = begin
        policy(before, entry['frame'], memory:).send(:build_candidates, state, {}).map { |candidate| candidate[:id] }
      rescue StandardError => e
        ["error: #{e.class}"]
      end
      { id: entry['id'], screen: entry['screen'], class: entry['class'], reachable: reachable.map { |at| name(at) }, untried: untried.map { |at| name(at) },
        probe: probe_line(route), harness: harness(entry, before, state), candidates:, recorded: recorded_candidates(File.read(prompt_path(entry, dir))) }
    end

    def table(rows)
      lines = rows.map do |row|
        "| #{row[:id]} | #{row[:screen]} | #{row[:class]} | #{row[:reachable].size} | #{row[:untried].join(' ')} | #{row[:probe]} | #{row[:harness]} | #{row[:candidates].join(' ')} |"
      end
      ['| state | screen | class | reachable | untried work | route probe | chain | candidates (rebuilt, no grid) |', '|---|---|---|---|---|---|---|---|', *lines].join("\n")
    end

    def probe_line(route) = route ? "untried work in #{name(route[:goal])}" : 'none'

    def recorded_candidates(prompt)
      block = prompt[/^Candidate objectives.*?\n(.*?)(?:\n\n|\z)/m, 1].to_s
      block.lines.filter_map { |line| line[/\A- ([^:]+):/, 1] }
    end

    # The way out (from the last stand on the state's place to the first new place) and the dead ends entered before it, or all after if none.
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

    # A place, a side of the state's place resolved over all the run's crossings, or the state's place.
    def target(entry, choice, later_log)
      place = entry['place']
      return side(place, choice.dig('params', 'direction'), later_log) || place if choice['skill'] == 'explore' && choice.dig('params', 'direction')
      return later_log.route(place)&.dig(:goal) || place if choice['skill'] == 'explore'
      return place if choice['skill']

      id = choice['candidate'].to_s
      return [Integer(::Regexp.last_match(1)), Integer(::Regexp.last_match(2))] if id =~ /\Aplace-(\d+)-(\d+)\z/
      return side(place, id.delete_prefix('exit-'), later_log) || :unknown if id.start_with?('exit-')
      return later_log.ways([Integer(::Regexp.last_match(1)), Integer(::Regexp.last_match(2))])[::Regexp.last_match(3).to_sym] || :unknown if id =~ /\Aside-(\d+)-(\d+)-(up|down|left|right)\z/
      return later_log.ways(place)[[Integer(::Regexp.last_match(1)) - 1, Integer(::Regexp.last_match(2))]] || :unknown if id =~ /\Adoor-(\d+)-(\d+)\z/

      predicate = choice['predicate'].to_h
      return predicate['place'] if predicate['place'] && id.empty?
      return :unknown if id.empty? && %w[new_place leave_place].include?(predicate['kind'])

      place
    end

    # The way a choice aims through, for a way this run never crossed: [place, side or door key], else nil.
    def way_of(entry, choice)
      place = entry['place']
      id = choice['candidate'].to_s
      return [place, choice.dig('params', 'direction').to_sym] if choice['skill'] == 'explore' && Koholint::Geometry::OPPOSITE.key?(choice.dig('params', 'direction').to_s.to_sym)
      return [place, id.delete_prefix('exit-').to_sym] if id.start_with?('exit-')
      return [[Integer(::Regexp.last_match(1)), Integer(::Regexp.last_match(2))], ::Regexp.last_match(3).to_sym] if id =~ /\Aside-(\d+)-(\d+)-(up|down|left|right)\z/
      return [place, [Integer(::Regexp.last_match(1)) - 1, Integer(::Regexp.last_match(2))]] if id =~ /\Adoor-(\d+)-(\d+)\z/

      nil
    end

    # Where the archived runs went through each way they crossed: [place, way] => destinations.
    def atlas_ways(roots = Runs::ROOTS)
      Runs.dirs(roots).each_with_object({}) do |dir, ways|
        log = Koholint::ExploreLog.from_events(Koholint::Trace.read(File.join(dir, 'trace.jsonl')))
        log.instance_variable_get(:@observed).each { |(place, key), seen| (ways[[place, key]] ||= Set.new).merge(seen.keys) }
      end
    end

    # The candidate's whole-island sheet at a choose_objective state where no route reaches untried work, from the events before the decision.
    def with_sheet(entry, events, prompt)
      return prompt unless entry['point'] == 'choose_objective'

      before = prefix(entry, events)
      log = Koholint::ExploreLog.from_events(before)
      return prompt if log.route(entry['place'])

      input = decision_of(entry, events)['input']
      held = Koholint::Items.held_ids(input).map { |id| Koholint::Items.name(id, input) }
      talk = Koholint::TalkLog.from_events(before)
      block = Koholint::Agents::Context.island_block(log.sheet(entry['place']), held:, texts: ->(place) { talk.texts_in(place) }).first or return prompt
      fit(prompt.include?("\n\nFinished objectives:") ? prompt.sub("\n\nFinished objectives:", "\n\n#{block}\n\nFinished objectives:") : "#{prompt}\n\n#{block}")
    end

    # Context.build's trim, in its order: the manual by lines, then the oldest finished objectives down to 5, then the oldest results down to 3.
    def fit(text)
      head, manual = text.split("\n\nGame manual:\n", 2)
      if manual && text.size > MAX_CHARS
        kept = manual[0, [manual.size - (text.size - MAX_CHARS), 0].max]
        kept = kept[0, kept.rindex("\n") || 0]
        text = kept.empty? ? head : "#{head}\n\nGame manual:\n#{kept}"
      end
      [['Finished objectives:', Koholint::Agents::Context::KEEP_FINISHED], ['Last skill results:', Koholint::Agents::Context::KEEP_RESULTS]].each do |title, keep|
        sections = text.split("\n\n")
        index = sections.index { |section| section.start_with?("#{title}\n") } or next
        lines = sections[index].lines(chomp: true).drop(1)
        lines.shift while lines.size > keep && sections.join("\n\n").size - (sections[index].size - [title, *lines].join("\n").size) > MAX_CHARS
        sections[index] = [title, *lines].join("\n")
        text = sections.join("\n\n")
      end
      text
    end

    def side(place, direction, log) = Koholint::Geometry::OPPOSITE.key?(direction.to_s.to_sym) ? log.ways(place)[direction.to_s.to_sym] : nil

    # toward: a place on the run's way out; dead: a place the run entered afterwards that was not on it; neutral: the state's place, an unknown way or
    # anything else.
    # atlas: with an unknown way, toward when an archived run crossed it into a place this run had not entered before the state.
    def score(entry, aim, outcome, atlas: nil)
      return 'toward' if atlas && aim == :unknown && Array(atlas[:ways][atlas[:way]]).any? { |to| !atlas[:seen].include?(to) }
      return 'neutral' if aim == :unknown || aim == entry['place']
      return 'toward' if outcome[:escape]&.include?(aim)
      return 'dead' if outcome[:after].include?(aim)

      'neutral'
    end

    def schema(entry)
      point = entry['point'] == 'choose_objective' ? Koholint::DecisionPoint.choose_objective : policy([], 0, memory: Koholint::Policies::Memory.new).instance_variable_get(:@skill_point)
      [point, Koholint::Agents::Prompts.system_for(point)]
    end

    def client(model)
      command = Koholint::Config.get('CLAUDE_COMMAND').to_s.strip
      Koholint::Agents::ClaudeCli.new(model:, command: command.empty? ? 'claude' : command, lenient: %w[plan])
    end

    # No call starts once max_dollars is spent, so the calls in flight can pass it; the spend goes to the history the daily cap counts.
    def choose(states, roots:, samples:, model:, max_dollars:, history:, daily_cap: Run::DEFAULTS[:daily_cap], parallel: 6, day: Time.now.strftime('%Y%m%d'),
               client: nil, out: $stdout, sheet: false, atlas: nil)
      Run.daily_cap!(history, day, max_dollars, daily_cap)
      out.puts "bank choose: #{states.size} state(s) x #{samples} sample(s), #{max_dollars} USD at most (soft: up to #{parallel} calls in flight can pass it)"
      jobs = states.flat_map { |entry| Array.new(samples) { |k| [entry, k] } }
      spent = 0.0
      lock = Mutex.new
      results = []
      prepared = states.to_h do |entry|
        dir = dir_for(entry, roots)
        events = Koholint::Trace.read(File.join(dir, 'trace.jsonl'))
        prompt = File.read(prompt_path(entry, dir))
        [entry['id'], { prompt: sheet ? with_sheet(entry, events, prompt) : prompt, outcome: outcome(entry, events), log: Koholint::ExploreLog.from_events(events), schema: schema(entry),
                        seen: events.filter_map { |event| Measure.place_of(event) if event['frame'].to_i < entry['frame'] }.uniq, atlas: }]
      end
      Array.new(parallel) do
        Thread.new do
          while (job = lock.synchronize { jobs.shift if spent < max_dollars })
            entry, k = job
            ready = prepared[entry['id']]
            point, system = ready[:schema]
            reply = (client || client(model)).call(system:, prompt: ready[:prompt], schema: point.json_schema)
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
    ensure
      record(history, results) if results&.any?
    end

    def record(history, rows)
      FileUtils.mkdir_p(File.dirname(history))
      File.open(history, 'a') { |file| file.puts(JSON.generate(date: Time.now.utc.iso8601, kind: 'bank', answers: rows.size, usd: rows.sum { |row| row['usd'] }.round(4))) }
    end

    def scored(entry, sample, reply, ready)
      choice = reply.output.is_a?(Hash) ? reply.output.transform_keys(&:to_s) : nil
      row = { 'id' => entry['id'], 'sample' => sample, 'usd' => reply.cost_usd.to_f.round(4), 'error' => reply.error }
      return row.merge('score' => nil) unless choice

      aim = target(entry, choice, ready[:log])
      atlas = ready[:atlas] && { ways: ready[:atlas], way: way_of(entry, choice), seen: ready[:seen] }
      row.merge('choice' => choice.slice('candidate', 'title', 'predicate', 'skill', 'params'), 'aim' => aim.is_a?(Array) ? name(aim) : aim.to_s,
                'score' => score(entry, aim, ready[:outcome], atlas:), 'justification' => choice['justification'].to_s[0, 200])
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
