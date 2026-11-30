# frozen_string_literal: true

module Squishling
  module Repairs
    # #repaired returns the typed result, FAILED, or NOT_APPLIED when the program changes nothing.
    module Targets
      # The repaired call's value is typed as the call's own would be (see Router.settle).
      class Input
        def initialize(config:, frame:, impl:, error: nil)
          @frame = frame
          @definition = frame.definition
          @impl = impl
          @error = error
          @settle = ->(value) { Router.settle(frame, @definition, value) }
          @inputs = repairable(config.select(frame.inputs))
        end

        def eligible? = @inputs.any? && Repairs.plain_json?(@inputs)

        def input_names = @inputs.keys

        def fingerprint = Schema.jsonify(@inputs).hash

        def payload
          { error: { class: Repairs.class_name(@error), message: @error.message }, inputs: Schema.jsonify(@inputs) }
        end

        def repaired(program, on_failure: nil)
          changes = Repairs.changes(program, @inputs)
          call = Arguments.replace(@definition.parameters, @frame.args, @frame.kwargs, changes) unless changes.empty?
          return NOT_APPLIED unless call

          Repairs.run_repaired(@impl, call, @frame, settle: @settle, on_failure:)
        end

        private

        def repairable(inputs)
          inputs.select do |name, value|
            Arguments.replace(@definition.parameters, @frame.args, @frame.kwargs, { name => value })
          end
        end
      end

      # No Ruby runs again: the program edits the JSON and the result is typed again.
      class Output
        def initialize(frame:, error:, **)
          @definition = frame.definition
          @error = error
          @json = Schema.jsonify(error.raw) if Repairs.plain_json?(error.raw)
        end

        def eligible? = !@json.nil?

        def input_names = []

        def fingerprint = @json.hash

        def payload = { errors: @error.errors, value: @json }

        def repaired(program, on_failure: nil)
          edited = program.apply(@json)
          return NOT_APPLIED if edited.equal?(@json)

          @definition.coerce(edited)
        rescue InvalidOutputError => e
          on_failure&.call(e)
          FAILED
        end
      end

      BY_TARGET = { input: Input, output: Output }.freeze

      def self.for(target) = BY_TARGET.fetch(target)
    end
  end
end
