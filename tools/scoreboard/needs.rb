require 'json'
require 'koholint/atlas'
require 'koholint/needs'
require 'koholint/talk_log'
require 'koholint/trace'

module Scoreboard
  # Each need of a run rebuilt from its trace with the play code (Koholint::Needs), so it reads every old trace. No model.
  module Needs
    ID = /need-(\d+)-(\d+)-t(\d+)-i(\d+)/
    TERMINAL = %w[achieved abandoned failed].freeze

    module_function

    def run(dir)
      events = Koholint::Trace.read(File.join(dir, 'trace.jsonl'))
      needs = opened_and_closed(events)
      events.each do |event|
        case event['type']
        when 'decision'
          JSON.generate(event['options']).scan(ID).uniq.each { |id| needs[key(id)]&.then { |need| need[:offered] ||= event['frame'] } }
        when 'objective'
          need = event['candidate'].to_s.match(ID)&.then { |id| needs[key(id.captures)] } if event['status'] == 'started'
          need[:taken] << { frame: event['frame'], objective: event['id'], autopilot: event['autopilot'] == true } if need
          needs.each_value { |each| each[:taken].each { |take| take[:outcome] ||= event['status'] if take[:objective] == event['id'] && TERMINAL.include?(event['status']) } }
        end
      end
      needs.values.map { |need| { run: File.basename(dir), **need, outcome: need[:outcome] == 'open' && need[:taken].size >= Koholint::Needs::TRIES ? 'tries' : need[:outcome] } }
    end

    # Replays the talk log after each run of texts and each give: a need opens when Needs.open first lists it and closes when it leaves.
    def opened_and_closed(events)
      needs = {}
      before = {}
      events.each_with_index do |event, index|
        next unless (event['type'] == 'dialogue' && events[index + 1]&.dig('type') != 'dialogue') || (event['type'] == 'action' && event['skill'] == 'use_item')

        log = Koholint::TalkLog.from_events(events.first(index + 1))
        now = Koholint::Needs.open(log).to_h { |need| [need.values_at(:place, :entity, :item), need] }
        now.each do |at, need|
          needs[at] ||= { place: need[:place], label: Koholint::Atlas.label(need[:place]), person: need[:entity], item: need[:item], name: need[:name], form: need[:form],
                          quote: need[:quote], opened: event['frame'], offered: nil, taken: [], closed: nil, outcome: 'open' }
        end
        (before.keys - now.keys).each { |at| needs[at].merge!(closed: event['frame'], outcome: log.gave?(at[0], at[2]) ? 'given' : 'new_text') }
        before = now
      end
      needs
    end

    def key(id) = [[id[0].to_i, id[1].to_i], id[2].to_i, id[3].to_i]

    def table(rows)
      return 'no need opened' if rows.empty?

      rows.map do |row|
        taken = row[:taken].map { |take| "#{take[:frame]} #{take[:objective]}#{' autopilot' if take[:autopilot]} #{take[:outcome] || 'open'}" }.join(', ')
        "#{row[:run]} #{row[:label]} person #{row[:person]} #{row[:name]} (item #{row[:item]}, form #{row[:form] || 'none'}): opened #{row[:opened]}, " \
          "offered #{row[:offered] || '-'}, taken #{taken.empty? ? '-' : taken}, #{row[:outcome]}#{" #{row[:closed]}" if row[:closed]} « #{row[:quote]} »"
      end.join("\n")
    end
  end
end
