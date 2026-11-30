# frozen_string_literal: true

module Squishling
  module Repairs
    # Every method returns the object it was given when it changes nothing, and never mutates it.
    # @api private
    module Path
      MAX_DEPTH = 6
      WILDCARD = "*"

      module_function

      def valid?(path)
        path.is_a?(Array) && path.size <= MAX_DEPTH && path.all? { |part| part.is_a?(String) && !part.empty? }
      end

      def key_for(hash, name)
        hash.keys.find { |candidate| candidate.to_s == name }
      end

      def update(value, path, &)
        return yield(value) if path.empty?

        head, *rest = path
        case value
        when Array then head == WILDCARD ? each_element(value, rest, &) : value
        when Hash then within_key(value, head, rest, &)
        else value
        end
      end

      def each_element(array, rest, &)
        updated = array.map { |element| update(element, rest, &) }
        updated.zip(array).all? { |new, old| new.equal?(old) } ? array : updated
      end

      def within_key(hash, head, rest, &)
        key = key_for(hash, head)
        return hash unless key

        updated = update(hash[key], rest, &)
        updated.equal?(hash[key]) ? hash : hash.merge(key => updated)
      end
    end
  end
end
