# frozen_string_literal: true

module Squishling
  # Decides, per call, whether a squished method runs its Ruby implementation or the LLM.
  module Router
    # One squished call in progress. `phase` is :routing (deciding, e.g. running squish_when), :ruby (running
    # the implementation), or :llm (on the LLM path, including any fallback); `handed_off` records that squish!
    # already sent it to the LLM. supplied is the CallId::Handle that gave this call its id (see CallId), or nil.
    # args and kwargs are the call's own arguments (a repair edits copies of them), and `repairing` is whether a
    # learned repair is being run or checked on it (see Repairs).
    Frame = Struct.new(:receiver, :definition, :wrapper, :inputs, :phase, :handed_off, :supplied, :args, :kwargs,
      :repairing) do
      def call_id = supplied&.call_id
    end

    FRAMES_KEY = :__squishling_frames__

    class << self
      def dispatch(receiver, name, args, kwargs, impl, wrapper:)
        if (frame = enclosing_frame(receiver, name, wrapper))
          return coerce_inner(frame, impl.call)
        end

        definition = receiver.class.squishling_definition(name)
        frame = Frame.new(receiver, definition, wrapper, definition.bind_arguments(args, kwargs), :routing, false,
          CallId.claim, args, kwargs)
        frames.push(frame)
        begin
          return route_to_llm(frame, definition, "predicate") if definition.squish?(receiver, frame.inputs)

          run_ruby(frame, definition, impl)
        ensure
          frames.pop
        end
      end

      # Runs the block as the LLM path of a call on this thread (an apprentice's shadow run, which may run on another
      # thread than the call): calls back into the method run its Ruby, and squish! is refused, as on the LLM path.
      def within(receiver, definition, inputs)
        frames.push(Frame.new(receiver, definition, nil, inputs, :llm, false))
        yield
      ensure
        frames.pop
      end

      def current_frame(receiver)
        frames.reverse_each.find { |frame| frame.receiver.equal?(receiver) }
      end

      # squish!: hand the call in progress to the LLM. repair is the Repairs::Attempt that learns from it.
      def hand_off(receiver, overrides, reason = "squish!", repair: nil)
        frame = current_frame(receiver)
        raise Error, "#{receiver.class}#squish! called outside a squished method" unless frame
        unless frame.phase == :ruby
          raise Error, "#{frame.definition.label}: squish! can only be called from the method's Ruby implementation, " \
                       "not from squish_when or while already on the LLM path (e.g. from squish_fallback)"
        end
        raise Repairs::HandedOff if frame.repairing

        frame.handed_off = true
        route_to_llm(frame, frame.definition.for_call(**overrides), reason, repair:)
      end

      # A declared StandardError also matches Squishling's own errors and the test helpers'; neither goes to the LLM.
      def unrescuable?(error)
        error.is_a?(Error) || (defined?(Testing::Error) && error.is_a?(Testing::Error))
      end

      def settle(frame, definition, value)
        definition.coerce(value)
      rescue InvalidOutputError => e
        active = Rescue.active_for(definition.klass, frame, :output)
        repaired = active ? active.apply(frame, error: e) : Repairs::NOT_APPLIED
        raise if repaired.equal?(Repairs::NOT_APPLIED)

        repaired
      end

      private

      def run_ruby(frame, definition, impl)
        frame.phase = :ruby
        # Looked up outside the rescues of #call_ruby: by: is the developer's code, and its error ends the call.
        active = Rescue.active_for(definition.klass, frame, :input)
        call_ruby(frame, definition, impl, active ? -> { run_repaired_input(active, frame, impl) } : impl)
      end

      def run_repaired_input(active, frame, impl)
        result = active.apply(frame, impl:)
        result.equal?(Repairs::NOT_APPLIED) ? impl.call : result
      end

      # The coerce is in `else`, so the rescues never see its errors.
      def call_ruby(frame, definition, impl, ruby)
        started = Apprentice.clock
        value = ruby.call
      rescue NotImplementedError => e
        # After squish!, the error came from the LLM path (a fallback, a proc), not a missing implementation.
        # Otherwise it propagates unless it is the method's own stub (see Wrapper.stub?).
        raise if frame.handed_off || !Wrapper.stub?(e)

        route_to_llm(frame, definition, "not implemented")
      rescue *Rescue.errors_of(definition.klass) => e
        raise if frame.handed_off || unrescuable?(e)

        hand_off_rescued(frame, e, impl)
      else
        ruby_seconds = Apprentice.clock - started
        finish_ruby(frame, definition, value).tap do |result|
          # The Ruby path answered (not squish!, not a rescue), so an apprentice may run the LLM alongside it: once, for
          # the outermost call, not again for each call the method makes to itself.
          shadow(frame, definition, result, ruby_seconds)
        end
      end

      def hand_off_rescued(frame, error, impl)
        declared = Rescue.for_error(frame.definition.klass, error)
        hand_off_learning(frame, declared, error, declared.attempt(frame, error, impl), "squish_rescue #{error.class}")
      end

      def hand_off_invalid(frame, error)
        declared = Rescue.invalid_result_of(frame.definition.klass)
        hand_off_learning(frame, declared, error, declared.attempt(frame, error, nil), "squish_rescue :invalid_result")
      end

      def hand_off_learning(frame, declared, error, attempt, reason)
        result = hand_off(frame.receiver, declared.overrides_for(error), reason, repair: attempt)
        attempt&.finish(result)
        result
      end

      # Only the outermost call the Ruby path answers is handed off: not one squish! already sent, nor an inner call.
      def finish_ruby(frame, definition, value)
        settle(frame, definition, value)
      rescue InvalidOutputError => e
        raise unless Rescue.invalid_result_of(definition.klass) && !frame.handed_off && !nested?(frame)

        hand_off_invalid(frame, e)
      end

      # An inner call (`super`, or the method called from squish_when or a fallback) hands its value to user code
      # that may reshape it, so only a Hash is typed (for accessor access); the outermost return is validated in full.
      def coerce_inner(frame, value)
        value.is_a?(Hash) ? frame.definition.coerce(value) : value
      end

      def route_to_llm(frame, definition, reason, repair: nil)
        log(definition, reason)
        previous = frame.phase
        frame.phase = :llm
        definition.invoke_llm(frame.receiver, frame.inputs, call_id: frame.call_id, supplied: frame.supplied, repair:)
      ensure
        frame.phase = previous
      end

      # Hands a call the Ruby path answered to its apprentice (see Apprentice), unless squish! answered it, or it is
      # nested in another call of the same method.
      def shadow(frame, definition, result, ruby_seconds)
        return if frame.handed_off || nested?(frame)

        Apprentice.shadow(frame, definition, result, ruby_seconds)
      end

      # Whether the call runs inside another call of the same method (recursion, on this instance or another).
      def nested?(frame)
        frames.any? do |outer|
          !outer.equal?(frame) && outer.definition.label == frame.definition.label
        end
      end

      # Thread#[] is fiber-local, so concurrent fibers don't share frames.
      def frames
        Thread.current[FRAMES_KEY] ||= []
      end

      # The call in progress that this one is part of, which runs its Ruby implementation without routing again:
      # a subclass override's `super` (entered through an ancestor's wrapper), or a call made while deciding or on
      # the LLM path (squish_when, squish_fallback, a purpose proc). Only recursion from the Ruby
      # implementation itself is a new call, routed on its own.
      def enclosing_frame(receiver, name, wrapper)
        frame = frames.reverse_each.find do |candidate|
          candidate.receiver.equal?(receiver) && candidate.definition.name == name
        end
        frame unless frame.nil? || (frame.wrapper.equal?(wrapper) && frame.phase == :ruby)
      end

      def log(definition, reason)
        Squishling.config.logger&.debug("[Squishling] #{definition.label} -> LLM (#{reason})")
      end
    end
  end
end
