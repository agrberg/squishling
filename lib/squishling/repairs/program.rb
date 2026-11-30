# frozen_string_literal: true

module Squishling
  module Repairs
    # A program is data, never code: a model's reply can't run anything in the process.
    # @api private
    class Program < Data.define(:target, :steps)
      MAX_STEPS = 5

      class << self
        # The reply schema lists only registered tools, so a model can't name another.
        def schema_for(target, input_names)
          branches = tools_for(target).map do |tool|
            properties = { "tool" => { "type" => "string", "enum" => [tool.name.to_s] },
                           "args" => tool.arguments(input_names) }
            { "type" => "object", "additionalProperties" => false, "required" => properties.keys,
              "properties" => properties }
          end
          steps = { "type" => "array", "maxItems" => MAX_STEPS, "items" => { "anyOf" => branches } }
          { "title" => "squishling_repair", "type" => "object", "additionalProperties" => false,
            "required" => ["steps"], "properties" => { "steps" => steps } }
        end

        def parse(json, target:, input_names:)
          steps = json["steps"] if json.is_a?(Hash)
          return unless steps.is_a?(Array) && steps.size.between?(1, MAX_STEPS)

          parsed = steps.map { |step| parse_step(step, target, input_names) }
          new(target:, steps: parsed.freeze) if parsed.all?
        end

        private

        def tools_for(target)
          Tools.names.map { |name| Tools.fetch(name) }.select { |tool| tool.target == target }
        end

        def parse_step(step, target, input_names)
          return unless step.is_a?(Hash) && step["tool"].is_a?(String)

          tool = Tools.fetch(step["tool"].to_sym)
          args = tool.parse(step["args"], input_names) if tool&.target == target
          [tool.name, args].freeze if args
        end
      end

      def apply(value)
        steps.inject(value) { |current, (name, args)| Tools.fetch(name).apply(current, **args) }
      end

      def without(index)
        self.class.new(target:, steps: steps.reject.with_index { |_step, at| at == index }.freeze)
      end

      def to_h
        { "target" => target.to_s,
          "steps" => steps.map { |name, args| { "tool" => name.to_s, "args" => args.transform_keys(&:to_s) } } }
      end
    end
  end
end
