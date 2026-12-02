require 'koholint/dialogues'
require 'koholint/items'

module Koholint
  # A person's text naming an item Link did not hold when it was read opens a need: who, where, the quote and the item. The names are
  # the item catalogue's (data/items.json). A need is met once that person gave a new text, or took an item, while Link held it.
  module Needs
    STEM_MIN = 5
    TRIES = 2
    QUOTE_MAX = 120

    module_function

    def names
      @names ||= Items.catalogue.values.flat_map do |item|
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
  end
end
