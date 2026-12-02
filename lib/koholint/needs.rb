require 'koholint/dialogues'
require 'koholint/items'

module Koholint
  # A person's text naming a catalogued item (no milestone: a tip names the sword) that Link did not hold opens a need.
  module Needs
    STEM_MIN = 5
    TRIES = 2
    QUOTE_MAX = 120

    module_function

    def names
      @names ||= Items.catalogue.values.reject { |item| item['milestone'] }.flat_map do |item|
        [item, *Array(item['forms'])].flat_map { |named| [named['name'], *Array(named['aliases'])].map { |name| [item['id'], Dialogues.words(name), named['name'], (named['name'] unless named.equal?(item))] } }
      end.uniq.freeze
    end

    # Whole words in a row, or a word built on a one-word name of STEM_MIN letters or more (poudre, poudreux).
    def says?(words, name)
      return words.any? { |word| word.start_with?(name[0]) } if name.size == 1 && name[0].length >= STEM_MIN

      !name.empty? && words.each_cons(name.size).include?(name)
    end

    def open(talk_log)
      found = {}
      talk_log.talks.each do |talk|
        next unless talk[:entity] && talk[:text]

        held = Array(Array(talk[:stamp])[1])
        words = Dialogues.words(talk[:text])
        names.each do |id, name, display, form|
          key = [talk[:place], talk[:entity], id]
          next if held.include?(id) || found.key?(key) || !says?(words, name)

          found[key] = { place: talk[:place], entity: talk[:entity], cell: talk[:cell], item: id, form:, name: display, quote: quote(talk[:text], name) }
        end
      end
      found.values.reject { |need| met?(need, talk_log) }
    end

    # The open needs whose item Link holds in the form the text named (forms: each held item id and its form's name, nil for none).
    def held(talk_log, forms) = open(talk_log).select { |need| forms.key?(need[:item]) && forms[need[:item]] == need[:form] }

    def forms(state) = Items.held(state).uniq.to_h { |id| [id, Items.form(id, state)&.fetch('name')] }

    def quote(text, name)
      sentences = text.split(/(?<=[.!?…])\s+/)
      Dialogues.clean(sentences.find { |sentence| says?(Dialogues.words(sentence), name) } || text, QUOTE_MAX)
    end

    def met?(need, talk_log)
      return true if talk_log.gave?(need[:place], need[:item])

      talks = talk_log.talks_with(need[:place], need[:entity])
      talks.each_with_index.any? do |talk, index|
        Array(Array(talk[:stamp])[1]).include?(need[:item]) && !Dialogues.known?(talk[:key], talks.first(index).map { |said| said[:key] })
      end
    end

    # The `need` notables of a run: each need opened, offered in a menu, taken as an objective and closed, rebuilt from them on a resume.
    class Watch
      def self.from_events(events)
        new.tap { |watch| events.each { |event| watch.absorb(event['detail']) if event['type'] == 'notable' && event['kind'] == 'need' && event['detail'].is_a?(Hash) } }
      end

      def initialize
        @open = {}
        @offered = Set.new
      end

      def absorb(detail)
        detail = detail.transform_keys(&:to_sym)
        key = detail.values_at(:place, :person, :item)
        case detail[:event].to_s
        when 'opened' then @open[key] = detail
        when 'closed' then @open.delete(key)
        when 'offered' then @offered << detail[:id]
        end
      end

      def notes(talk_log:, candidates:, started:)
        now = Needs.open(talk_log).to_h { |need| [need.values_at(:place, :entity, :item), need] }
        notes = now.reject { |key, _| @open.key?(key) }.map do |_, need|
          { event: 'opened', place: need[:place], person: need[:entity], cell: need[:cell], item: need[:item], name: need[:name], form: need[:form], quote: need[:quote] }
        end
        notes += @open.reject { |key, _| now.key?(key) }.map do |key, opened|
          { event: 'closed', **opened.slice(:place, :person, :item, :name, :form), outcome: talk_log.gave?(key[0], key[2]) ? 'given' : 'new_text' }
        end
        notes += candidates.select { |candidate| candidate[:need] && !@offered.include?(candidate[:id]) }.map { |candidate| { event: 'offered', id: candidate[:id], **fields(candidate[:target]) } }
        notes << { event: 'taken', id: started[:candidate], objective: started[:id], autopilot: started[:autopilot] || false, **fields(started[:target]) } if started && started[:candidate].to_s.start_with?('need-')
        notes.each { |note| absorb(note) }
        notes.map { |detail| { kind: 'need', detail: } }
      end

      private

      def fields(target) = { place: target[:place], person: target[:type], item: target[:item], name: target[:name] }
    end
  end
end
