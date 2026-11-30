# frozen_string_literal: true

module Squishling
  module Repairs
    class Attempt
      def initialize(config:, frame:, subject:)
        @config = config
        @definition = frame.definition
        @receiver = frame.receiver
        @subject = subject
        @key = config.key(frame)
        @program = nil
      end

      # A failed request teaches nothing and never fails the call; a ConfigurationError still does.
      def request_program(run, result)
        return unless @subject.eligible?
        return if @config.store.active(@key)

        request = Request.new(definition: @definition, receiver: @receiver, config: @config, subject: @subject)
        @program = request.program(run, result)
      rescue InvalidOutputError, LLMError, RequestRejectedError, InputRejectedError, JSON::JSONError => e
        run.log("repair request failed (#{e.class}), so nothing was learned")
      end

      def finish(result)
        return unless @program && proven?(@program, result)

        @config.store.record(@key, needed(result), @subject.fingerprint)
      end

      private

      # The call has its result, so a failed request inside the method doesn't end it.
      def proven?(program, result)
        repaired = @subject.repaired(program)
        !repaired.equal?(NOT_APPLIED) && !repaired.equal?(FAILED) && Repairs.same?(repaired, result)
      rescue LLMError, InvalidOutputError, RequestRejectedError
        false
      end

      def needed(result)
        @program.steps.inject(@program) do |kept, step|
          smaller = kept.without(kept.steps.index(step))
          smaller.steps.any? && proven?(smaller, result) ? smaller : kept
        end
      end
    end
  end
end
