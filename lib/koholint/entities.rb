require 'json'
require 'koholint/addresses'
require 'koholint/geometry'
require 'koholint/navigation/threat'

module Koholint
  module Entities
    class Invalid < Error; end

    SLOTS = 16
    KINDS = %w[npc enemy object creature unknown].freeze
    NOT_PEOPLE = %w[creature unknown].freeze
    OBJECT_KINDS = %w[sign object door chest stone hole crumbling].freeze
    FACES = Geometry::DIRECTIONS.map(&:to_s).freeze
    DEFAULT_PATH = File.expand_path('../../data/entities.json', __dir__)
    ADDRESSES = Addresses.load.slice(:entity_x, :entity_y, :entity_status, :entity_state, :entity_type, :entity_health, :room_objects).freeze
    ROOM_ROW_STRIDE = 16

    module_function

    def read(reader, kinds: catalogue)
      (0...SLOTS).filter_map do |slot|
        at = ->(name) { reader.read(ADDRESSES.fetch(name) + slot) }
        status = at.(:entity_status)
        next if status.zero?

        x = at.(:entity_x)
        y = at.(:entity_y)
        type = at.(:entity_type)
        known = kinds[type]
        { slot:, type:, x:, y:, status:, state: at.(:entity_state), health: at.(:entity_health), cell: Geometry.cell_for(x, y), kind: known ? known[:kind] : :unknown,
          verified: known ? known[:verified] : false, moves: known&.dig(:moves), **(known || {}).slice(:contact, :sword_hits, :sword_verified, :heals, :hurts, :push, :pickup) }
      end
    end

    def room_objects(reader)
      Array.new(Geometry::ROWS) { |row| Array.new(Geometry::COLS) { |col| reader.read(ADDRESSES.fetch(:room_objects) + (row * ROOM_ROW_STRIDE) + col) } }
    end

    def objects(reader, kinds: object_catalogue)
      Geometry::ROWS.times.flat_map do |row|
        Geometry::COLS.times.filter_map do |col|
          object = reader.read(ADDRESSES.fetch(:room_objects) + (row * ROOM_ROW_STRIDE) + col)
          known = kinds[object] or next
          { object:, cell: [row, col], kind: known[:kind], verified: known[:verified], faces: known[:faces], open: known[:open], push: known[:push] }.compact
        end
      end
    end

    def object_catalogue(path = DEFAULT_PATH)
      @object_catalogue ||= {}
      @object_catalogue[path] ||= JSON.parse(File.read(path)).select { |entry| entry.key?('object') }.to_h do |entry|
        validate!(entry)
        [Integer(entry.fetch('object')), { kind: entry.fetch('kind').to_sym, verified: entry['confidence'] == 'verified', faces: entry['faces']&.map(&:to_sym), open: (true if entry['open']),
                                             push: entry.dig('push', 'value'), give_way: entry.dig('give_way', 'value') }.compact]
      end.freeze
    end

    def catalogue(path = DEFAULT_PATH)
      @catalogue ||= {}
      @catalogue[path] ||= load(path).freeze
    end

    def load(path = DEFAULT_PATH)
      JSON.parse(File.read(path)).reject { |entry| entry.key?('object') }.to_h do |entry|
        validate!(entry)
        [Integer(entry.fetch('type')), { kind: entry.fetch('kind').to_sym, verified: entry['confidence'] == 'verified', moves: entry['moves'], contact: entry['contact_px'],
                                         sword_hits: entry.dig('sword_hits', 'value'), sword_verified: (entry['sword_hits']['confidence'] == 'verified' if entry.key?('sword_hits')),
                                         heals: (entry.dig('heals', 'value') if entry.dig('heals', 'confidence') == 'verified'), hurts: entry.dig('hurts', 'value'),
                                         push: (entry.dig('push', 'value') if entry.dig('push', 'confidence') == 'verified'),
                                         pickup: (entry.dig('pickup', 'value') if entry.dig('pickup', 'confidence') == 'verified') }.compact]
      end
    end

    def validate!(entry)
      id = entry.key?('object') ? 'object' : 'type'
      [id, *%w[kind source confidence verified_count]].each do |key|
        raise Invalid, "entity #{entry[id].inspect}: missing #{key}" unless entry.key?(key)
      end
      raise Invalid, "entity #{entry[id]}: unknown kind #{entry['kind']}" unless (id == 'object' ? OBJECT_KINDS : KINDS).include?(entry['kind'])
      raise Invalid, "entity #{entry[id]}: unknown faces #{entry['faces']}" unless (Array(entry['faces']) - FACES).empty?
      raise Invalid, "entity #{entry[id]}: unknown confidence #{entry['confidence']}" unless Addresses::CONFIDENCES.include?(entry['confidence'])
      raise Invalid, "entity #{entry['type']}: verified needs verified_count >= 2" if entry['confidence'] == 'verified' && entry['verified_count'] < 2

      validate_fact!(entry['sword_hits'], "entity #{entry['type']} sword_hits") if entry.key?('sword_hits')
      validate_fact!(entry['push'], "#{id} #{entry[id]} push") if entry.key?('push')
      validate_fact!(entry['give_way'], "object #{entry['object']} give_way") if entry.key?('give_way')
      validate_fact!(entry['heals'], "entity #{entry['type']} heals") if entry.key?('heals')
      validate_fact!(entry['hurts'], "entity #{entry['type']} hurts") if entry.key?('hurts')
      validate_fact!(entry['pickup'], "entity #{entry['type']} pickup") if entry.key?('pickup')
    end

    def validate_fact!(fact, label)
      %w[value confidence verified_count source].each { |key| raise Invalid, "#{label}: missing #{key}" unless fact.is_a?(Hash) && fact.key?(key) }
      raise Invalid, "#{label}: unknown confidence #{fact['confidence']}" unless Addresses::CONFIDENCES.include?(fact['confidence'])
      raise Invalid, "#{label}: verified needs verified_count >= 2" if fact['confidence'] == 'verified' && fact['verified_count'] < 2
    end

    # Link's centre may sit anywhere in a cell (half a cell) and a walker drifts a few pixels before the next plan.
    DANGER_MARGIN = 4

    def danger_cells(entities) = Navigation::Threat.zone(Navigation::Threat.of(entities), margin: DANGER_MARGIN)

    def creature?(entity) = NOT_PEOPLE.include?(entity[:kind].to_s)

    # An enemy or a creature catalogued as moving: a sprite of it parked on a cell is there for a while, never part of the room.
    def live?(entity) = (entity[:kind].to_s == 'enemy' || creature?(entity)) && entity[:moves] == true

    SPRITE_DX = 8
    SPRITE_DY = 16

    def sprite_of?(sprite, entity) = (sprite[:x] - entity[:x]).between?(-SPRITE_DX, SPRITE_DX) && (sprite[:y] - entity[:y]).between?(-SPRITE_DY, SPRITE_DY)

    def near(entities, cell, within: 1)
      entities.select { |entity| entity[:cell] && (entity[:cell][0] - cell[0]).abs <= within && (entity[:cell][1] - cell[1]).abs <= within }
              .min_by { |entity| [(entity[:cell][0] - cell[0]).abs + (entity[:cell][1] - cell[1]).abs, entity[:slot]] }
    end
  end
end
