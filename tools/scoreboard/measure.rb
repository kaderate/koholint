require 'json'
require 'koholint'
require 'koholint/deciders'
require 'koholint/items'
require 'koholint/place_kinds'
require 'koholint/summary'
require 'koholint/trace'

module Scoreboard
  # What a run achieved and what it cost, read from its trace and manifest only: no emulator, no model.
  module Measure
    PLAY_MODE = 11
    ONE_HEART = 8
    STALL_FRAMES = 4000
    INTRO_PLACES = 2

    module_function

    def place_of(event)
      state = event['state']
      return event['place'] if event['type'] == 'place_card' && event['place'].is_a?(Array)

      [state['room_id'], state['map_id']] if event['type'] == 'perception' && state.is_a?(Hash) && state['game_mode'] == PLAY_MODE
    end

    def fork_frame(manifest) = manifest['parent'].is_a?(Hash) ? manifest['parent']['frame'].to_i : 0

    def death?(event) = event['type'] == 'notable' && event['kind'] == 'death'

    # The progress vector counts the whole run, inherited prefix included; cost, deaths, stalls and rules count the run's own segment.
    # A run measured from `start` (its fork frame unless given) to `upto` (its end unless given): places seen before `start` are not new.
    def segment(dir, start: nil, upto: nil)
      manifest = Koholint::Summary.read_json(File.join(dir, 'manifest.json'))
      start ||= fork_frame(manifest)
      events = Koholint::Trace.read(File.join(dir, 'trace.jsonl'))
      events = events.select { |event| event['frame'].to_i <= upto } if upto
      before = events.filter_map { |event| place_of(event) if event['frame'].to_i < start }.to_set
      { manifest:, start:, events:, before:, new_frames: new_place_frames(events, start, before), last: events.map { |event| event['frame'].to_i }.max || 0 }
    end

    def run(dir, start: nil, upto: nil)
      manifest, start, events, before, new_frames, last = segment(dir, start:, upto:).values_at(:manifest, :start, :events, :before, :new_frames, :last)
      parent = manifest['parent'].is_a?(Hash) ? manifest['parent'] : {}
      own = events.select { |event| event['frame'].to_i >= start }
      frames = [last - start, 0].max
      decisions = own.select { |event| event['type'] == 'decision' }
      calls = decisions.select { |event| event['agent'] == 'claude' }
      usd = decisions.sum { |event| event['cost_usd'].to_f }
      deaths = own.count { |event| death?(event) }
      per = ->(count) { frames.positive? ? (1000.0 * count / frames).round(3) : nil }
      progress = progress(events, Koholint::Summary.read_json(File.join(dir, 'summary.json')))
      {
        run: File.basename(dir), tag: manifest['tag'], flow: manifest['flow_version'], harness_sha: manifest['harness_sha'].to_s[0, 8],
        harness_dirty: manifest['harness_dirty'] || false, parent: parent.slice('id', 'frame'), frames:, progress:,
        items_gained: own.select { |event| event['type'] == 'item_gained' }.map { |event| event['name'] },
        cost: { usd: usd.round(4), calls: calls.size, calls_per_1000f: per.(calls.size),
                calls_at_one_heart: calls.count { |event| event.dig('input', 'hp').to_i <= ONE_HEART } },
        deaths:, deaths_per_1000f: per.(deaths), new_places: new_frames.size, new_places_per_usd: usd.positive? ? (new_frames.size / usd).round(3) : nil,
        stalls: stalls(new_frames, start + frames, start:, before: before.size), rules: rules(decisions)
      }
    end

    def new_place_frames(events, start, before)
      seen = before.dup
      events.each_with_object([]) do |event, frames|
        place = place_of(event)
        frames << event['frame'].to_i if place && event['frame'].to_i >= start && seen.add?(place)
      end
    end

    def progress(events, summary)
      places = events.filter_map { |event| place_of(event) }.uniq
      state = events.reverse_each.find { |event| event['type'] == 'perception' && event['state'].is_a?(Hash) }&.fetch('state')
      dungeons = Koholint::PlaceKinds.catalogue.select { |_, entry| entry['kind'] == 'dungeon' }.keys
      { instruments: summary['instruments'],
        dungeons: dungeons.empty? ? nil : places.map(&:last).uniq.count { |map| dungeons.include?(map) },
        dungeon_keys: dungeon_keys(events, places, dungeons),
        key_items: state ? Koholint::Items.held_ids(state).sort.map { |id| { id:, name: Koholint::Items.name(id, state) } } : [],
        places_seen: places.size, highest_milestone: Koholint::Summary.highest_milestone(events) }
    end

    # Per dungeon entered, whether a key item (a data/items.json entry named like a key) was gained while there. Optional: nil while no dungeon
    # map is catalogued, and a dungeon without a key reads false, never required.
    def dungeon_keys(events, places, dungeons)
      return nil if dungeons.empty?

      keys = Koholint::Items.catalogue.select { |_, item| Koholint::Items.names(item).any? { |name| name.match?(/\b(key|clé|cle)\b/) } }.keys
      gained = events.select { |event| event['type'] == 'item_gained' && keys.include?(event['item'].to_i) && event['place'].is_a?(Array) }.map { |event| event['place'].last }
      places.map(&:last).uniq.select { |map| dungeons.include?(map) }.sort.to_h { |map| [map.to_s, gained.include?(map)] }
    end

    # The intro (title, name entry, opening dialogues) is not a stall: spans count from the frame the run has seen INTRO_PLACES places, or from
    # the fork frame when its prefix already has them.
    def spans(new_frames, last, start:, before:)
      from = before >= INTRO_PLACES ? start : new_frames[INTRO_PLACES - before - 1]
      from ? [from, *new_frames.select { |frame| frame > from }, last].each_cons(2).to_a : []
    end

    def stalls(new_frames, last, start:, before:)
      lengths = spans(new_frames, last, start:, before:).map { |left, right| right - left }
      { count: lengths.count { |span| span >= STALL_FRAMES }, longest_frames: lengths.max || 0 }
    end

    def rules(decisions)
      decisions.each_with_object(Hash.new(0)) do |event, count|
        kind, name = Koholint::Deciders.family(event['justification'].to_s, event['agent'])
        count[name] += 1 if kind == 'rule'
      end.sort_by { |name, n| [-n, name] }.to_h
    end

    def table(results)
      cols = %w[run flow frames usd calls calls/1000f deaths/1000f new_places new/usd places stalls milestone key_items]
      rows = results.map do |r|
        [r[:run], r[:flow], r[:frames], r[:cost][:usd], r[:cost][:calls], r[:cost][:calls_per_1000f], r[:deaths_per_1000f], r[:new_places], r[:new_places_per_usd],
         r[:progress][:places_seen], r[:stalls][:count], r[:progress][:highest_milestone], r[:progress][:key_items].map { |item| item[:name] }.join(', ')]
      end
      ["| #{cols.join(' | ')} |", "|#{'---|' * cols.size}", *rows.map { |row| "| #{row.join(' | ')} |" }].join("\n")
    end
  end
end
