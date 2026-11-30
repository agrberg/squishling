# frozen_string_literal: true

module Squishling
  module Repairs
    class Request
      INSTRUCTIONS = {
        input: <<~TEXT,
          You repair the input of a Ruby method. The method failed on the input below, and the correct result for it
          is already known. Return a short program of the tools in the required schema that edits the input so that
          the method's own code works. Each step names one tool and its arguments. A path is a list of keys, where "*"
          stands for every element of an array, and an empty list means the top of the input. Return no steps if no
          tool would fix it.

          The request is a JSON object. Its "arguments" hold "method", the method's name, "source", its Ruby code, "error",
          what it raised, "inputs" the inputs that may be repaired, and "result" the correct result. Respond only with JSON
          matching the required schema.
        TEXT
        output: <<~TEXT
          You repair the result of a Ruby method. The method returned the value below, which failed its output schema,
          and the correct result for the same call is already known. Return a short program of the tools in the
          required schema that edits the value so that it equals the correct result. Each step names one tool and its
          arguments. A path is a list of keys, where "*" stands for every element of an array. Return no steps if no
          tool would fix it.

          The request is a JSON object. Its "arguments" hold "method", the method's name, "source", its Ruby code, "errors",
          why the value failed, "value" what the method returned, and "result" the correct result. Respond only with JSON matching
          the required schema.
        TEXT
      }.freeze

      def initialize(definition:, receiver:, config:, subject:)
        @definition = definition
        @receiver = receiver
        @config = config
        @subject = subject
      end

      def program(run, result)
        target = @config.target
        schema = Program.schema_for(target, @subject.input_names)
        prompt = Invoker::Prompt.new(instructions: INSTRUCTIONS.fetch(target), schema: Schema.for(schema),
          role: :repair, input: JSON.generate(payload(result)))
        reply = Schema.jsonify(run.ask_repair(prompt).to_h)
        Program.parse(reply, target:, input_names: @subject.input_names)
      end

      private

      # Through the same normalize and sanitize pass as the call's own request, so a sanitizer covers it too.
      def payload(result)
        body = { method: @definition.label, source:, **@subject.payload, result: Repairs.plain(result) }.compact
        Payload.build({ arguments: body }, @definition.label, sanitizers: @definition.sanitizers, receiver: @receiver)
          .first
      end

      def source
        return unless @config.source

        Source.render(@definition.klass.instance_method(@definition.name))
      rescue ConfigurationError
        nil
      end
    end
  end
end
