require 'koholint'

module Koholint
  # Who made a trace decision, as reports/qui-joue.md classes it, by agent and justification text: shared by the scoreboard and the viewer.
  module Deciders
    # First match wins. A 'mechanic' family decides nothing (pages, waits, the boot script); a 'base' family is engine play; a 'rule' family is a harness rule added by a flow.
    FAMILIES = [
      ['mechanic', 'dialogue advance', '\\Aautomatic dialogue advance'], ['mechanic', 'locked wait', '\\Alocked:'], ['mechanic', 'boot script', '\\Aboot script'],
      ['mechanic', 'game over continue', '\\Agame over: save and continue'], ['mechanic', 'screen settle', '\\A\\w+: waiting for the screen'], ['base', 'revisit npc', '\\Arevisit npc'], ['base', 'engage sign', '\\Aengage sign'],
      ['rule', 'heal give-back (109)', '\\Athe heal is over'], ['rule', 'heal detour (101/105)', 'crosses enemies: heal in|largest hit measured|heal in \\d+-\\d+ first'],
      ['rule', 'loop break (100/101)', '\\Aloop in'], ['rule', 'loop re-offer (101)', '\\Athe loop is cut'], ['rule', 'souvenir (102)', 'souvenir-'],
      ['rule', 'offspring fight (110)', 'not identified, taken for an enemy'],
      ['rule', 'retreat (100)', '\\(retreat by the'], ['rule', 'guarded place (101)', 'is guarded \\('], ['rule', 'hostile no standing (100)', 'no standing next to a hostile'],
      ['rule', 'zero cap (zero_watch)', 'in at most one frame|walking no cell'], ['rule', 'heart pickup / disengage (94)', 'pick up the heart|disengage at'],
      ['rule', 'fight on sight (90/100)', 'autopilot: fight type|keep fighting'], ['rule', 'try never-tried / still entity', 'never-tried (entity|object)|walk onto the still entity'],
      ['base', 'autopilot explore chain', '\\Aautopilot: (explore again|follow the objective target|the last explore chain|step up through)'],
      ['rule', 'harness override of model', "replaces the model's"]
    ].map { |kind, name, pattern| [kind, name, Regexp.new(pattern)] }.freeze

    module_function

    def family(justification, agent)
      return ['model', 'model'] if agent == 'claude' && !justification.include?("replaces the model's")

      FAMILIES.each { |kind, name, pattern| return [kind, name] if pattern.match?(justification) }
      ['rule', 'other harness text']
    end

    def rule_names = FAMILIES.select { |kind, _, _| kind == 'rule' }.map { |_, name, _| name } << 'other harness text'

    # :model, :harness, :replacement (the harness replaced the model's answer), :mechanical or :failed (a cancelled call), with the family name.
    def who(agent:, justification:, fallback: false)
      return [:failed, nil] if fallback
      return [:replacement, nil] if agent == 'claude' && justification.include?("replaces the model's")

      kind, name = family(justification, agent)
      [{ 'model' => :model, 'mechanic' => :mechanical }.fetch(kind, :harness), name]
    end

    def of(event) = who(agent: event['agent'], justification: event['justification'].to_s, fallback: event['fallback'] == true)
  end
end
