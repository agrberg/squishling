# frozen_string_literal: true

module Squishling
  module Repairs
    # #apply is pure (no I/O, no exception, no change to its argument), so a model can't run code.
    # @api private
    class Tool
      TEXT = { "type" => "string" }.freeze
      PATH = { "type" => "array", "items" => TEXT, "maxItems" => Path::MAX_DEPTH }.freeze

      attr_reader :name, :target

      def initialize(name, target)
        @name = name
        @target = target
      end

      def arguments(_input_names)
        raise NotImplementedError, "#{self.class} must define #arguments"
      end

      def apply(_value, **)
        raise NotImplementedError, "#{self.class} must define #apply"
      end

      # The schema cannot say everything (such as a path that must not be empty), so this checks too.
      def parse(args, input_names)
        properties = arguments(input_names).fetch("properties")
        return unless args.is_a?(Hash) && args.keys.sort == properties.keys.sort

        symbolized = args.transform_keys(&:to_sym)
        Ractor.make_shareable(symbolized) if valid?(symbolized, input_names)
      end

      private

      def valid?(_args, _input_names) = true

      def object(properties)
        { "type" => "object", "additionalProperties" => false, "required" => properties.keys,
          "properties" => properties }
      end

      def input_property(input_names)
        { "type" => "string", "enum" => input_names.map(&:to_s) }
      end

      def input?(args, input_names)
        input_names.map(&:to_s).include?(args[:input])
      end

      def key?(value)
        value.is_a?(String) && !value.empty? && value != Path::WILDCARD
      end

      def path?(value)
        Path.valid?(value) && !value.empty?
      end
    end
  end
end
