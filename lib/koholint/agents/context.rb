require 'json'
require 'koholint/game_state'
require 'koholint/entities'
require 'koholint/geometry'
require 'koholint/items'
require 'koholint/leads'
require 'koholint/objectives'
require 'koholint/perception'
require 'koholint/vision/grid'

module Koholint
  module Agents
    module Context
      LEGEND = 'Legend: . passable, # blocked, ? unknown, ! stale or doubtful, ~ one-way, o static object, @ Link'.freeze
      RESULT_LIMIT = 6
      MANUAL_LIMIT = 3000
      KEEP_RESULTS = 3
      KEEP_FINISHED = 5
      KEEP_REFUSALS = 3
      TRIGGER_AT = 2
      THINGS_LIMIT = 12
      HIGH_LEADS = 8
      NORMAL_LEADS = 5
      TIP_LEADS = 4
      EVIDENCE_SHOWN = 3
      QUOTE_LIMIT = 80
      # The bench's sheets held 11 to 14 places in 2.0-2.7 KB; a late run knows 40 or more, about 8-10 KB more on every call.
      ISLAND_PLACES = 12

      def self.build(state:, grid:, objective:, history:, attempts:, manual:, last_results:, max_chars: 9000, ledger: nil, refusals: [], plan: nil, triggers: nil, talk_log: nil, locked: nil, locked_frames: nil, goal: nil, leads: [], stamp: nil, entities: [], signs: [],
                     place_name: nil, candidates: nil, resolve: nil, hp_lost: 0, died: false, alerts: [], route: nil, learned: nil, island: [])
        link = state.cell
        place = state.place
        results = last_results.last(RESULT_LIMIT).map { |r| r.transform_keys(&:to_sym) }
        fixed = [header(state, link, triggers, place, locked, locked_frames, place_name, hp_lost, died, alerts), grid_block(grid, link, ledger, place), neighbours(grid, link, results, ledger, place),
                 *things_block(grid, talk_log, place, stamp, entities, signs), objective_block(objective, attempts, plan, goal, route), *leads_block(leads, place, resolve),
                 *candidates_block(candidates), *learned_block(learned), *island]
        finished = history.map { |h| "- #{h[:id]} #{h[:outcome]}#{h[:reason] ? " (#{h[:reason] == 'stall' ? "stall: #{Objectives.stall_cause(h)}" : h[:reason]})" : ''}: #{h[:title]}#{' (picked by the harness)' if h[:autopilot]}" }
        refused = refusals.last(KEEP_REFUSALS).map { |r| "- #{r[:title]} #{r[:predicate].to_json}: #{r[:reason]}" }
        lines = results.map { |r| "- #{result_line(r)}" }
        notes = trim_manual(manual.to_s)
        loop do
          text = render(fixed, finished, refused, lines, notes)
          return text if text.size <= max_chars

          if !notes.empty? then notes = trim_lines(notes, text.size - max_chars)
          elsif finished.size > KEEP_FINISHED then finished.shift
          elsif lines.size > KEEP_RESULTS then lines.shift
          else return text
          end
        end
      end

      def self.trim_manual(notes) = notes.size <= MANUAL_LIMIT ? notes : trim_lines(notes, notes.size - MANUAL_LIMIT)
      private_class_method :trim_manual

      def self.trim_lines(notes, excess)
        keep = notes[0, [notes.size - excess, 0].max]
        cut = keep.rindex("\n")
        cut ? keep[0, cut] : ''
      end
      private_class_method :trim_lines

      def self.render(fixed, finished, refused, lines, notes)
        sections = fixed.dup
        sections << "Finished objectives:\n#{finished.join("\n")}" if finished.any?
        sections << "Refused objectives:\n#{refused.join("\n")}" if refused.any?
        sections << "Last skill results:\n#{lines.join("\n")}" if lines.any?
        sections << "Game manual:\n#{notes}" unless notes.empty?
        sections.join("\n\n")
      end
      private_class_method :render

      def self.header(state, link, triggers = nil, place = nil, locked = nil, locked_frames = nil, place_name = nil, hp_lost = 0, died = false, alerts = [])
        where = link ? "row #{link[0]}, col #{link[1]}" : 'outside the grid (doorway or screen edge)'
        phase = state.phase(booted: true)
        named = place_name ? ", named by you: #{place_name}" : ', not named yet (you may name it in place_name)'
        lines = ["Phase: #{phase}", "Place: room #{state.room_id}, map #{state.map_id}#{named}",
                 "Link: #{where} (pixel x=#{state.x}, y=#{state.y}), facing #{state.direction}"]
        lines.concat(screen_lines(state, phase))
        lines << "Link has been locked for #{locked_frames} frames (cause unknown)" if locked_frames
        if link
          dx, dy = Geometry.offset(state.x, state.y, link)
          lines << "Link offset from cell centre (positive = right of / below the centre): dx=#{dx}, dy=#{dy}"
        end
        lost = ", #{hearts(hp_lost)} lost since your last decision" if hp_lost.positive?
        lines << "Health: #{hearts(state.health)} of #{hearts(state.max_hp)} hearts#{lost}#{' (Link died; the harness chose continue)' if died}"
        lines.concat(alerts)
        lines << items_line(state)
        known = link && triggers ? triggers.forbidden(place, link) : []
        known.each do |input|
          times = triggers.input_count(place, link, input)
          lines << "Pressing #{input} while Link was on this cell opened a dialogue by itself #{times} #{times == 1 ? 'time' : 'times'} (the game triggers it; other inputs did not; " \
                   'goto and talk_to routes avoid it, an explicit walk, step or press is not filtered).'
        end
        opened = link && triggers && known.empty? ? triggers.count(place, link) : 0
        lines << "A dialogue opened by itself #{opened} times while Link was on this cell (the game triggers it; repeating the same action here does not change that)." if opened >= TRIGGER_AT
        lines << "Link has not moved in the last #{locked} attempts in different directions and no dialogue is open: movement may be locked by an animation or an event; waiting a few seconds is usually enough before trying again." if locked
        lines.join("\n")
      end
      private_class_method :header

      def self.screen_lines(state, phase)
        mode = state.mode
        if phase == :unknown
          return ["An uncatalogued screen is open (game mode #{state.game_mode}, submode #{state.game_submode}); only press and wait work here."]
        end
        return [] unless mode && %i[menu map save game_over cutscene].include?(phase)

        lines = ["Screen: #{mode.name} (#{mode.kind})"]
        lines << "To leave: #{mode.exit['text']}" if mode.exit
        lines << "Inputs: #{mode.inputs.map { |input, effect| "#{input} #{effect}" }.join('; ')}" unless mode.inputs.empty?
        cursor = mode.cursor
        lines << "Cursor: #{cursor['field'].tr('_', ' ')} #{state[cursor['field'].to_sym]} of 0..#{cursor['count'] - 1}" if cursor
        lines << "Options (choose_option): #{mode.choices.map { |index, text| "#{index} #{text}" }.join(', ')}" if mode.options
        lines
      end
      private_class_method :screen_lines

      def self.items_line(state)
        slots = Items.slots(state).each_with_index.reject { |id, _| id.to_i.zero? }.map { |id, slot| "#{slot} #{Items.label(id, state)}" }
        "Items (a ? marks a name not yet measured): A #{Items.label(state.item_a, state)}, B #{Items.label(state.item_b, state)}; " \
          "inventory slots: #{slots.empty? ? 'all empty' : slots.join(', ')}#{"; rupees: #{state.rupees}#{' (the hundreds digit is not measured yet)' if state.rupees >= 100}" if state.rupees}"
      end
      private_class_method :items_line

      SIGN_STATUS = { read: 'read', tried: 'tried, no text yet', never: 'never read' }.freeze

      def self.things_block(grid, talk_log, place, stamp = nil, entities = [], signs = [])
        return [] unless talk_log

        lines = talk_log.lines(grid, place, limit: THINGS_LIMIT, stamp:, entities:)
        lines += signs.select { |sign| sign[:kind].to_s == 'sign' }.sort_by { |sign| sign[:cell] }.map do |sign|
          "- at (#{sign[:cell][0]},#{sign[:cell][1]}): sign: #{SIGN_STATUS.fetch(talk_log.sign_status(place:, cell: sign[:cell]))}"
        end
        lines += signs.select { |chest| chest[:kind].to_s == 'chest' }.sort_by { |chest| chest[:cell] }.map do |chest|
          row, col = chest[:cell]
          next "- at (#{row},#{col}): chest: open" if chest[:open]
          next "- at (#{row},#{col}): chest: closed, on the bottom row: the cell below it, from where it opens, is not on this screen" if row == Geometry::ROWS - 1

          "- at (#{row},#{col}): chest: closed, opens when Link walks up into it from (#{row + 1},#{col}) and presses A#{', no known route to that cell' unless chest[:reachable]}"
        end
        lines += signs.select { |stone| stone[:push] }.sort_by { |stone| stone[:cell] }.map do |stone|
          "- at (#{stone[:cell][0]},#{stone[:cell][1]}): stone: slides one cell when Link holds a direction into it for about #{stone[:push]} frames and the cell beyond is floor; walk, goto and explore keep pressing that long"
        end
        lines += signs.select { |door| door[:kind].to_s == 'door' }.sort_by { |door| door[:cell] }.map do |door|
          "- at (#{door[:cell][0]},#{door[:cell][1]}): door: walk up into it from (#{door[:cell][0] + 1},#{door[:cell][1]}) to enter"
        end
        people = talk_log.people(place, entities)
        lines.unshift("People on screen: #{people.join(', ')}") if people.any?
        block = lines.empty? ? [] : ["Things on screen you can interact with:\n#{lines.join("\n")}"]
        creatures = creatures_line(entities)
        creatures ? block + [creatures] : block
      end
      private_class_method :things_block

      def self.creatures_line(entities)
        shown = entities.select { |entity| entity[:cell] && (Entities.creature?(entity) || entity[:hurt]) }.sort_by { |entity| [entity[:cell], entity[:slot].to_i] }
        return if shown.empty?

        listed = shown.map do |entity|
          what = if entity[:hurt] then "hurt Link for #{entity[:hurt]}"
                 elsif entity[:kind].to_s == 'creature' then 'gives no dialogue'
                 else 'not identified'
                 end
          "type #{entity[:type]} at (#{entity[:cell][0]},#{entity[:cell][1]}) (#{what})"
        end
        "Creatures on screen, not people (for information, not talk targets): #{listed.join(', ')}"
      end
      private_class_method :creatures_line

      def self.hearts(hp) = (hp.to_f / Perception::HP_PER_HEART).to_s.delete_suffix('.0')
      private_class_method :hearts

      def self.cells(count) = "#{count} #{count == 1 ? 'cell' : 'cells'}"
      private_class_method :cells

      def self.grid_block(grid, link, ledger, place)
        doubt = doubtful_cells(grid, ledger, place, link)
        rows = (0...Vision::Grid::ROWS).map do |row|
          cells = (0...Vision::Grid::COLS).map { |col| [row, col] == link ? '@' : symbol(grid, row, col, doubt) }
          format(' %d  %s', row, cells.join(' '))
        end
        ["Grid (rows 0-7 top to bottom, cols 0-9 left to right):", "    #{(0...Vision::Grid::COLS).to_a.join(' ')}", *rows,
         LEGEND, 'Unknown cells are not walls.'].join("\n")
      end
      private_class_method :grid_block

      def self.beliefs_of(grid, row, col) = Geometry::DIRECTIONS.map { |d| grid.passable(row, col, d) }

      def self.symbol(grid, row, col, doubt = [])
        return 'o' if grid.static_sprite(row, col)
        return '!' if doubt.include?([row, col])

        found = beliefs_of(grid, row, col).uniq
        if found.include?(:yes) && found.include?(:no) then '~'
        elsif found.include?(:stale) then '!'
        elsif found.include?(:yes) then '.'
        elsif found.include?(:no) then '#'
        else '?'
        end
      end
      private_class_method :symbol

      def self.doubtful_cells(grid, ledger, place, link)
        return [] unless ledger && link

        Geometry::DIRECTIONS.filter_map do |d|
          cell = Geometry.step(link, d)
          next unless cell

          cell if ledger.doubtful?(place, link, d) && grid.passable(*cell, d) == :yes
        end
      end
      private_class_method :doubtful_cells

      def self.neighbours(grid, link, results, ledger, place)
        return "Neighbours of Link:\n- Link is outside the 8x10 grid (doorway or screen edge): no neighbour cells" unless link

        rows = Geometry::DIRECTIONS.map do |direction|
          cell = Geometry.step(link, direction)
          next "- #{direction}: edge of the screen" unless cell

          row, col = cell
          shown = symbol(grid, row, col, doubtful_cells(grid, ledger, place, link))
          times = ledger ? ledger.count(place, link, direction) : 0
          blocked = times.positive? ? ", blocked #{times} #{times == 1 ? 'time' : 'times'}" : ''
          "- #{direction}: cell (#{row},#{col}) '#{shown}', belief #{grid.passable(row, col, direction)}, " \
            "last walk: #{last_walk(results, direction)}#{blocked}"
        end
        "Neighbours of Link:\n#{rows.join("\n")}"
      end
      private_class_method :neighbours

      def self.last_walk(results, direction)
        found = results.reverse.find { |r| walked?(r, direction) || blocked_going?(r, direction) }
        return 'none' unless found
        return 'blocked' unless walked?(found, direction)

        "#{found[:stopped_by]} after #{cells(found[:moved_cells])}"
      end
      private_class_method :last_walk

      def self.walked?(r, direction) = r[:skill].to_s == 'walk' && r[:params].to_h.transform_keys(&:to_sym)[:direction].to_s == direction.to_s
      private_class_method :walked?

      def self.blocked_going?(r, direction) = blocked_at(r)&.dig(:direction).to_s == direction.to_s
      private_class_method :blocked_going?

      def self.blocked_at(r) = r[:blocked_at].is_a?(Hash) ? r[:blocked_at].transform_keys(&:to_sym) : nil
      private_class_method :blocked_at

      def self.candidates_block(candidates)
        return [] if candidates.nil?
        return ['Candidate objectives: none listed; give title and predicate.'] if candidates.empty?

        ["Candidate objectives (give one id in candidate; the harness then follows it by itself):\n#{candidates.join("\n")}"]
      end
      private_class_method :candidates_block

      # The whole-island sheet (ExploreLog#sheet, nearest first), capped at ISLAND_PLACES places, each side a candidate id; texts: the texts read in each place, held: the item names Link holds now.
      def self.island_block(sheet, held:, texts: {})
        return [] if sheet.empty?

        named = ->(context) { context && Array(context['held']).map { |id| Items.name(id) }.join(', ').then { |names| names.empty? ? 'nothing' : names } }
        now = held.empty? ? 'nothing' : held.join(', ')
        lines = sheet.first(ISLAND_PLACES).flat_map do |entry|
          where = entry[:place].join('-')
          sides = entry[:sides].map { |side, cells| "- side-#{where}-#{side}: place #{where}, #{side} side never crossed (#{cells(cells)} open on its edge)" }
          given = entry[:given].map do |way|
            then_ = way[:context] && named.(way[:context]) != now ? " (held then: #{named.(way[:context])})" : ''
            case way[:kind]
            when :no_path then "no path from the #{way[:came]} landing to the #{way[:via].is_a?(Array) ? "door above (#{way[:via].join(',')})" : "#{way[:via]} side"}"
            when :pocket then "the #{way[:side]} landing led nowhere#{then_}"
            when :push then "a push #{way[:direction]} at (#{way[:cell].join(',')}) did not move#{then_}"
            else "walking #{way[:direction]} from (#{way[:cell].join(',')}) only opened a text#{then_}"
            end
          end
          read = Array(texts[entry[:place]]).last(2).map { |text| "\"#{text.tr("\n", ' ')[0, QUOTE_LIMIT]}\"" }
          given << "texts read there: #{read.join(' ')}" if given.any? && read.any?
          given.empty? ? sides : [*sides, "  place #{where} given up: #{given.join('; ')}"]
        end
        ["Whole island (no route reaches untried work; the #{ISLAND_PLACES} nearest places Link saw with a side never crossed or a way given up, whatever the routes say). " \
         "Give a side id in candidate: the harness routes Link to that place over the ways he crossed, ways given up included, and explores that side; " \
         "if no crossing he made leads there, it explores from here until the objective's stall clock ends it. Something you hold or read may open a way you gave up. " \
         "Held now: #{now}.\n#{lines.join("\n")}"]
      end

      def self.learned_block(learned)
        return [] if learned.nil? || learned.empty?

        ["Learned skills (compositions of the skills above, validated by experiment; listed only while their object is on screen):\n#{learned.join("\n")}"]
      end
      private_class_method :learned_block

      def self.leads_block(leads, place, resolve = nil)
        newest = leads.reverse.each_with_index.sort_by { |lead, i| [%w[tested refuted].include?(lead[:status].to_s) ? 1 : 0, i] }.map(&:first)
        high = newest.select { |lead| lead[:importance] == 'high' }.first(HIGH_LEADS)
        normal = newest.select { |lead| lead[:importance] == 'normal' && lead[:place] == place }.first(NORMAL_LEADS)
        tips = newest.select { |lead| lead[:importance] == 'tip' }.first(TIP_LEADS)
        lines = (high + normal + tips).map do |lead|
          quote = lead[:quote].size > QUOTE_LIMIT ? "#{lead[:quote][0, QUOTE_LIMIT - 3]}..." : lead[:quote]
          found = lead[:where] && resolve&.call(lead)
          where = if lead[:withheld] then found ? " (place #{found.join('-')})" : ''
                  elsif lead[:where] then " (where: #{lead[:where]}#{", place #{found.join('-')}" if found})"
                  else ''
                  end
          tries = Array(lead[:evidence]).last(EVIDENCE_SHOWN).map do |try|
            "#{try[:objective]} \"#{try[:title]}\" #{try[:outcome]}#{" in #{try[:place].join('-')}" if try[:place]} at frame #{try[:frame]}"
          end
          status = tries.empty? ? '' : " #{lead[:status]}: #{tries.join('; ')}"
          text = lead[:withheld] ? "\"#{quote}\"#{where}" : "#{lead[:claim]}#{where} — \"#{quote}\""
          "- [#{lead[:id]} #{lead[:importance]}#{status}] #{text}"
        end
        return [] if lines.empty?

        ["Leads from texts you read (all high ones, normal ones of this place, the newest how-to-play tips). A lead is open until an objective follows it (give its id in because): " \
         "tested once one was achieved, refuted after #{Leads::REFUTE_AT} that failed (not for a loop, a stall or an unreachable target), with the last of those objectives as evidence. Prefer open leads; do not chase a tested or refuted one again " \
         "without a new reason.\n#{lines.join("\n")}"]
      end
      private_class_method :leads_block

      def self.objective_block(objective, attempts, plan = nil, goal = nil, route = nil)
        lines = [goal ? "Goal (yours, long-term): #{goal}" : 'Goal: none set yet — set one in goal when you have a reason (a lead, an observation).']
        lines += objective ? ["Current objective: #{objective[:title]}#{" (candidate #{objective[:candidate]})" if objective[:candidate]}", "Predicate: #{objective[:predicate].to_json}"] : ['Current objective: none']
        try = objective&.dig(:target, :try) && objective[:target]
        if try&.dig(:item)
          lines << "To end it: at that place, talk to the person of type #{try[:type]} (talk_to its cell) while holding the #{try[:name]}; the harness then uses it facing them. Reaching the place alone does not end it."
        elsif try
          lines << "To end it: at that place, talk to the thing of type #{try[:type]} (talk_to its cell); if the talk draws no answer, the harness touches it. Reaching the place alone does not end it."
        end
        lines << route if objective && route
        lines << "Your plan from your last call (written by you; follow it unless the situation changed): #{plan}" if plan
        return lines.join("\n") unless objective

        lines << "Attempts on this objective:\n#{attempts.map { |a| "- #{a}" }.join("\n")}" if attempts.any?
        lines.join("\n")
      end
      private_class_method :objective_block

      def self.explore_note(r)
        r = r.transform_keys(&:to_sym)
        target = r[:target].is_a?(Hash) ? r[:target].transform_keys(&:to_sym) : nil
        cells = ->(list) { Array(list).map { |c| c.transform_keys(&:to_sym) }.map { |c| "(#{c[:row]},#{c[:col]})#{c[:direction] ? " #{c[:direction]}" : ''}" }.join(', ') }
        note = ", cells walked #{r[:cells_walked]}, place_changed #{r[:place_changed]}"
        note += ", last target #{target[:kind]} (#{target[:row]},#{target[:col]}) #{target[:direction]}" if target
        note += ", untried objects nearby #{cells.call(r[:untried_objects])}" if Array(r[:untried_objects]).any?
        note += ", exits already tried #{Array(r[:tried_exits]).empty? ? 'none' : cells.call(r[:tried_exits])}" if r.key?(:tried_exits)
        note
      end

      def self.result_line(r)
        cause = r[:cause] ? " (cause: #{r[:cause]})" : ''
        line = "#{'(autopilot) ' if r[:autopilot]}#{r[:skill]} #{r[:params].to_json}: stopped_by #{r[:stopped_by]}#{cause}, #{r[:frames]} frames, " \
               "moved #{r[:moved_px] ? "#{r[:moved_px]} px" : cells(r[:moved_cells])}, " \
               "room_changed #{r[:room_changed]}, hp_delta #{r[:hp_delta]}, dialogue open before #{r[:dialog_before]}, after #{r[:dialog_after]}"
        line += ", path #{r[:path_length]}, steps #{r[:steps_done]}, aligned #{r[:aligned]}" if %w[goto talk_to].include?(r[:skill].to_s)
        if r[:skill].to_s == 'talk_to'
          standing = r[:standing_cell]
          line += ", talked #{r[:talked]}"
          line += ", standing cell (#{standing[:row]},#{standing[:col]})" if standing
          line += ", facing #{r[:facing]}" if r[:facing]
        end
        line += explore_note(r) if r[:skill].to_s == 'explore'
        block = blocked_at(r)
        block ? "#{line}, blocked at (#{block[:row]},#{block[:col]}) #{block[:direction]}" : line
      end
      private_class_method :result_line
    end
  end
end
