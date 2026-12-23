# frozen_string_literal: true

module Flexr
  module Runtime
    module Record
      # Lets callers omit members. Lexers pass all of them to __flexr_build, which is
      # Data's own constructor: a Ruby initialize would double the cost of every record.
      module Construction
        def inherited(subclass)
          super
          subclass.include(OptionalMembers)
        end

        def new(*values, **fields)
          return super if superclass.include?(Record) || values.size > members.size || !(values.empty? || fields.empty?)

          super(**members.zip(values).to_h, **fields)
        end

        def [](*values, **fields)
          new(*values, **fields)
        end
      end

      module OptionalMembers
        def initialize(**fields)
          fields = members.zip([]).to_h.merge(fields) if fields.size < members.size
          super
        end
      end

      def [](key)
        member = key.is_a?(Integer) ? members.fetch(key) : key.to_sym
        raise NameError, "unknown record member #{key.inspect}" unless members.include?(member)

        public_send(member)
      end
    end
  end
end
