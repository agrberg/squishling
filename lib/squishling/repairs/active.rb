# frozen_string_literal: true

module Squishling
  module Repairs
    class Active
      def self.lookup(config, frame)
        return if config.store.empty?

        key = config.key(frame)
        program = config.store.active(key)
        new(config:, key:, program:) if program
      end

      def initialize(config:, key:, program:)
        @config = config
        @key = key
        @program = program
      end

      # A failed program is forgotten and its error class logged; the call then goes on without it.
      def apply(frame, **context)
        subject = Targets.for(@config.target).new(config: @config, frame:, **context)
        result = subject.repaired(@program, on_failure: ->(error) { log_forgotten(frame, error) })
        if result.equal?(FAILED)
          @config.store.drop(@key, @program)
          return NOT_APPLIED
        end

        @config.store.used(@key) unless result.equal?(NOT_APPLIED)
        result
      end

      private

      def log_forgotten(frame, error)
        Squishling.config.logger&.warn("[Squishling] #{frame.definition.label}: forgot the learned repair " \
                                       "(#{error.class}), and went on without it")
      end
    end
  end
end
