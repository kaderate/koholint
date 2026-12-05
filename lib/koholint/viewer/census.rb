require 'digest'
require 'json'
require 'koholint'
require 'koholint/funnel'
require 'koholint/summary'
require 'koholint/viewer/digest_cache'

module Koholint
  module Viewer
    # A run against the census: the funnel stages it reached beside the medians of the reference from-boot runs, and the laps
    # (a lap.json in a runs root) with each arm measured from its own trace. Read only; Funnel.run results are cached on disk.
    class Census
      LAP = 'lap.json'.freeze
      MIN_REFERENCE = 2
      MAX_CRITERION = 4096
      SHA256 = /\A\h{64}\z/

      def initialize(cache_dir)
        identity = Digest::SHA256.hexdigest(DigestCache.identity + Digest::SHA256.file(Funnel::DATA).hexdigest)
        @cache = DigestCache.new(cache_dir, identity:)
        @lock = Mutex.new
      end

      def data = @data ||= Funnel.load

      # Funnel.run of one run plus its own deaths and new places, kept while its trace keeps the same size and mtime.
      def measured(dir)
        trace = File.join(dir, 'trace.jsonl')
        stamp = [File.mtime(trace).to_f, File.size(trace)]
        found = @lock.synchronize { @cache[dir] }
        return found[:value] if found && found[:stamp] == stamp

        scanned = Funnel.scan(dir, data)
        value = Funnel.run(dir, data, scanned).merge(start: scanned[:start], deaths: scanned[:deaths],
                                                     new_places: scanned[:places].count { |_, frame| frame >= scanned[:start] })
        @lock.synchronize { @cache[dir] = { stamp:, value: } }
        value
      end

      # The reference is the from-boot runs of the run's flow, else of the latest flow with MIN_REFERENCE of them; the run itself is left out.
      def for(dir, run_dirs)
        flow = Summary.read_json(File.join(dir, 'manifest.json'))['flow_version']
        boots = run_dirs.reject { |other| File.expand_path(other) == File.expand_path(dir) }.filter_map do |other|
          manifest = Summary.read_json(File.join(other, 'manifest.json'))
          [other, manifest['flow_version']] if !manifest['parent'].is_a?(Hash) && File.file?(File.join(other, 'trace.jsonl'))
        end.group_by(&:last)
        enough = boots.select { |_, runs| runs.size >= MIN_REFERENCE }
        reference = enough.key?(flow) ? flow : enough.keys.max_by { |name| Funnel.flow_number(name) }
        own = File.file?(File.join(dir, 'trace.jsonl')) ? measured(dir) : nil
        results = reference ? boots[reference].map { |other, _| measured(other) } : []
        row = reference && Funnel.summary(results, data).first
        { flow: reference, own_flow: flow, runs: results.size,
          stages: data['stages'].map { |stage| stage_row(stage, row, results, own) },
          places_at: data['places_at'].map { |at| { at:, median: row && row[:places_at][at][:median], runs: row ? row[:places_at][at][:runs] : 0 } } }
      end

      def stage_row(stage, row, results, own)
        id = stage['id']
        summary = row ? row[:stages][id] : {}
        frames = results.filter_map { |result| result[:stages][id] unless result[:held_by].include?(id) }
        { id:, label: stage['label'], na: summary[:na] || false, reached: summary[:reached], median: summary[:median], min: frames.min, max: frames.max,
          frame: own && own[:stages][id], bound: own ? own[:held_by].include?(id) : false }
      end

      # Every lap.json found in a runs root, newest first, its arms measured here and never copied from the file.
      def laps(roots, find)
        roots.filter_map { |root| path = File.join(root, LAP); lap(path, find) if File.file?(path) }.sort_by { |lap| -lap[:mtime] }
      end

      def lap(path, find)
        raw = begin
          JSON.parse(File.read(path))
        rescue JSON::ParserError, SystemCallError => e
          e
        end
        base = { folder: File.basename(File.dirname(path)), mtime: File.mtime(path).to_i }
        errors = raw.is_a?(Exception) ? ["unreadable: #{raw.message[0, 120]}"] : self.class.lap_errors(raw)
        return base.merge(errors:) unless errors.empty?

        base.merge(errors: [], lap: raw['lap'], thread: raw['thread'], pr: raw['pr'], verdict: raw['verdict'], hypothesis: raw['hypothesis'], report: raw['report'],
                   criterion: criterion(File.dirname(path), raw['criterion']), arms: raw['arms'].map { |arm| arm(arm, find) })
      end

      def self.lap_errors(raw)
        return ['lap.json must be an object'] unless raw.is_a?(Hash)

        crit = raw['criterion']
        found = []
        found << 'pr must be "owner/repo#N" or null' unless raw['pr'].nil? || raw['pr'].to_s.match?(%r{\A[\w.-]+/[\w.-]+#\d+\z})
        found << 'criterion must be { file, sha256 }' unless crit.is_a?(Hash) && crit['file'].is_a?(String) && !crit['file'].empty? && crit['sha256'].to_s.match?(SHA256)
        found << 'criterion file must stay in the lap folder' if crit.is_a?(Hash) && crit['file'].to_s.split('/').include?('..')
        found << 'arms must be a non-empty list of { run, role }' unless raw['arms'].is_a?(Array) && !raw['arms'].empty? &&
                                                                    raw['arms'].all? { |arm| arm.is_a?(Hash) && arm['run'].is_a?(String) && arm['role'].is_a?(String) }
        found << 'verdict must be a string' unless raw['verdict'].is_a?(String)
        found
      end

      def criterion(folder, crit)
        path = File.join(folder, crit['file'])
        return { file: crit['file'], sha256: crit['sha256'], found: false } unless File.file?(path)

        actual = Digest::SHA256.file(path).hexdigest
        { file: crit['file'], sha256: crit['sha256'], found: true, matches: actual == crit['sha256'], text: File.read(path, MAX_CRITERION).to_s.scrub }
      end

      def arm(arm, find)
        dir = find.(arm['run'])
        return { run: arm['run'], role: arm['role'], ref: arm['ref'], found: false } unless dir && File.file?(File.join(dir, 'trace.jsonl'))

        result = measured(dir)
        reached = data['stages'].select { |stage| result[:stages][stage['id']] }.last
        decisions = result[:share][:decisions]
        played = Funnel::DECIDERS.sum { |key| decisions[key].to_i }
        { run: arm['run'], role: arm['role'], ref: arm['ref'], found: true, flow: result[:flow], parent: result[:parent],
          frames: [result[:frames] - result[:start], 0].max, usd: result[:usd], new_places: result[:new_places], deaths: result[:deaths],
          stage: reached && { label: reached['label'], frame: result[:stages][reached['id']], inherited: result[:stages][reached['id']] <= result[:start] && result[:start].positive? },
          model_share: played.positive? ? (100.0 * decisions[:model].to_i / played).round : nil }
      end
    end
  end
end
