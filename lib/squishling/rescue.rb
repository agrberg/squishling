# frozen_string_literal: true

module Squishling
  class Rescue
    INVALID_RESULT = :invalid_result

    attr_reader :errors, :overrides

    class << self
      def build(owner, errors, as:, learn:, overrides:)
        where = "#{owner}#squish_rescue"
        invalid_result = errors == [INVALID_RESULT]
        check_errors!(where, errors) unless invalid_result
        check_as!(where, as)
        config = Repairs::Config.build(learn, where, target: invalid_result ? :output : :input)
        # for_call checks the overrides exactly as `squish!` would, so a bad value fails here, not on a call.
        Definition.new(klass: owner, name: :squish_rescue).for_call(**overrides)
        check_context!(where, as, overrides[:context])
        new(errors: invalid_result ? [] : errors, invalid_result:, as:, config:,
          overrides: overrides.merge(overrides.slice(:context).transform_values(&:dup)))
      end

      def errors_of(klass)
        klass.squishling_rescues.flat_map(&:errors)
      end

      def for_error(klass, error)
        klass.squishling_rescues.find { |declared| declared.match?(error) }
      end

      def invalid_result_of(klass)
        klass.squishling_rescues.find(&:invalid_result?)
      end

      def active_for(klass, frame, target)
        klass.squishling_rescues.each do |declared|
          active = declared.active(frame, target)
          return active if active
        end
        nil
      end

      private

      def check_errors!(where, errors)
        raise ConfigurationError, "#{where} needs at least one error class, or :#{INVALID_RESULT}" if errors.empty?

        classes = errors.grep(Class)
        if classes.include?(NotImplementedError)
          raise ConfigurationError, "#{where}: NotImplementedError already sends a call to the LLM"
        end
        unless classes.size == errors.size && classes.all? { |error| error <= StandardError }
          raise ConfigurationError, "#{where} needs exception classes that inherit StandardError, " \
                                    "or :#{INVALID_RESULT} alone, got #{errors.inspect}"
        end
        return unless classes.any? { |error| error <= Error }

        raise ConfigurationError, "#{where}: Squishling's own errors are never sent to the LLM"
      end

      def check_as!(where, as)
        return if (as.is_a?(Symbol) || as.is_a?(String)) && !as.empty?

        raise ConfigurationError, "#{where} as: must be a non-empty Symbol or String, got #{as.inspect}"
      end

      def check_context!(where, as, context)
        return unless context&.keys&.any? { |key| key.to_sym == as.to_sym }

        raise ConfigurationError, "#{where} context: has the key #{as.to_sym.inspect}, which as: uses for the error; " \
                                  "rename one of them"
      end
    end

    def initialize(errors:, invalid_result:, as:, config:, overrides:)
      @errors = errors
      @invalid_result = invalid_result
      @as = as.to_sym
      @config = config
      @overrides = overrides
    end

    def match?(error)
      errors.any? { |klass| klass === error } # rubocop:disable Style/CaseEquality
    end

    def invalid_result? = @invalid_result

    def overrides_for(error)
      @overrides.merge(context: (@overrides[:context] || {}).merge(@as => error))
    end

    def learn? = !@config.nil?

    def learn_by = @config&.by

    def attempt(frame, error, impl)
      return unless learn?

      subject = Repairs::Targets.for(@config.target).new(config: @config, frame:, impl:, error:)
      Repairs::Attempt.new(config: @config, frame:, subject:)
    end

    def active(frame, target)
      Repairs::Active.lookup(@config, frame) if learn? && @config.target == target
    end

    def repairs
      return [] unless learn?

      @config.store.snapshot.map do |entry|
        entry.merge(method: entry[:key].first, key: entry[:key][1], target: @config.target,
          program: entry[:program].to_h)
      end
    end

    def forget_repairs
      @config&.store&.clear
    end
  end
end
