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
      items = []
      actions = []
      usd = 0.0
      last = 0
      File.foreach(File.join(dir, 'trace.jsonl')) do |line|
        head = HEAD.match(line[0, 120]) or next
        type = head[1]
        frame = head[2].to_i
        last = frame if frame > last
        case type
        when 'perception'
          next unless line[/"game_mode":(\d+)/, 1].to_i == Measure::PLAY_MODE

          place = line.match(/"room_id":(\d+),"map_id":(\d+)/)
          places[[place[1].to_i, place[2].to_i]] ||= frame if place
        when 'place_card'
          place = line.match(/"place":\[(\d+),(\d+)\]/)
          places[[place[1].to_i, place[2].to_i]] ||= frame if place
        when 'item_gained'
          items << [frame, line[/"item":(\d+)/, 1].to_i]
        when 'action'
          actions << [frame, JSON.parse(line)['result'] || {}] if rooms.any? { |room| line.include?(room) }
        when 'decision'
          usd += line.scan(/"cost_usd":([-\d.eE+]+)/).last&.first.to_f if frame >= start
        end
      end
      { manifest:, start:, places:, items:, actions:, usd: usd.round(4), last: }
    end

    def run(dir, data = load)
      scanned = scan(dir, data)
      manifest, places = scanned.values_at(:manifest, :places)
      frames = {}
      named = {}
      data['stages'].each do |stage|
        after = stage['after'] && frames[stage['after']]
        frames[stage['id']] = stage['after'] && after.nil? ? nil : reached(stage, scanned, after || 0)
        named[stage['id']] = scanned[:items].find { |frame, _| frame == frames[stage['id']] }&.last if stage['kind'] == 'item' && frames[stage['id']]
      end
      parent = manifest['parent'].is_a?(Hash) ? manifest['parent'] : nil
      { run: File.basename(dir), tag: manifest['tag'], flow: manifest['flow_version'], parent: parent&.slice('id', 'frame'), frames: scanned[:last], usd: scanned[:usd],
        stages: frames, items: named.compact,
        places_at: data['places_at'].to_h { |at| [at, scanned[:last] >= at ? places.count { |_, frame| frame <= at } : nil] } }
    end

    def reached(stage, scanned, after)
      places = scanned[:places]
      case stage['kind']
      when 'place'
        frame = places[stage['place']]
        frame if frame && frame >= after
      when 'new_place'
        places.values.select { |frame| frame > after }.min
      when 'dungeon'
        maps = Koholint::PlaceKinds.catalogue.select { |_, entry| entry['kind'] == 'dungeon' }.keys
        places.select { |place, frame| maps.include?(place[1]) && frame >= after }.values.min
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

    def median(values, digits: 0)
      return nil if values.empty?

      sorted = values.sort
      mid = sorted.size / 2
      sorted.size.odd? ? sorted[mid] : ((sorted[mid - 1] + sorted[mid]) / 2.0).round(digits)
    end

    def flow_number(flow) = flow.to_s[/\d+/].to_i

    # Per flow, over its from-boot runs only (a fork inherits its parent's stages): runs, stages reached and the median frame of those that did.
    def summary(results, data)
      results.reject { |result| result[:parent] }.group_by { |result| result[:flow] }.sort_by { |flow, _| flow_number(flow) }.map do |flow, runs|
        { flow:, runs: runs.size, frames: median(runs.map { |result| result[:frames] }), usd: median(runs.map { |result| result[:usd] }, digits: 2),
          stages: data['stages'].to_h { |stage| reach = runs.filter_map { |result| result[:stages][stage['id']] }; [stage['id'], { reached: reach.size, median: median(reach) }] },
          places_at: data['places_at'].to_h { |at| [at, median(runs.filter_map { |result| result[:places_at][at] })] } }
      end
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
      cell = ->(value) { value.nil? ? 'none' : value }
      lines = ["Per flow, from-boot runs: stage reached/runs, median frame of those that reached it; @Nk: median places seen at frame N (runs that got there).", '',
               "| flow | runs | frames | usd | #{labels.join(' | ')} | #{ats.join(' | ')} |", "|#{'---|' * (4 + labels.size + ats.size)}"]
      report[:summary].each do |row|
        stages = data['stages'].map { |stage| s = row[:stages][stage['id']]; s[:reached].zero? ? "0/#{row[:runs]}" : "#{s[:reached]}/#{row[:runs]} #{s[:median]}" }
        lines << "| #{row[:flow]} | #{row[:runs]} | #{row[:frames]} | #{row[:usd]} | #{stages.join(' | ')} | #{data['places_at'].map { |at| row[:places_at][at] || '-' }.join(' | ')} |"
      end
      lines += ['', "| run | tag | flow | from | frames | usd | #{labels.join(' | ')} | #{ats.join(' | ')} |", "|#{'---|' * (6 + labels.size + ats.size)}"]
      report[:runs].each do |result|
        from = result[:parent] ? "#{result[:parent]['id']}@#{result[:parent]['frame']}" : 'boot'
        stages = data['stages'].map { |stage| frame = result[:stages][stage['id']]; item = result[:items][stage['id']]; frame && item && stage['item'].nil? ? "#{frame} (#{item})" : cell.(frame) }
        lines << "| #{result[:run]} | #{result[:tag]} | #{result[:flow]} | #{from} | #{result[:frames]} | #{result[:usd]} | #{stages.join(' | ')} | #{data['places_at'].map { |at| result[:places_at][at] || '-' }.join(' | ')} |"
      end
      lines.join("\n")
    end
  end
end
