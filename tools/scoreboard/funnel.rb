require 'json'
require 'koholint'
require 'koholint/place_kinds'
require 'koholint/summary'
require_relative 'measure'
require_relative 'runs'

module Scoreboard
  # The frame at which each run first reached each stage of tools/scoreboard/funnel.json, by string scans of its trace: no emulator, no model.
  module Funnel
    DATA = File.expand_path('funnel.json', __dir__)
    REQUIRED = { 'place' => %w[place], 'walked' => %w[place rows], 'item' => [], 'new_place' => %w[after], 'dungeon' => [] }.freeze
    HEAD = /"type":"(\w+)","frame":(\d+)/
    JUSTIFICATION = /"justification":"((?:[^"\\]|\\.)*)"/
    DECIDERS = %i[model harness replacement].freeze
    Invalid = Class.new(StandardError)

    module_function

    def load(path = DATA)
      data = JSON.parse(File.read(path))
      errors = errors(data)
      raise Invalid, errors.join('; ') unless errors.empty?

      data
    end

    def errors(data)
      stages = data['stages']
      return ['stages must be a non-empty list'] unless stages.is_a?(Array) && !stages.empty?

      at = data['places_at']
      found = []
      found << 'places_at must be ascending positive integers' unless at.is_a?(Array) && at.all? { |n| n.is_a?(Integer) && n.positive? } && at == at.sort.uniq
      seen = []
      stages.each do |stage|
        id = stage['id']
        found << "stage #{id.inspect}: id must be a new non-empty string" unless id.is_a?(String) && !id.empty? && !seen.include?(id)
        found << "#{id}: unknown kind #{stage['kind'].inspect}" unless REQUIRED.key?(stage['kind'])
        found << "#{id}: source missing" unless stage['source'].is_a?(String) && !stage['source'].strip.empty?
        (REQUIRED[stage['kind']] || []).each { |field| found << "#{id}: #{field} missing" unless stage.key?(field) }
        found << "#{id}: place must be [room, map]" if stage.key?('place') && !(stage['place'].is_a?(Array) && stage['place'].size == 2 && stage['place'].all?(Integer))
        found << "#{id}: rows must be integers 0-7" if stage.key?('rows') && !(stage['rows'].is_a?(Array) && !stage['rows'].empty? && stage['rows'].all? { |row| row.is_a?(Integer) && row.between?(0, 7) })
        found << "#{id}: after must name an earlier stage" if stage.key?('after') && !seen.include?(stage['after'])
        found << "#{id}: item must be an integer" if stage.key?('item') && !stage['item'].is_a?(Integer)
        found << "#{id}: except must be integers" if stage.key?('except') && !(stage['except'].is_a?(Array) && stage['except'].all?(Integer))
        found << "#{id}: item and except are exclusive" if stage.key?('item') && stage.key?('except')
        seen << id
      end
      found
    end

    # What the trace shows: first frame of each place, item gains, actions on the cells of walked stages, own dollars and last frame.
    def scan(dir, data)
      manifest = Koholint::Summary.read_json(File.join(dir, 'manifest.json'))
      start = Measure.fork_frame(manifest)
      rooms = data['stages'].select { |stage| stage['kind'] == 'walked' }.map { |stage| %("room":#{stage['place'][0]},) }.uniq
      places = {}
      entries = []
      held = {}
      items = []
      actions = []
      decisions = []
      objectives = []
      other = 0
      usd = 0.0
      last = 0
      File.foreach(File.join(dir, 'trace.jsonl')) do |line|
        head = HEAD.match(line[0, 120]) or next
        type = head[1]
        frame = head[2].to_i
        last = frame if frame > last
        enter = lambda do |match|
          place = [match[1].to_i, match[2].to_i]
          places[place] ||= frame
          entries << [frame, place] unless entries.last&.last == place
        end
        case type
        when 'perception'
          next unless line[/"game_mode":(\d+)/, 1].to_i == Measure::PLAY_MODE

          place = line.match(/"room_id":(\d+),"map_id":(\d+)/)
          enter.(place) if place
          buttons = line.match(/"item_a":(\d+),"item_b":(\d+)/)
          slots = line[/"inventory":\[([\d,]*)\]/, 1].to_s.split(',')
          [*buttons&.captures, *slots].map(&:to_i).reject(&:zero?).each { |id| held[id] ||= frame }
        when 'place_card'
          place = line.match(/"place":\[(\d+),(\d+)\]/)
          enter.(place) if place
        when 'item_gained'
          items << [frame, line[/"item":(\d+)/, 1].to_i]
          line[/"held":\[([\d,]*)\]/, 1].to_s.split(',').map(&:to_i).each { |id| held[id] ||= frame }
        when 'action'
          actions << [frame, JSON.parse(line)['result'] || {}] if rooms.any? { |room| line.include?(room) }
        when 'decision'
          next unless frame >= start

          usd += line.scan(/"cost_usd":([-\d.eE+]+)/).last&.first.to_f
          who, name = decider(line)
          decisions << [frame, who]
          other += 1 if name == 'other harness text'
        when 'objective'
          objectives << (line.include?('"autopilot":true') ? :harness : :model) if frame >= start && line.include?('"status":"started"')
        end
      end
      { manifest:, start:, places:, entries:, held:, items:, actions:, usd: usd.round(4), last:, share: share(decisions, objectives, last, other) }
    end

    # Who decided, as reports/qui-joue.md classes it: the model, a harness rule, a harness answer that replaces the model's, a plain mechanic, a failed call.
    # Returns the decider and the Measure family name.
    def decider(line)
      return [:failed, nil] if line.include?('"fallback":true')

      agent = line[/"agent":"(\w+)"/, 1]
      justification = line[JUSTIFICATION, 1].to_s
      return [:replacement, nil] if agent == 'claude' && justification.include?("replaces the model's")

      kind, name = Measure.family(justification, agent)
      [{ 'model' => :model, 'mechanic' => :mechanical }.fetch(kind, :harness), name]
    end

    # A decision drives the frames up to the next one; an objective is the harness's when the autopilot set it, else the model's (menu or own words).
    def share(decisions, objectives, last, other)
      frames = Hash.new(0)
      decisions.each_with_index { |(frame, who), index| frames[who] += (decisions[index + 1]&.first || last) - frame }
      { decisions: decisions.map(&:last).tally, frames: frames.to_h, objectives: objectives.tally, other: }
    end

    def run(dir, data = load)
      scanned = scan(dir, data)
      manifest, places = scanned.values_at(:manifest, :places)
      frames = {}
      named = {}
      held_by = []
      unknown = data['stages'].select { |stage| stage['kind'] == 'dungeon' && dungeon_maps.empty? }.map { |stage| stage['id'] }
      data['stages'].each do |stage|
        id = stage['id']
        after = stage['after'] && frames[stage['after']]
        next if unknown.include?(id) || (stage['after'] && after.nil?)

        frames[id] = reached(stage, scanned, after || 0)
        named[id] = scanned[:items].find { |frame, _| frame == frames[id] }&.last if stage['kind'] == 'item' && frames[id]
        bound = scanned[:held][stage['item']] if stage['item'] && frames[id].nil?
        next unless bound && bound >= (after || 0)

        frames[id] = bound
        held_by << id
      end
      parent = manifest['parent'].is_a?(Hash) ? manifest['parent'] : nil
      { run: File.basename(dir), tag: manifest['tag'], flow: manifest['flow_version'], parent: parent&.slice('id', 'frame'), frames: scanned[:last], usd: scanned[:usd],
        stages: data['stages'].to_h { |stage| [stage['id'], frames[stage['id']]] }, items: named.compact, held_by:, unknown:, share: scanned[:share],
        places_at: data['places_at'].to_h { |at| [at, scanned[:last] >= at ? places.count { |_, frame| frame <= at } : nil] } }
    end

    def reached(stage, scanned, after)
      places = scanned[:places]
      case stage['kind']
      when 'place'
        scanned[:entries].find { |frame, place| place == stage['place'] && frame >= after }&.first
      when 'new_place'
        places.values.select { |frame| frame > after }.min
      when 'dungeon'
        scanned[:entries].find { |frame, place| dungeon_maps.include?(place[1]) && frame >= after }&.first
      when 'item'
        scanned[:items].find { |frame, item| frame >= after && (stage['item'] ? item == stage['item'] : !stage['except'].to_a.include?(item)) }&.first
      when 'walked'
        room, map = stage['place']
        on = ->(cell) { cell.is_a?(Hash) && cell['room'] == room && cell['map'] == map && stage['rows'].include?(cell['row']) }
        scanned[:actions].find do |frame, result|
          frame >= after && (on.(result['to']) || (result['from'].is_a?(Hash) && result['from']['room'] == room && result['from']['map'] == map &&
                                                   (on.(result['from']) || Array(result['crossed']).any? { |cell| stage['rows'].include?(cell[0]) })))
        end&.first
      end
    end

    def dungeon_maps = Koholint::PlaceKinds.catalogue.select { |_, entry| entry['kind'] == 'dungeon' }.keys

    def median(values, digits: 0)
      return nil if values.empty?

      sorted = values.sort
      mid = sorted.size / 2
      (sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0).round(digits)
    end

    def flow_number(flow) = flow.to_s[/\d+/].to_i

    # Per flow, over its from-boot runs only (a fork inherits its parent's stages): runs, stages reached and the median frame of those that did.
    def summary(results, data)
      results.reject { |result| result[:parent] }.group_by { |result| result[:flow] }.sort_by { |flow, _| flow_number(flow) }.map do |flow, runs|
        { flow:, runs: runs.size, frames: median(runs.map { |result| result[:frames] }), usd: median(runs.map { |result| result[:usd] }, digits: 2),
          stages: data['stages'].to_h { |stage| [stage['id'], stage_summary(stage['id'], runs)] },
          places_at: data['places_at'].to_h { |at| counts = runs.filter_map { |result| result[:places_at][at] }; [at, { runs: counts.size, median: median(counts) }] },
          share: runs.map { |result| result[:share] }.reduce { |sum, share| sum.merge(share) { |_, a, b| a.is_a?(Hash) ? a.merge(b) { |_, x, y| x + y } : a + b } } }
      end
    end

    # Play decisions, then percent of play decisions, play frames and objectives started: model/harness/replacement, objectives model/harness.
    # A run with no model call (a scripted agent or a stub) has no share.
    def share_cells(share)
      counts = share[:decisions]
      n = DECIDERS.sum { |key| counts[key].to_i }
      return [n, '-', '-', '-'] if %i[model replacement failed].sum { |key| counts[key].to_i }.zero?

      percent = lambda do |values, keys|
        total = keys.sum { |key| values[key].to_i }
        total.zero? ? '-' : keys.map { |key| (100.0 * values[key].to_i / total).round }.join('/')
      end
      [n, percent.(counts, DECIDERS), percent.(share[:frames], DECIDERS), percent.(share[:objectives], %i[model harness])]
    end

    # A stage no run can reach yet is n/a; a frame known only as an upper bound (held by then) counts as reached but not in the median.
    def stage_summary(id, runs)
      return { na: true } if runs.all? { |result| result[:unknown].include?(id) }

      reach = runs.select { |result| result[:stages][id] }
      { reached: reach.size, median: median(reach.reject { |result| result[:held_by].include?(id) }.map { |result| result[:stages][id] }) }
    end

    def report(roots: Runs::ROOTS, forks: false)
      data = load
      results = Runs.dirs(roots).filter_map { |dir| run(dir, data) if File.file?(File.join(dir, 'trace.jsonl')) }
      results = results.sort_by { |result| [flow_number(result[:flow]), result[:run]] }
      { summary: summary(results, data), runs: forks ? results : results.reject { |result| result[:parent] }, data: }
    end

    def table(report)
      data = report[:data]
      labels = data['stages'].map { |stage| stage['label'] }
      ats = data['places_at'].map { |at| "@#{at / 1000}k" }
      lines = ["Per flow, from-boot runs: stage reached/runs, median frame of those that reached it; @Nk: median places seen at frame N (runs that got there).",
               'n/a: the stage cannot fire yet; <=F: the item was first seen held at F, its gain is not in the trace.', '',
               "| flow | runs | frames | usd | #{labels.join(' | ')} | #{ats.join(' | ')} |", "|#{'---|' * (4 + labels.size + ats.size)}"]
      report[:summary].each do |row|
        stages = data['stages'].map do |stage|
          s = row[:stages][stage['id']]
          next 'n/a' if s[:na]

          [("#{s[:reached]}/#{row[:runs]}"), s[:median]].compact.join(' ')
        end
        ats = data['places_at'].map { |at| s = row[:places_at][at]; s[:median] ? "#{s[:median]} (#{s[:runs]})" : '-' }
        lines << "| #{row[:flow]} | #{row[:runs]} | #{row[:frames]} | #{row[:usd]} | #{stages.join(' | ')} | #{ats.join(' | ')} |"
      end
      lines += ['', "| run | tag | flow | from | frames | usd | #{labels.join(' | ')} | #{ats.join(' | ')} |", "|#{'---|' * (6 + labels.size + ats.size)}"]
      report[:runs].each do |result|
        from = result[:parent] ? "#{result[:parent]['id']}@#{result[:parent]['frame']}" : 'boot'
        stages = data['stages'].map do |stage|
          id = stage['id']
          frame = result[:stages][id]
          next 'n/a' if result[:unknown].include?(id)
          next 'none' unless frame
          next "<=#{frame}" if result[:held_by].include?(id)

          result[:items][id] && stage['item'].nil? ? "#{frame} (#{result[:items][id]})" : frame
        end
        lines << "| #{result[:run]} | #{result[:tag]} | #{result[:flow]} | #{from} | #{result[:frames]} | #{result[:usd]} | #{stages.join(' | ')} | #{data['places_at'].map { |at| result[:places_at][at] || '-' }.join(' | ')} |"
      end
      lines += ['', 'Model share: n play decisions; % of play decisions and of play frames decided by model/harness/replacement (dialogue pages, scene and screen waits, boot script, game over and failed calls left out), % of objectives started by model/harness; - when no model was called (scripted agents, stubs).',
                '', '| flow | runs | n | decisions | frames | objectives |', '|---|---|---|---|---|---|']
      lines += report[:summary].map { |row| "| #{row[:flow]} | #{row[:runs]} | #{share_cells(row[:share]).join(' | ')} |" }
      others = report[:summary].select { |row| row[:share][:other].positive? }
      lines += ['', "Harness decisions no family of Measure names ('other harness text', counted as harness): #{others.sum { |row| row[:share][:other] }}#{others.empty? ? '' : " (#{others.map { |row| "#{row[:flow]} #{row[:share][:other]}" }.join(', ')})"}."]
      lines += ['', '| run | tag | flow | from | n | decisions | frames | objectives |', '|---|---|---|---|---|---|---|---|']
      lines += report[:runs].map do |result|
        from = result[:parent] ? "#{result[:parent]['id']}@#{result[:parent]['frame']}" : 'boot'
        "| #{result[:run]} | #{result[:tag]} | #{result[:flow]} | #{from} | #{share_cells(result[:share]).join(' | ')} |"
      end
      lines.join("\n")
    end
  end
end
