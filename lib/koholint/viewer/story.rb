require 'koholint'
require 'koholint/atlas'
require 'koholint/deciders'
require 'koholint/dialogues'
require 'koholint/place_kinds'
require 'koholint/summary'
require 'koholint/trace'

module Koholint
  module Viewer
    module Story
      CACHE = {}
      CACHE_LOCK = Mutex.new
      MAX_RUNS = 6
      THOUGHT_CAP = 300
      WHAT_CAP = 80
      MENU_ITEMS = 6
      MENU_CAP = 60
      STUCK = %w[stuck grid_overlay_stuck].freeze
      SIDES = { 'right' => 1, 'left' => -1, 'down' => 16, 'up' => -16 }.freeze

      module_function

      def for(run_dir)
        trace = Trace.located(File.join(run_dir, Atlas::TRACE))
        stamp = File.exist?(trace) ? [File.mtime(trace).to_f, File.size(trace)] : nil
        CACHE_LOCK.synchronize do
          found = CACHE.delete(run_dir)
          if found && found[:stamp] == stamp
            CACHE[run_dir] = found
            return found[:value]
          end
        end
        value = build(run_dir)
        CACHE_LOCK.synchronize do
          CACHE[run_dir] = { stamp:, value: }
          CACHE.shift while CACHE.size > MAX_RUNS
        end
        value
      end

      def build(run_dir)
        manifest = Summary.read_json(File.join(run_dir, 'manifest.json'))
        events = Trace.read(File.join(run_dir, Atlas::TRACE))
        fork = manifest.dig('parent', 'frame').to_i
        story = { run: File.basename(run_dir), flow: manifest['flow_version'], parent: manifest.dig('parent', 'id'), fork:, end: fork,
                  objectives: [], skills: [], marks: [], trail: [], body: [], held: [], decisions: [], goals: [] }
        titles = {}
        seen = {}
        leads = {}
        places = {}
        moves = []
        current = nil
        respawn = false
        events.each do |event|
          frame = event['frame'].to_i
          story[:end] = frame if frame > story[:end]
          case event['type']
          when 'perception'
            place = Summary.perceived_place(event)
            next unless place

            state = event['state']
            label = Atlas.label(place)
            body = [state['hp'], state['max_hp']]
            story[:body] << [frame, *body] if story[:body].last&.drop(1) != body
            next if label == current

            known = places[label] ||= place_info(place)
            last = current && places[current]
            known[:door] ||= last[:label] if last && !respawn && last[:grid] && !known[:grid]
            respawn = false
            current = label
            story[:trail] << [frame, label]
            next if seen[label]

            seen[label] = true
            story[:marks] << [frame, 'place', label] unless frame < fork
          when 'place_card'
            next unless event['place'].is_a?(Array) && event['exits'].is_a?(Hash)

            known = places[Atlas.label(event['place'])] ||= place_info(event['place'])
            (event['exits'].keys & SIDES.keys).each { |side| known[:exits][side] ||= frame }
          when 'place_name'
            next unless event['place'].is_a?(Array) && event['name'].is_a?(String)

            known = places[Atlas.label(event['place'])] ||= place_info(event['place'])
            known[:said] << [frame, event['name']]
          when 'decision'
            moves << [frame, *Deciders.of(event)] if frame >= fork
            decision(story, event, frame, current) if frame >= fork
            skill = event.dig('choice', 'skill')
            story[:skills] << [frame, skill] if skill && event['agent'] == 'claude'
          when 'objective'
            titles[event['id']] ||= event['title'] || event.dig('predicate', 'kind')
            story[:objectives] << [frame, event['status'], titles[event['id']], event['autopilot'] ? true : false, event['id'],
                                   origin(event), leads[event['because']], target(event)]
          when 'lead'
            leads[event['id']] = Dialogues.clean(event['claim'] || event['quote'], THOUGHT_CAP) if event['id']
          when 'goal'
            story[:goals] << [frame, Dialogues.clean(event['text'], THOUGHT_CAP)]
          when 'item_gained'
            story[:held] << [frame, Array(event['held'])]
            story[:marks] << [frame, 'item', event['item']] if frame >= fork
          when 'notable'
            respawn = true if event['kind'] == 'death'
            story[:marks] << [frame, 'death', current] if event['kind'] == 'death' && frame >= fork
            story[:marks] << [frame, 'stuck', current] if STUCK.include?(event['kind']) && frame >= fork
          end
        end
        names(places, Summary.read_json(File.join(run_dir, 'world.json'))['places'])
        stalls(story, seen_before: story[:trail].select { |row| row[0] < fork }.map(&:last).uniq.size)
        story.merge(places: places.transform_values { |info| info.except(:label) }, lanes: lanes(story, moves), progress: progress,
                    dialogues: merged(Dialogues.from_events(events)))
      end

      def place_info(place)
        { label: Atlas.label(place), id: place, grid: PlaceKinds.grid?(place), kind: PlaceKinds.kind(place), door: nil, exits: {}, said: [] }
      end

      # The names the model gave a place, as [frame, name], shown as its words and never as the title. A trace without place_name events
      # falls back on world.json, whose name has no frame.
      def names(places, world)
        return unless world.is_a?(Hash)

        world.each_value do |entry|
          next unless entry.is_a?(Hash) && entry['place'].is_a?(Array) && entry['name'].is_a?(String)

          known = places[Atlas.label(entry['place'])]
          known[:said] = [[0, entry['name']]] if known && known[:said].empty?
        end
      end

      # A decision that plays (not a page, a wait or the boot script), as [frame, who, rule, point, what, why, usd, place, rule id, menu]:
      # the rule id is the one the harness wrote (traces before it have none), the menu what a model call was offered.
      def decision(story, event, frame, current)
        who, rule = Deciders.of(event)
        return if who == :mechanical

        story[:decisions] << [frame, who.to_s, who == :harness ? rule : nil, event['decision_point'], what(event['choice']),
                              Dialogues.clean(event['justification'], THOUGHT_CAP), event['cost_usd'].to_f.round(4), current, event['rule'],
                              (menu(event['options']) if event['agent'] == 'claude')]
      end

      def menu(options)
        offered = Array(options).select { |option| option.is_a?(Hash) && option['label'].is_a?(String) }
        return nil if offered.empty?

        picked = offered.find { |option| option['picked'] }
        skills = offered.count { |option| option['id'].to_s.start_with?('skill-') }
        { n: offered.size, skills:, picked: picked && Dialogues.clean(picked['label'], MENU_CAP),
          items: offered.reject { |option| option['id'].to_s.start_with?('skill-') }.first(MENU_ITEMS).map { |option| Dialogues.clean(option['label'], MENU_CAP) } }
      end

      def what(choice)
        return '' unless choice.is_a?(Hash)

        text = choice['title'] || [choice['skill'], (choice['params'] || {}).map { |key, value| "#{key}=#{value.is_a?(String) ? value : JSON.generate(value)}" }.join(' ')].compact.join(' ')
        text = "press #{Array(choice['buttons']).join('+')}" if text.empty? && choice['buttons']
        Dialogues.clean(text, WHAT_CAP)
      end

      # Who set an objective: the autopilot, the model picking a candidate of the harness's menu, or the model in its own words.
      def origin(event)
        return nil unless event['status'] == 'started'
        return 'harness' if event['autopilot']

        event['candidate'] ? 'model_menu' : 'model'
      end

      def target(event)
        place = event.dig('target', 'place') || event.dig('predicate', 'place')
        place.is_a?(Array) && place.size == 2 ? Atlas.label(place) : nil
      end

      def stalls(story, seen_before:)
        news = story[:marks].select { |mark| mark[1] == 'place' }.map(&:first)
        Summary.place_spans(news, story[:end], start: story[:fork], before: seen_before).each do |left, right|
          story[:marks] << [left, 'stall', right] if right - left >= Summary::PLACE_STALL_FRAMES
        end
        story[:marks].sort_by!(&:first)
      end

      # Three lanes of [from, to, who, rule]: who set the open objective, who chose the playing skill, and the mechanics (pages, waits).
      def lanes(story, moves)
        last = story[:end]
        play = []
        mechanic = []
        moves.each_with_index do |(frame, who, rule), index|
          upto = moves[index + 1]&.first || last
          next if upto <= frame

          who == :mechanical ? mechanic << [frame, upto, 'mechanical', nil] : play << [frame, upto, who.to_s, who == :harness ? rule : nil]
        end
        { strategy: joined(strategy(story[:objectives], story[:fork], last)), decision: joined(play), mechanic: joined(mechanic) }
      end

      def strategy(objectives, fork, last)
        open = {}
        changes = objectives.filter_map do |frame, status, _, _, id, origin|
          status == 'started' ? open[id] = origin : open.delete(id)
          [frame, open.values.last]
        end
        changes = changes.reverse.uniq(&:first).reverse
        changes.each_with_index.filter_map do |(frame, who), index|
          from = [frame, fork].max
          upto = changes[index + 1]&.first || last
          [from, upto, who, nil] if who && upto > from
        end
      end

      def joined(segments)
        segments.each_with_object([]) do |segment, out|
          previous = out.last
          if previous && previous[1] == segment[0] && previous[2..] == segment[2..]
            previous[1] = segment[1]
          else
            out << segment.dup
          end
        end
      end

      # What the run can show of the progress vector; instruments have no measured address and dungeons no catalogued map yet.
      def progress
        dungeons = PlaceKinds.catalogue.count { |_, entry| entry['kind'] == 'dungeon' }
        { instruments: nil, dungeon_maps: dungeons }
      end

      # The game types one text over several reads; a joined text takes its last piece's frame so no frame shows words read later.
      def merged(dialogues)
        dialogues.each_with_object([]) do |talk, out|
          text = talk[:text].to_s
          place = talk[:place].is_a?(Array) ? Atlas.label(talk[:place]) : talk[:place]
          last = out.last
          if last && last[:place] == place
            before = Dialogues.compact(last[:text])
            now = Dialogues.compact(text)
            joined = if before.include?(now) then last[:text]
                     elsif now.start_with?(before) then text
                     else Dialogues.join(last[:text], text)
                     end
            next last.merge!(text: joined, frame: talk[:frame]) if joined
          end
          out << { frame: talk[:frame], place:, text:, speaker: talk[:speaker] }.compact
        end
      end
    end
  end
end
