# frozen_string_literal: true

require_relative "repairs/path"
require_relative "repairs/tool"
require_relative "repairs/tools"
require_relative "repairs/program"
require_relative "repairs/arguments"
require_relative "repairs/store"
require_relative "repairs/config"
require_relative "repairs/targets"
require_relative "repairs/request"
require_relative "repairs/attempt"
require_relative "repairs/active"

module Squishling
  # A program is data, never code, so a model's reply can't run in the process.
  module Repairs
    MAX_JSON_DEPTH = 100

    FAILED = Object.new.freeze
    NOT_APPLIED = Object.new.freeze

    # Raised by squish! while a repaired call runs: a repair must be the Ruby's own result.
    class HandedOff < StandardError; end

    class << self
      # settle is outside the call, so a nested squished call's InvalidOutputError is not taken for this result's.
      def run_repaired(impl, call, frame, settle:, on_failure: nil)
        frame.repairing = true
        value = impl.call(*call)
        begin
          settle.call(value)
        rescue InvalidOutputError => e
          failed(e, on_failure)
        end
      rescue StandardError, NotImplementedError => e
        raise if Router.unrescuable?(e)

        failed(e, on_failure)
      ensure
        frame.repairing = false
      end

      def plain(value)
        Schema.jsonify(value.is_a?(Result::Instance) ? value.to_h : value)
      end

      def same?(first, second)
        !first.nil? && plain(first) == plain(second)
      end

      def changes(program, inputs)
        repaired = program.apply(inputs)
        repaired.reject { |name, value| value.equal?(inputs[name]) }
      end

      # Plain JSON only: an object would put its id in the fingerprint.
      def plain_json?(value, depth = 0)
        return false if depth > MAX_JSON_DEPTH

        case value
        when Hash then value.all? { |key, item| plain_key?(key) && plain_json?(item, depth + 1) }
        when Array then value.all? { |item| plain_json?(item, depth + 1) }
        when Float then value.finite?
        when String, Symbol, Integer, true, false, nil then true
        else false
        end
      end

      # An anonymous class takes its superclass's name.
      def class_name(error)
        klass = error.class
        klass = klass.superclass until klass.name
        klass.name
      end

      private

      def failed(error, on_failure)
        on_failure&.call(error)
        FAILED
      end

      def plain_key?(key)
        key.is_a?(String) || key.is_a?(Symbol)
      end
    end
  end
end
