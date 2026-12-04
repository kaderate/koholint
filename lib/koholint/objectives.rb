require 'koholint'
require 'koholint/dialogues'

module Koholint
  class Objectives
    PREDICATES = {
      'leave_place' => %i[place],
      'reach_place' => %i[place],
      'reach_cell' => %i[place row col],
      'dialogue_closed' => %i[],
      'new_place' => %i[],
      'new_text' => %i[]
    }.freeze
    TARGET_KINDS = %w[exit door person sign chest examine place lead side].freeze

    ATTEMPT_LIMIT = 10
    STALL_FRAMES = 3600
    STALL_CAUSE = "no new place, no new text, no shorter route and no new cell in #{STALL_FRAMES} frames".freeze
    OWN_FRAMES = 1800
    OWN_CAUSE = "no new place in #{OWN_FRAMES} frames, for a place-naming objective of the model's own".freeze

    def self.own?(objective) = !objective[:candidate] && !objective[:autopilot] && objective.dig(:predicate, :place)

    def self.stall_cause(done) = own?(done) ? OWN_CAUSE : STALL_CAUSE

    def self.normalize(predicate)
      predicate.to_h.transform_keys(&:to_sym)
    end

    def self.valid_predicate?(predicate)
      return false unless predicate.respond_to?(:to_h) && !predicate.is_a?(String)

      fields = normalize(predicate)
      required = PREDICATES[fields[:kind].to_s] or return false
      return false unless (fields.keys - [:kind] - required).empty?

      required.all? { |key| valid_field?(key, fields[key]) }
    rescue TypeError, ArgumentError
      false
    end

    def self.valid_field?(key, value)
      case key
      when :place then value.is_a?(Array) && value.size == 2 && value.all?(Integer)
      when :row then value.is_a?(Integer) && value.between?(0, 7)
      when :col then value.is_a?(Integer) && value.between?(0, 9)
      end
    end
    private_class_method :valid_field?

    TERMINAL = %w[achieved failed abandoned].freeze

    attr_reader :current, :history, :visited, :trace, :last_change_frame

    def self.resume(trace:, events:, frame:, **options)
      started = events.select { |e| e['type'] == 'objective' && e['status'] == 'started' }
      finished = events.select { |e| e['type'] == 'objective' && TERMINAL.include?(e['status']) }.map { |e| e['id'] }
      objectives = new(trace:, counter: started.size, texts: Dialogues.from_events(events).map { |dialogue| dialogue[:text] }, **options)
      started.reject { |e| finished.include?(e['id']) }.each { |e| objectives.orphan(e, frame:) }
      objectives
    end

    def initialize(trace:, stall_frames: STALL_FRAMES, loop_window: 12, counter: 0, visited: [], texts: [])
      @texts = texts.map { |text| Dialogues.key(text) }
      @trace = trace
      @stall_frames = stall_frames
      @loop_window = loop_window
      @history = []
      @counter = counter
      @current = nil
      @visited = visited.map { |place| place.to_a.dup }
      @last_frame = 0
    end

    def start(frame:, title:, predicate:, because: nil, candidate: nil, target: nil, autopilot: false)
      raise ArgumentError, "invalid predicate #{predicate.inspect}" unless self.class.valid_predicate?(predicate)

      @counter += 1
      id = "obj-#{@counter}"
      extra = { because:, candidate:, target:, autopilot: (true if autopilot) }.compact
      @current = { id:, title:, predicate: self.class.normalize(predicate), started_frame: frame, attempts: [], **extra }
      @closest = @walked_most = nil
      @last_change_frame = frame
      @reached = false
      @seen_alive = false
      @dialogue_seen = false
      @new_text = false
      @sign_read = false
      @talked_to = @tried = false
      @held = nil
      @gained = false
      @repeat = 0
      @last_key = nil
      @last_state_part = nil
      @last_frame = frame
      @trace.emit(:objective, frame:, id:, status: 'started', title:, predicate: @current[:predicate], **extra)
      id
    end

    def note_text(text)
      key = Dialogues.key(text)
      return false if key.empty? || Dialogues.known?(key, @texts)

      @texts << key
      @new_text = true if @current
      @last_change_frame = @last_frame if @current && !self.class.own?(@current) && !away?(@last_state_part&.first)
      true
    end

    # A sign objective ends on that sign's text, read again or not, never on another text met on the way.
    def note_sign_read(place:, cell:)
      target = @current&.dig(:target) or return
      @sign_read = true if target[:kind].to_s == 'sign' && target[:place] == place && target[:cell] == cell
    end

    # A chest objective ends when that chest is seen open, whatever text it gave.
    def note_chest_open(place:, cell:)
      target = @current&.dig(:target) or return
      @sign_read = true if target[:kind].to_s == 'chest' && target[:place] == place && target[:cell] == cell
    end

    # A thing an objective came to try is tried once a talk draws an answer, or once Link walks onto it after a talk that drew none.
    # An item brought to a person is tried only by using that item after the talk.
    def note_try(place:, type:, skill:, answered:, item: nil)
      target = @current&.dig(:target) or return
      return unless target[:try] && target[:place] == place
      return @tried = (@talked_to && item == target[:item]) || @tried if skill == 'use_item'
      return unless target[:type] == type

      @talked_to = true if skill == 'talk_to'
      @tried = true if !target[:item] && (skill == 'touch' || answered)
    end

    def talked_to? = @talked_to

    def finished = @counter - (@current ? 1 : 0)

    def record_attempt(skill:, params:, result_summary:)
      return unless @current

      attempts = @current[:attempts]
      attempts << { skill:, params:, result_summary: }
      attempts.shift while attempts.size > ATTEMPT_LIMIT
      key = [@last_state_part, skill, params]
      @repeat = key == @last_key ? @repeat + 1 : 1
      @last_key = key
    end

    # An objective lives while it makes measured progress: a place never visited, a text never read, a new shortest route to its place,
    # or, when it names no place, a cell never walked. One naming a place that the model wrote itself lives only on places never visited, for OWN_FRAMES.
    def update(state, frame:, distance: nil, walked: nil)
      return nil if state.loading?

      playing = %i[playing locked dialogue].include?(state.phase)
      place = state.place
      first_visit = playing && @visited.any? && !@visited.include?(place)
      @visited << place if playing && !@visited.include?(place)
      return nil unless @current

      @last_frame = frame
      cell = state.cell
      position = cell || [:px, state.x, state.y]
      @last_state_part = [place, position]
      closer = playing && distance && (@closest.nil? || distance < @closest)
      @closest = distance if closer
      wider = playing && walked && walked > (@walked_most ||= walked)
      @walked_most = walked if wider
      own = self.class.own?(@current)
      @reached ||= playing && place == @current.dig(:target, :place)
      @last_change_frame = frame if !away?(place) && (first_visit || (!own && (closer || wider)))
      @dialogue_seen ||= state.dialog_open?
      note_held(state) if @current.dig(:target, :pickup)

      return finish(:failed, frame:) if died?(state)
      return finish(:achieved, frame:) if achieved?(state, place, cell, first_visit)
      return finish(:abandoned, frame:, reason: 'loop') if @repeat >= @loop_window
      return finish(:abandoned, frame:, reason: 'stall') if frame - @last_change_frame >= (own ? OWN_FRAMES : @stall_frames)

      nil
    end

    def abandon(frame:, reason:)
      return nil unless @current

      finish(:abandoned, frame:, reason:)
    end

    def orphan(started, frame:)
      @trace.emit(:objective, frame:, id: started['id'], status: 'abandoned', predicate: started['predicate'], reason: 'resume')
      @history << { id: started['id'], title: started['title'], predicate: started['predicate'], outcome: :abandoned, reason: 'resume',
                    started_frame: started['frame'], ended_frame: frame }
    end

    def attempts_for_prompt
      return [] unless @current

      @current[:attempts].map { |a| "#{a[:skill]} #{a[:params].to_json} -> #{a[:result_summary]}" }
    end

    private

    # Once Link has stood in the target's place, only what happens there is progress toward it.
    def away?(place) = @reached && place != @current.dig(:target, :place)

    def died?(state)
      alive = state.hp.to_i.positive?
      @seen_alive ||= alive
      @seen_alive && !alive && state.hp == 0
    end

    def achieved?(state, place, cell, first_visit)
      predicate = @current[:predicate]
      target = predicate[:place]
      case predicate[:kind].to_s
      when 'leave_place' then place != target
      when 'reach_place' then place == target && (!@current.dig(:target, :try) || @tried) && state.health > @current.dig(:target, :heal_below).to_i
      when 'reach_cell' then place == target && cell == [predicate[:row], predicate[:col]]
      when 'dialogue_closed' then @dialogue_seen && !state.dialog_open?
      when 'new_place' then first_visit
      when 'new_text' then %w[sign chest].include?(@current.dig(:target, :kind).to_s) ? @sign_read : (@current.dig(:target, :pickup) ? @gained : @new_text)
      end
    end

    # An item lying on the ground ends its objective when an item is gained, never on a text met on the way (a scene can open one before Link reaches it).
    def note_held(state)
      held = Dialogues.items(state.inventory, state.item_a, state.item_b)
      @gained ||= (held - (@held ||= held)).any?
    end

    def finish(outcome, frame:, reason: nil)
      done = @current
      @current = nil
      fields = { id: done[:id], status: outcome.to_s, predicate: done[:predicate] }
      fields[:reason] = reason if reason
      @trace.emit(:objective, frame:, **fields)
      @history << { id: done[:id], title: done[:title], predicate: done[:predicate], outcome:, reason:,
                    started_frame: done[:started_frame], ended_frame: frame, **done.slice(:target, :autopilot, :because, :candidate) }
      outcome
    end
  end
end
