require_relative 'test_helper'
require 'tmpdir'
require 'koholint/entities'
require 'koholint/talk_log'
require 'koholint/vision/beliefs'
require 'koholint/vision/capabilities'
require 'koholint/vision/grid'
require 'koholint/vision/grid_builder'
require 'koholint/vision/screen_vision'
require 'support/emulator_cache'

class EntitiesTest < Minitest::Test
  STARTING_HOUSE_RUN = File.expand_path('../runs/20261020-085011-8330', __dir__)

  class FakeReader
    def initialize = @memory = Hash.new(0)
    def read(addr) = @memory[addr]
    def write(addr, value) = @memory[addr] = value
  end

  def put(reader, slot, x:, y:, type:, status: 5, state: 0)
    { 0xC200 => x, 0xC210 => y, 0xC280 => status, 0xC290 => state, 0xC3A0 => type }.each { |base, value| reader.write(base + slot, value) }
  end

  def test_reads_active_slots_with_their_cell_and_measured_kind
    reader = FakeReader.new
    put(reader, 0, x: 80, y: 56, type: 62, state: 3)
    put(reader, 1, x: 120, y: 80, type: 63, status: 0)
    put(reader, 4, x: 250, y: 20, type: 200)
    found = Koholint::Entities.read(reader, kinds: { 62 => { kind: :npc, verified: true, moves: false } })
    assert_equal [{ slot: 0, type: 62, x: 80, y: 56, status: 5, state: 3, health: 0, cell: [3, 5], kind: :npc, verified: true, moves: false },
                  { slot: 4, type: 200, x: 250, y: 20, status: 5, state: 0, health: 0, cell: nil, kind: :unknown, verified: false, moves: nil }], found
  end

  def test_a_read_slot_carries_the_catalogued_heal
    reader = FakeReader.new
    put(reader, 2, x: 40, y: 48, type: 45)
    assert_equal 8, Koholint::Entities.read(reader).first[:heals]
  end

  def test_the_catalogue_validates_kinds_and_provenance
    assert_equal({ kind: :npc, verified: true, moves: false }, Koholint::Entities.catalogue.fetch(63))
    assert_equal({ kind: :npc, verified: false, moves: false }, Koholint::Entities.catalogue.fetch(117))
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'entities.json')
      bad = [{ 'type' => 1, 'kind' => 'npc', 'source' => 's', 'confidence' => 'verified', 'verified_count' => 1 }, { 'type' => 1, 'kind' => 'friend', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1 },
             { 'type' => 1, 'kind' => 'npc', 'confidence' => 'hypothesis', 'verified_count' => 1 }]
      bad.each do |entry|
        File.write(path, JSON.generate([entry]))
        assert_raises(Koholint::Entities::Invalid) { Koholint::Entities.load(path) }
      end
    end
  end

  def test_only_a_verified_push_reaches_a_type_and_its_read_slots
    assert_equal 100, Koholint::Entities.catalogue[197][:push]
    reader = FakeReader.new
    put(reader, 0, x: 56, y: 48, type: 197)
    assert_equal 100, Koholint::Entities.read(reader).first[:push]
    path = File.join(Dir.mktmpdir, 'entities.json')
    push = { 'value' => 100, 'confidence' => 'hypothesis', 'verified_count' => 1, 'source' => 's' }
    File.write(path, JSON.generate([{ 'type' => 7, 'kind' => 'enemy', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1, 'push' => push }]))
    assert_nil Koholint::Entities.load(path)[7][:push]
  end

  def test_only_a_verified_heal_reaches_the_catalogue
    assert_equal 8, Koholint::Entities.catalogue[45][:heals]
    path = File.join(Dir.mktmpdir, 'entities.json')
    heals = { 'value' => 8, 'confidence' => 'hypothesis', 'verified_count' => 1, 'source' => 's' }
    File.write(path, JSON.generate([{ 'type' => 7, 'kind' => 'creature', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1, 'heals' => heals }]))
    assert_nil Koholint::Entities.load(path)[7][:heals]
  end

  def test_a_heals_fact_needs_its_provenance
    assert_equal 8, JSON.parse(File.read(Koholint::Entities::DEFAULT_PATH)).find { |entry| entry['type'] == 45 }.dig('heals', 'value')
    entry = { 'type' => 45, 'kind' => 'creature', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1 }
    Koholint::Entities.validate!(entry.merge('heals' => { 'value' => 8, 'confidence' => 'hypothesis', 'verified_count' => 1, 'source' => 's' }))
    assert_raises(Koholint::Entities::Invalid) { Koholint::Entities.validate!(entry.merge('heals' => { 'value' => 8, 'confidence' => 'verified', 'verified_count' => 1, 'source' => 's' })) }
    assert_raises(Koholint::Entities::Invalid) { Koholint::Entities.validate!(entry.merge('heals' => { 'value' => 8, 'confidence' => 'hypothesis', 'verified_count' => 1 })) }
  end

  def test_room_objects_of_a_catalogued_id_are_read_by_cell
    reader = FakeReader.new
    reader.write(0xD711 + (2 * 16) + 3, 99)
    reader.write(0xD711 + (7 * 16) + 9, 98)
    reader.write(0xD711 + 10, 99)
    found = Koholint::Entities.objects(reader, kinds: { 99 => { kind: :sign, verified: true, faces: [:up] }, 98 => { kind: :object, verified: false } })
    assert_equal [{ object: 99, cell: [2, 3], kind: :sign, verified: true, faces: [:up] }, { object: 98, cell: [7, 9], kind: :object, verified: false }], found
  end

  def test_chest_objects_are_catalogued_closed_and_open
    catalogue = Koholint::Entities.object_catalogue
    assert_equal({ kind: :chest, verified: true, faces: [:up] }, catalogue[160])
    assert_equal({ kind: :chest, verified: true, faces: [:up], open: true }, catalogue[161])
  end

  def test_cave_entrance_object_is_a_door
    assert_equal({ kind: :door, verified: true, faces: [:up] }, Koholint::Entities.object_catalogue[227])
  end

  def test_floor_that_gives_way_carries_its_timer_value_as_a_fact
    assert_equal({ kind: :crumbling, verified: false, give_way: 40 }, Koholint::Entities.object_catalogue[223])
    Dir.mktmpdir do |dir|
      bad = File.join(dir, 'bad.json')
      File.write(bad, JSON.generate([{ 'object' => 99, 'kind' => 'crumbling', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1,
                                       'give_way' => { 'value' => 40, 'confidence' => 'verified', 'verified_count' => 1, 'source' => 's' } }]))
      assert_raises(Koholint::Entities::Invalid) { Koholint::Entities.object_catalogue(bad) }
    end
  end

  def test_object_entries_are_validated_apart_from_entity_types
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'entities.json')
      File.write(path, JSON.generate([{ 'type' => 62, 'kind' => 'npc', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1 },
                                      { 'object' => 99, 'kind' => 'sign', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1, 'faces' => ['up'] }]))
      assert_equal [62], Koholint::Entities.load(path).keys
      assert_equal({ 99 => { kind: :sign, verified: false, faces: [:up] } }, Koholint::Entities.object_catalogue(path))
      bad = File.join(dir, 'bad.json')
      File.write(bad, JSON.generate([{ 'object' => 99, 'kind' => 'npc', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1 }]))
      assert_raises(Koholint::Entities::Invalid) { Koholint::Entities.object_catalogue(bad) }
      File.write(bad, JSON.generate([{ 'object' => 99, 'kind' => 'sign', 'source' => 's', 'confidence' => 'hypothesis', 'verified_count' => 1, 'faces' => ['north'] }]))
      assert_raises(Koholint::Entities::Invalid) { Koholint::Entities.validate!(JSON.parse(File.read(bad)).first) }
    end
  end

  def test_near_picks_the_closest_entity_within_one_cell
    list = [{ slot: 0, type: 62, cell: [3, 5] }, { slot: 1, type: 63, cell: [4, 7] }, { slot: 2, type: 9, cell: nil }]
    assert_equal 63, Koholint::Entities.near(list, [4, 8])[:type]
    assert_equal 62, Koholint::Entities.near(list, [2, 4])[:type]
    assert_nil Koholint::Entities.near(list, [7, 0])
  end

  def test_the_starting_house_entities_sit_on_the_sprite_objects
    skip_without_rom!
    emulator = EmulatorCache.replayed(STARTING_HOUSE_RUN, 2500)
    entities = Koholint::Entities.read(emulator)
    assert_equal [[62, [3, 5], :npc], [63, [4, 7], :npc], [45, [6, 1], :creature], [45, [6, 2], :creature]], entities.map { |e| e.values_at(:type, :cell, :kind) }
    state = Koholint::Perception.read(emulator)
    sprites = Koholint::Vision::ScreenVision.sprites(emulator, emulator.read(Koholint::Vision::ScreenVision::LCDC))
                                             .reject { |sprite| Koholint::Vision::GridBuilder.link_sprite?(sprite, state) }
    grid = Koholint::Vision::Grid.new(cells: Array.new(8) { Array.new(10) }, static_sprites: sprites.map { |s| s.slice(:x, :y, :pattern).transform_keys(&:to_s) },
                                      beliefs: Koholint::Vision::Beliefs.new, capabilities: Koholint::Vision::Capabilities.new)
    objects = Koholint::TalkLog.objects(grid)
    visible = entities.select { |entity| entity[:kind] == :npc }
    assert_equal objects.size, visible.size
    visible.each { |entity| assert(objects.any? { |cells| cells.include?(entity[:cell]) }, "no sprite object on #{entity[:cell]}") }
  end

  def test_danger_cells_cover_the_contact_reach_of_enemies_only
    enemy = { kind: :enemy, x: 56, y: 48, contact: 9 }
    cells = Koholint::Entities.danger_cells([enemy, { kind: :npc, x: 120, y: 100, contact: 9 }, { kind: :enemy, x: 8, y: 8 }])
    assert_includes cells, [2, 3]
    assert_includes cells, [2, 4]
    refute_includes cells, [2, 6]
    refute_includes cells, [5, 7]
  end

  def test_catalogue_gives_the_measured_contact_range
    assert_equal 9, Koholint::Entities.catalogue.dig(9, :contact)
    assert_equal 14, Koholint::Entities.catalogue.dig(197, :contact)
    assert_equal [:enemy, 9], Koholint::Entities.catalogue.fetch(14).values_at(:kind, :contact)
  end
end
