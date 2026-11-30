# frozen_string_literal: true

module Squishling
  module Repairs
    class Tool
      class Rename < Tool
        def initialize = super(:rename, :input)

        def arguments(input_names)
          object("input" => input_property(input_names), "path" => PATH, "from" => TEXT, "to" => TEXT)
        end

        def apply(inputs, input:, path:, from:, to:)
          name = Path.key_for(inputs, input)
          return inputs unless name

          renamed = Path.update(inputs[name], path) { |hash| rename_key(hash, from, to) }
          renamed.equal?(inputs[name]) ? inputs : inputs.merge(name => renamed)
        end

        private

        def valid?(args, input_names)
          input?(args, input_names) && Path.valid?(args[:path]) && key?(args[:from]) && key?(args[:to]) &&
            args[:from] != args[:to]
        end

        def rename_key(value, from, to)
          return value unless value.is_a?(Hash)

          key = Path.key_for(value, from)
          return value if key.nil? || Path.key_for(value, to)

          new_key = key.is_a?(Symbol) ? to.to_sym : to
          value.to_h { |candidate, item| candidate == key ? [new_key, item] : [candidate, item] }
        end
      end

      # A "*" is allowed only when both paths share the prefix up to their last "*".
      class Move < Tool
        def initialize = super(:move, :input)

        def arguments(input_names)
          object("input" => input_property(input_names), "from" => PATH, "to" => PATH)
        end

        def apply(inputs, input:, from:, to:)
          name = Path.key_for(inputs, input)
          return inputs unless name

          prefix = shared_prefix(from)
          moved = Path.update(inputs[name], prefix) do |holder|
            move_within(holder, from.drop(prefix.size), to.drop(prefix.size))
          end
          moved.equal?(inputs[name]) ? inputs : inputs.merge(name => moved)
        end

        private

        def valid?(args, input_names)
          from = args[:from]
          to = args[:to]
          input?(args, input_names) && path?(from) && path?(to) && from != to.first(from.size) &&
            wildcards_match?(from, to)
        end

        def wildcards_match?(from, to)
          prefix = shared_prefix(from)
          to.first(prefix.size) == prefix && [from, to].all? { |path| rest_plain?(path.drop(prefix.size)) }
        end

        def rest_plain?(rest)
          !rest.empty? && rest.none?(Path::WILDCARD)
        end

        def shared_prefix(from)
          last = from.rindex(Path::WILDCARD)
          last ? from.first(last + 1) : []
        end

        def move_within(holder, from, to)
          taken = take(holder, from)
          return holder unless taken

          value, rest, symbol = taken
          put(rest, to, value, symbol) || holder
        end

        def take(hash, path)
          key = Path.key_for(hash, path.first) if hash.is_a?(Hash)
          return unless key
          return [hash[key], hash.except(key), key.is_a?(Symbol)] if path.one?

          value, inner, symbol = take(hash[key], path.drop(1))
          [value, hash.merge(key => inner), symbol] if inner
        end

        def put(hash, path, value, symbol)
          return unless hash.is_a?(Hash)

          key = Path.key_for(hash, path.first)
          return put_new(hash, path.first, value, symbol) if path.one?
          return unless key

          inner = put(hash[key], path.drop(1), value, symbol)
          hash.merge(key => inner) if inner
        end

        def put_new(hash, name, value, symbol)
          return if Path.key_for(hash, name)

          hash.merge((symbol ? name.to_sym : name) => value)
        end
      end

      # Converts only without loss; any other value stays, so the program fails its proof.
      class Convert < Tool
        def initialize(name) = super(name, :output)

        def arguments(_input_names) = object("path" => PATH)

        def apply(value, path:)
          Path.update(value, path) { |leaf| convert(leaf) }
        end

        private

        def valid?(args, _input_names) = path?(args[:path])

        def convert(_leaf)
          raise NotImplementedError, "#{self.class} must define #convert"
        end
      end

      class ToI < Convert
        WHOLE_NUMBER = /\A-?\d+\z/

        def initialize = super(:to_i)

        private

        def convert(leaf)
          case leaf
          when String then WHOLE_NUMBER.match?(leaf) ? Integer(leaf, 10) : leaf
          when Float then leaf.finite? && leaf == leaf.floor ? leaf.to_i : leaf
          else leaf
          end
        end
      end

      class ToF < Convert
        DECIMAL = /\A-?\d+(\.\d+)?([eE][+-]?\d+)?\z/

        def initialize = super(:to_f)

        private

        def convert(leaf)
          case leaf
          when String then lossless(leaf, Float(leaf)) if DECIMAL.match?(leaf)
          when Integer then lossless(leaf, leaf.to_f)
          end || leaf
        end

        def lossless(leaf, number)
          number if number.finite? && (leaf.is_a?(String) || number.to_i == leaf)
        end
      end

      class ToS < Convert
        def initialize = super(:to_s)

        private

        def convert(leaf)
          case leaf
          when Integer, true, false, Symbol then leaf.to_s
          when Float then leaf.finite? ? leaf.to_s : leaf
          else leaf
          end
        end
      end
    end

    # Built-ins only: there is no public way to add one.
    # @api private
    Tools = NamedRegistry.new("repair tool")
    [Tool::Rename, Tool::Move, Tool::ToI, Tool::ToF, Tool::ToS].map(&:new).each do |tool|
      Tools.register_built_in(tool.name, tool)
    end
  end
end
