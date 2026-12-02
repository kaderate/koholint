$LOAD_PATH.unshift(File.expand_path('../../lib', __dir__))
require 'optparse'
require_relative 'alert'
require_relative 'bank'
require_relative 'debt'
require_relative 'diagnose'
require_relative 'funnel'
require_relative 'measure'
require_relative 'needs'
require_relative 'pair'
require_relative 'run'
require_relative 'runs'

# ruby tools/scoreboard/scoreboard.rb measure RUN_DIR... [--json]
# ruby tools/scoreboard/scoreboard.rb diagnose RUN_DIR... [--json]
# ruby tools/scoreboard/scoreboard.rb needs RUN_DIR... [--json]
# ruby tools/scoreboard/scoreboard.rb funnel [--forks] [--json] [--runs-root DIR]...
# ruby tools/scoreboard/scoreboard.rb run [--budget USD] [--daily-cap USD] [--from boot|CHECKPOINT]... [--root DIR] [--history FILE]
# ruby tools/scoreboard/scoreboard.rb pair RUN_DIR --at-frame N --max-dollars USD [--forks N] [--variant REF] [--root DIR]
# ruby tools/scoreboard/scoreboard.rb debt [--window N] [--last N] [--ref REF]
# ruby tools/scoreboard/scoreboard.rb alert [--history FILE]
# ruby tools/scoreboard/scoreboard.rb bank [--json]
# ruby tools/scoreboard/scoreboard.rb bank choose --max-dollars USD [--samples N] [--model NAME] [--only ID]... [--sheet] [--atlas]
module Scoreboard
  REPO = File.expand_path('../..', __dir__)
  RUN_ROOT = File.expand_path('~/.capy/work/runs/scoreboard')

  module_function

  def main(argv, out: $stdout)
    command = argv.shift
    options = { roots: [], from: [], history: File.expand_path(Runs::HISTORY), ref: 'origin/main', window: 10, last: 5, root: RUN_ROOT, repo: REPO, koholint: File.join(REPO, 'bin', 'koholint') }
    OptionParser.new do |parser|
      parser.on('--json') { options[:json] = true }
      parser.on('--budget USD', Float) { |value| options[:budget] = value }
      parser.on('--daily-cap USD', Float) { |value| options[:daily_cap] = value }
      parser.on('--from NAME') { |value| options[:from] << value }
      parser.on('--root DIR') { |value| options[:root] = File.expand_path(value) }
      parser.on('--runs-root DIR') { |value| options[:roots] << value }
      parser.on('--history FILE') { |value| options[:history] = File.expand_path(value) }
      parser.on('--repo DIR') { |value| options[:repo] = File.expand_path(value) }
      parser.on('--ref REF') { |value| options[:ref] = value }
      parser.on('--window N', Integer) { |value| options[:window] = value }
      parser.on('--last N', Integer) { |value| options[:last] = value }
      parser.on('--max-seconds N', Integer) { |value| options[:max_seconds] = value }
      parser.on('--max-deaths N', Integer) { |value| options[:max_deaths] = value }
      parser.on('--stall FRAMES', Integer) { |value| options[:stall] = value }
      parser.on('--koholint PATH') { |value| options[:koholint] = File.expand_path(value) }
      parser.on('--at-frame N', Integer) { |value| options[:at_frame] = value }
      parser.on('--max-dollars USD', Float) { |value| options[:max_dollars] = value }
      parser.on('--forks N', Integer) { |value| options[:forks] = value }
      parser.on('--variant REF') { |value| options[:variant] = value }
      parser.on('--samples N', Integer) { |value| options[:samples] = value }
      parser.on('--sheet') { options[:sheet] = true }
      parser.on('--atlas') { options[:atlas] = true }
      parser.on('--forks') { options[:forks] = true }
      parser.on('--model NAME') { |value| options[:model] = value }
      parser.on('--only ID') { |value| (options[:only] ||= []) << value }
    end.parse!(argv)
    roots = options[:roots].empty? ? Runs::ROOTS : options[:roots]
    case command
    when 'measure'
      abort 'usage: scoreboard measure RUN_DIR...' if argv.empty?
      results = argv.map { |dir| Measure.run(File.expand_path(dir)) }
      out.puts options[:json] ? JSON.pretty_generate(results) : Measure.table(results)
      0
    when 'diagnose'
      abort 'usage: scoreboard diagnose RUN_DIR...' if argv.empty?
      stalls = argv.flat_map { |dir| Diagnose.run(File.expand_path(dir)) }
      out.puts options[:json] ? JSON.pretty_generate(stalls) : Diagnose.table(stalls)
      0
    when 'needs'
      abort 'usage: scoreboard needs RUN_DIR...' if argv.empty?
      rows = argv.flat_map { |dir| Needs.run(File.expand_path(dir)) }
      out.puts options[:json] ? JSON.pretty_generate(rows) : Needs.table(rows)
      0
    when 'funnel'
      report = Funnel.report(roots:, forks: options[:forks])
      out.puts options[:json] ? JSON.pretty_generate(report.slice(:summary, :runs)) : Funnel.table(report)
      0
    when 'run'
      from = options[:from].empty? ? ['boot'] : options[:from]
      begin
        line = Run.play(froms: from, root: options[:root], koholint: options[:koholint], repo: options[:repo], history: options[:history], roots:, out:,
                        **options.slice(:budget, :daily_cap, :max_seconds, :max_deaths, :stall))
      rescue Run::Refused => e
        abort "scoreboard: #{e.message}"
      end
      out.puts JSON.pretty_generate(line.slice('date', 'flow', 'harness_sha', 'usd', 'branches', 'primary'))
      line['runs'].all? { |run| run['error'].nil? } ? 0 : 1
    when 'pair'
      abort 'usage: scoreboard pair RUN_DIR --at-frame N --max-dollars USD (dollars per fork)' unless argv.size == 1 && options[:at_frame] && options[:max_dollars]
      begin
        Pair.play(parent: File.expand_path(argv.first), root: options[:root], koholint: options[:koholint], repo: options[:repo], history: options[:history], out:,
                  **options.slice(:at_frame, :max_dollars, :forks, :variant, :daily_cap, :max_seconds, :max_deaths, :stall))
      rescue Run::Refused => e
        abort "scoreboard: #{e.message}"
      end
      0
    when 'debt'
      report = Debt.report(repo: options[:repo], ref: options[:ref], window: options[:window], roots:, history: Runs.history(options[:history]), last: options[:last])
      out.puts options[:json] ? JSON.pretty_generate(report) : Debt.text(report)
      0
    when 'bank'
      states = Bank.load
      states = states.select { |entry| options[:only].include?(entry['id']) } if options[:only]
      dirs = states.to_h { |entry| [entry['id'], Bank.dir_for(entry, roots)] }
      errors = states.flat_map { |entry| Bank.resolve_errors(entry, dirs[entry['id']]) }
      abort "scoreboard: #{errors.join('; ')}" unless errors.empty?
      if argv.first == 'choose'
        abort 'usage: scoreboard bank choose --max-dollars USD' unless options[:max_dollars]
        begin
          rows = Bank.choose(states, roots:, samples: options.fetch(:samples, 3), model: options.fetch(:model, 'sonnet'), max_dollars: options[:max_dollars],
                             history: options[:history], out:, sheet: options[:sheet], atlas: (Bank.atlas_ways(roots) if options[:atlas]), **options.slice(:daily_cap))
        rescue Run::Refused => e
          abort "scoreboard: #{e.message}"
        end
        out.puts JSON.generate(summary: Bank.summary(states, rows), usd: rows.sum { |row| row['usd'] }.round(2))
      else
        rows = states.map { |entry| Bank.replay(entry, dirs[entry['id']]) }
        out.puts options[:json] ? JSON.pretty_generate(rows) : Bank.table(rows)
      end
      0
    when 'alert'
      reasons = Alert.reasons(rows: Runs.rows(roots), history: Runs.history(options[:history]))
      out.puts(reasons.empty? ? 'no guardrail tripped' : reasons.map { |reason| "ALERT: #{reason}" })
      reasons.empty? ? 0 : 1
    else
      abort 'usage: scoreboard measure|diagnose|needs|funnel|run|pair|debt|alert|bank'
    end
  end
end

exit(Scoreboard.main(ARGV)) if $PROGRAM_NAME == __FILE__
