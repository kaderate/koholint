require 'fileutils'
require 'json'
require 'stringio'
require 'koholint'
require 'koholint/archive'
require 'koholint/atlas'
require 'koholint/perception'
require 'koholint/run_compare'
require 'koholint/summary'
require 'koholint/trace'
require 'koholint/viewer/census'
require 'koholint/viewer/digest_cache'
require 'koholint/viewer/insights'
require 'koholint/viewer/island'
require 'koholint/viewer/registry'
require 'zlib'

module Koholint
  module Viewer
    class Explorer
      class NotFound < Error; end
      class BadRequest < Error; end
      class Unreadable < Error; end

      RUN_ID = /\A(?!\.)(?!.*\.\.)[\w.-]{1,100}\z/
      MAX_WHY = 500
      MAX_NOTES = 8192
      NOTES = 'notes.md'.freeze
      ISLAND_REFRESH = 30
      ISLAND_WAIT = 2
      CACHE = '.cache'.freeze
      HEADER = %w[run_id tag flow_version model harness_sha highest_milestone places_seen frames dollars stop_reason].freeze
      FIELDS = %w[run_id tag flow_version frames dollars calls usd_per_1000f highest_milestone places_seen stop_reason].freeze

      GLOB = /[*?\[{]/

      attr_reader :registry

      # roots: run roots, each a directory or a glob of directories (`runs/*`) expanded at every read, so a new one shows up
      # without a restart. A run id found under several roots is the first one's. The caches sit beside the first root, never in a run.
      def initialize(roots:, registry:, cache: nil)
        @roots = Array(roots)
        @registry = registry
        @cache = cache || File.join(File.expand_path(@roots.first).sub(%r{/[^/]*#{GLOB}.*\z}, ''), CACHE)
        @atlas = DigestCache.new(File.join(@cache, 'digests'))
        @census = Census.new(File.join(@cache, 'census'))
        @atlas_lock = Mutex.new
        @island_lock = Mutex.new
        @progress = [0, 0]
      end

      def self.default_root(run_dir)
        parent = File.dirname(File.expand_path(run_dir))
        siblings = Archive.runs(parent).reject { |dir| File.expand_path(dir) == File.expand_path(run_dir) }
        siblings.empty? ? 'runs' : parent
      end

      def resolve(id)
        raise NotFound, 'no such run' unless id.is_a?(String) && id.match?(RUN_ID)

        dir = run_dirs.find { |run| File.basename(run) == id }
        raise NotFound, 'no such run' unless dir && File.dirname(File.realpath(dir)) == File.realpath(File.dirname(dir))

        dir
      rescue SystemCallError
        raise NotFound, 'no such run'
      end

      def replay_dir(id)
        dir = resolve(id)
        raise NotFound, 'no replay for this run' unless File.file?(File.join(dir, 'inputs.log'))

        dir
      end

      def open(id) = registry.open(replay_dir(id))

      def frame_png(id) = readable(id) { registry.frame_png(replay_dir(id)) }

      def state(id) = readable(id) { registry.state(replay_dir(id)) }

      def control(id, **controls) = readable(id) { registry.control(replay_dir(id), **controls) }

      def insight(id, kind) = readable(id) { registry.insight(replay_dir(id), kind) }

      def header(id) = readable(id) { self.class.header(resolve(id), notes_run: id) }

      def notes_run(dir)
        id = File.basename(dir)
        id if File.realpath(resolve(id)) == File.realpath(dir)
      rescue NotFound, SystemCallError
        nil
      end

      def self.header(dir, notes_run: nil)
        summary = Summary.read_json(File.join(dir, Summary::FILE))
        summary = recorded(dir).merge(summary) unless summary['v'].to_i >= Summary::VERSION
        notes = File.file?(File.join(dir, NOTES)) ? File.read(File.join(dir, NOTES), MAX_NOTES).to_s : ''
        HEADER.to_h { |key| [key, summary[key]] }.merge('run_id' => File.basename(dir), 'notes' => notes.scrub, 'notes_run' => notes_run)
      end

      def self.recorded(dir)
        JSON.parse(JSON.generate(Summary.record(dir)))
      rescue StandardError
        {}
      end

      def save_notes(id, text)
        raise BadRequest, "notes are longer than #{MAX_NOTES} bytes" if text.bytesize > MAX_NOTES
        raise BadRequest, 'notes must not contain control characters' if text.match?(/[^\P{Cntrl}\n\r\t]/)

        readable(id) do
          path = File.join(resolve(id), NOTES)
          if text.strip.empty?
            FileUtils.rm_f(path)
          else
            File.write("#{path}.tmp", text)
            File.rename("#{path}.tmp", path)
          end
        end
        { run_id: id, saved: true, bytes: text.bytesize }
      end

      def runs
        run_dirs.filter_map { |dir| row(dir) if File.basename(dir).match?(RUN_ID) }.sort_by { |row| row['run_id'] }.reverse
      end

      def atlas = @atlas_lock.synchronize { Atlas.build(roots, cache: @atlas) }

      def census(dir) = @census.for(dir, run_dirs)

      def laps = @census.laps(roots, method(:found))

      def found(id)
        resolve(id)
      rescue NotFound
        nil
      end

      def roots = @roots.flat_map { |root| Dir.glob(File.expand_path(root)).select { |dir| File.directory?(dir) }.sort }.uniq

      def latest
        dir = run_dirs.sort_by { |run| File.basename(run) }.reverse.find { |run| File.basename(run).match?(RUN_ID) && File.file?(File.join(run, 'inputs.log')) }
        dir && File.basename(dir)
      end

      # The last island known, at once; a stale one is rebuilt in the background. With none yet, the build's progress.
      def island
        refresh = @island_lock.synchronize do
          @island ||= stored_island
          started = refresh_island
          started if @island.nil?
        end
        refresh&.join(ISLAND_WAIT)
        @island_lock.synchronize do
          next @island[:value] if @island
          raise Unreadable, @island_failure if @island_failure && !@refresh&.alive?

          { building: true, done: @progress[0], total: @progress[1] }
        end
      end

      def warm
        @island_lock.synchronize do
          @island ||= stored_island
          refresh_island
        end
        nil
      end

      def compare(a, b) = readable("#{a} or #{b}") { RunCompare.compare(resolve(a), resolve(b)) }

      def star(id, why)
        why = why.to_s.strip
        raise BadRequest, 'why is required' if why.empty?
        raise BadRequest, "why is longer than #{MAX_WHY} characters" if why.length > MAX_WHY
        raise BadRequest, 'why must not contain control characters' if why.match?(/[[:cntrl:]]/)

        readable(id) { Archive.star(resolve(id), why, out: StringIO.new) }
        { run_id: id, starred: true, why: }
      end

      private

      def run_dirs = roots.flat_map { |root| Archive.runs(root) }.uniq { |dir| File.basename(dir) }

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def island_path = File.join(@cache, 'island.json')

      def refresh_island
        return @refresh if @refresh&.alive?
        return nil if @island_failed_at && now - @island_failed_at < ISLAND_REFRESH
        return nil if @island&.dig(:at) && now - @island[:at] < ISLAND_REFRESH

        @refresh = Thread.new { build_island }
      end

      def build_island
        dirs, digests = @atlas_lock.synchronize { Atlas.read(roots, cache: @atlas, progress: ->(done, total) { @progress = [done, total] }) }
        generation = digests.map(&:object_id)
        known = @island_lock.synchronize { @island }
        value = known&.dig(:generation) == generation ? known[:value] : Island.of(dirs, digests, roots:)
        @island_lock.synchronize do
          @island = { at: now, generation:, value: }
          @island_failure = @island_failed_at = nil
        end
        @atlas.prune(dirs)
        store_island(value) unless known&.dig(:value).equal?(value)
      rescue StandardError => e
        @island_lock.synchronize do
          @island_failure = "the runs cannot be read: #{e.message}"
          @island_failed_at = now
        end
      end

      def stored_island
        stored = JSON.parse(File.read(island_path), symbolize_names: true)
        { at: nil, generation: nil, value: stored[:value] } if stored[:identity] == DigestCache.identity
      rescue SystemCallError, JSON::ParserError, NoMethodError, TypeError
        nil
      end

      def store_island(value)
        FileUtils.mkdir_p(@cache)
        File.write("#{island_path}.#{Process.pid}.tmp", JSON.generate(identity: DigestCache.identity, value:))
        File.rename("#{island_path}.#{Process.pid}.tmp", island_path)
      rescue SystemCallError
        nil
      end

      def readable(id)
        yield
      rescue NotFound, BadRequest, Registry::Expired
        raise
      rescue Error, SystemCallError, Zlib::Error, JSON::ParserError
        raise Unreadable, "run #{id} cannot be read"
      end

      def row(dir)
        row!(dir)
      rescue Error, SystemCallError
        nil
      end

      def row!(dir)
        summary = Summary.read_json(File.join(dir, Summary::FILE))
        return nil if summary.empty?

        star = Summary.read_json(File.join(dir, 'star.json'))
        milestone = summary['highest_milestone']
        calls = summary['calls']
        agents = summary['decisions_by_agent']
        FIELDS.to_h { |key| [key, summary[key]] }.merge(
          'usd_per_call' => calls.is_a?(Integer) && calls.positive? && summary['dollars'].is_a?(Numeric) ? (summary['dollars'] / calls).round(6) : nil,
          'free_decisions' => agents.is_a?(Hash) ? agents.except('claude').values.grep(Integer).sum : nil,
          'run_id' => File.basename(dir), 'milestone_rank' => Perception::MILESTONES.index(milestone.to_s.to_sym),
          'starred' => !star.empty? || summary['starred'] == true, 'why' => star['why']
        )
      end
    end
  end
end
