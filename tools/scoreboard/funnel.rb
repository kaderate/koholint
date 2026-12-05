require 'koholint/funnel'
require_relative 'runs'

module Scoreboard
  # The funnel tables; the per-run scan and the per-flow summary are Koholint::Funnel, shared with the viewer.
  module Funnel
    include Koholint::Funnel
    extend Koholint::Funnel

    module_function

    # Play decisions, then percent of play decisions, play frames and objectives started: model/harness/replacement, objectives model/harness.
    # A run with no model call (a scripted agent or a stub) has no share.
    def share_cells(share)
      counts = share[:decisions]
      n = DECIDERS.sum { |key| counts[key].to_i }
      return [n, '-', '-', '-'] if %i[model replacement failed].sum { |key| counts[key].to_i }.zero?

      percent = lambda do |values, keys|
        total = keys.sum { |key| values[key].to_i }
        total.zero? ? '-' : keys.map { |key| (100.0 * values[key].to_i / total).round }.join('/')
      end
      [n, percent.(counts, DECIDERS), percent.(share[:frames], DECIDERS), percent.(share[:objectives], %i[model harness])]
    end

    def report(roots: Runs::ROOTS, forks: false)
      data = load
      results = Runs.dirs(roots).filter_map { |dir| run(dir, data) if File.file?(File.join(dir, 'trace.jsonl')) }
      results = results.sort_by { |result| [flow_number(result[:flow]), result[:run]] }
      { summary: summary(results, data), runs: forks ? results : results.reject { |result| result[:parent] }, data: }
    end

    def table(report)
      data = report[:data]
      labels = data['stages'].map { |stage| stage['label'] }
      ats = data['places_at'].map { |at| "@#{at / 1000}k" }
      lines = ["Per flow, from-boot runs: stage reached/runs, median frame of those that reached it; @Nk: median places seen at frame N (runs that got there).",
               'n/a: the stage cannot fire yet; <=F: the item was first seen held at F, its gain is not in the trace.', '',
               "| flow | runs | frames | usd | #{labels.join(' | ')} | #{ats.join(' | ')} |", "|#{'---|' * (4 + labels.size + ats.size)}"]
      report[:summary].each do |row|
        stages = data['stages'].map do |stage|
          s = row[:stages][stage['id']]
          next 'n/a' if s[:na]

          [("#{s[:reached]}/#{row[:runs]}"), s[:median]].compact.join(' ')
        end
        ats = data['places_at'].map { |at| s = row[:places_at][at]; s[:median] ? "#{s[:median]} (#{s[:runs]})" : '-' }
        lines << "| #{row[:flow]} | #{row[:runs]} | #{row[:frames]} | #{row[:usd]} | #{stages.join(' | ')} | #{ats.join(' | ')} |"
      end
      lines += ['', "| run | tag | flow | from | frames | usd | #{labels.join(' | ')} | #{ats.join(' | ')} |", "|#{'---|' * (6 + labels.size + ats.size)}"]
      report[:runs].each do |result|
        from = result[:parent] ? "#{result[:parent]['id']}@#{result[:parent]['frame']}" : 'boot'
        stages = data['stages'].map do |stage|
          id = stage['id']
          frame = result[:stages][id]
          next 'n/a' if result[:unknown].include?(id)
          next 'none' unless frame
          next "<=#{frame}" if result[:held_by].include?(id)

          result[:items][id] && stage['item'].nil? ? "#{frame} (#{result[:items][id]})" : frame
        end
        lines << "| #{result[:run]} | #{result[:tag]} | #{result[:flow]} | #{from} | #{result[:frames]} | #{result[:usd]} | #{stages.join(' | ')} | #{data['places_at'].map { |at| result[:places_at][at] || '-' }.join(' | ')} |"
      end
      lines += ['', 'Model share: n play decisions; % of play decisions and of play frames decided by model/harness/replacement (dialogue pages, scene and screen waits, boot script, game over and failed calls left out), % of objectives started by model/harness; - when no model was called (scripted agents, stubs).',
                '', '| flow | runs | n | decisions | frames | objectives |', '|---|---|---|---|---|---|']
      lines += report[:summary].map { |row| "| #{row[:flow]} | #{row[:runs]} | #{share_cells(row[:share]).join(' | ')} |" }
      others = report[:summary].select { |row| row[:share][:other].positive? }
      lines += ['', "Harness decisions no family of Measure names ('other harness text', counted as harness): #{others.sum { |row| row[:share][:other] }}#{others.empty? ? '' : " (#{others.map { |row| "#{row[:flow]} #{row[:share][:other]}" }.join(', ')})"}."]
      lines += ['', '| run | tag | flow | from | n | decisions | frames | objectives |', '|---|---|---|---|---|---|---|---|']
      lines += report[:runs].map do |result|
        from = result[:parent] ? "#{result[:parent]['id']}@#{result[:parent]['frame']}" : 'boot'
        "| #{result[:run]} | #{result[:tag]} | #{result[:flow]} | #{from} | #{share_cells(result[:share]).join(' | ')} |"
      end
      lines.join("\n")
    end
  end
end
