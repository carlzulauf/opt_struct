module OptStruct
  # Sentinel marking an argument that was not passed. Compared with `UNSET == x`
  # so the VM can use its identity fast path instead of a method call.
  UNSET = Object.new.freeze

  # Each OptStruct class includes its own Initializer, which holds an
  # `initialize` method generated specifically for that class's options.
  #
  # Generation is lazy: until the first instance is created the module holds a
  # stub that compiles the real method and then runs it. Any change to the
  # class's options resets the stub, so the method is always built from the
  # finished class definition.
  #
  # The generated method stores each option in its own instance variable rather
  # than a Hash, which is what makes it fast. The `options` Hash is built from
  # those variables on first use (see InstanceMethods#options).
  class Initializer < Module
    RUBY_KEYWORDS = %i[
      __ENCODING__ __LINE__ __FILE__ BEGIN END alias and begin break case class
      def defined? do else elsif end ensure false for if in module next nil not
      or redo rescue retry return self super then true undef unless until when
      while yield
    ].freeze

    # Defaults that are safe to inline into generated source
    INLINE_DEFAULT_TYPES = [NilClass, TrueClass, FalseClass, Integer].freeze

    PASSTHROUGH = <<~RUBY.freeze
      def initialize(...)
        super
      end
    RUBY

    def self.ivar_for(key)
      :"@__#{key}"
    end

    # Keys that can be used as method names, local variables, and keyword args
    def self.simple_key?(key)
      key.is_a?(Symbol) &&
        key.match?(/\A[a-z_][a-zA-Z0-9_]*\z/) &&
        !key.start_with?("__") &&
        !RUBY_KEYWORDS.include?(key)
    end

    def self.lazy_default?(value)
      value.is_a?(Proc) || value.is_a?(Symbol)
    end

    def initialize(klass)
      super()
      @klass = klass
      @shared = false
      @mutex = Mutex.new
      reset!
    end

    def inspect
      "#<OptStruct::Initializer(#{@klass.inspect})>"
    end

    # Replace the generated method with a stub that regenerates it on next use
    def reset!
      initializer = self
      define_method(:initialize) do |*args, **options, &block|
        initializer.compile.bind_call(self, *args, **options, &block)
      end
    end

    # Called when instances of some other class pass through this initializer.
    # The generated method only knows about @klass, so defer to the generic one.
    def share!
      return if @shared
      @shared = true
      reset!
    end

    def compile
      @mutex.synchronize do
        module_eval(source, __FILE__, __LINE__)
        instance_method(:initialize)
      end
    end

    private

    def source
      return PASSTHROUGH if @shared || user_initialize_below?

      positional = @klass.expected_arguments.uniq
      defaults   = @klass.defaults
      required   = @klass.required_keys
      keys       = (positional + @klass.defined_keys + defaults.keys + required).uniq
      return PASSTHROUGH unless keys.all? { |key| self.class.simple_key?(key) }

      keys.each { |key| @klass.send(:_opt_ivar, key) }
      remove_const(:DEFAULTS) if const_defined?(:DEFAULTS, false)
      const_set(:DEFAULTS, inline_defaults = [])

      params  = []
      assigns = []
      lazy    = []

      positional.each_index { |i| params << "__p#{i} = ::OptStruct::UNSET" }

      (keys - positional).each do |key|
        ivar = self.class.ivar_for(key)
        if defaults.key?(key)
          default = defaults[key]
          if self.class.lazy_default?(default)
            params  << "#{key}: ::OptStruct::UNSET"
            assigns << "#{ivar} = #{key} unless ::OptStruct::UNSET == #{key}"
            lazy    << key
          else
            params  << "#{key}: #{default_expression(default, inline_defaults)}"
            assigns << "#{ivar} = #{key}"
          end
        elsif required.include?(key)
          params  << "#{key}:"
          assigns << "#{ivar} = #{key}"
        else
          params  << "#{key}: ::OptStruct::UNSET"
          assigns << "#{ivar} = #{key} unless ::OptStruct::UNSET == #{key}"
        end
      end
      params << "**__options"

      body = []
      if positional.any?
        last = "__p#{positional.size - 1}"
        ivars = positional.map { |key| self.class.ivar_for(key) }
        body << "if ::OptStruct::UNSET == #{last}"
        ivars.each_with_index { |ivar, i| body << "  #{ivar} = __p#{i} unless ::OptStruct::UNSET == __p#{i}" }
        body << "else"
        ivars.each_with_index { |ivar, i| body << "  #{ivar} = __p#{i}" }
        body << "end"
      end
      body.concat(assigns)
      body << "_opt_absorb(__options) unless __options.empty?"

      # Lazy defaults run in declaration order, after all passed values are set
      defaults.each_key do |key|
        ivar = self.class.ivar_for(key)
        if (i = positional.index(key))
          body << "_opt_default(:#{key}, :#{ivar}) if ::OptStruct::UNSET == __p#{i}"
        elsif lazy.include?(key)
          body << "_opt_default(:#{key}, :#{ivar}) if ::OptStruct::UNSET == #{key}"
        end
      end

      # Required keywords are enforced by ruby, positional ones are checked here
      if (positional & required).any? { |key| !defaults.key?(key) }
        body << "check_required_keys if ::OptStruct::UNSET == #{last}"
      end

      callbacks = @klass.all_callbacks
      if callbacks && callbacks.each_value.any?(&:any?)
        body.unshift("@options = nil")
        body = ["with_init_callbacks do", *body.map { |line| "  #{line}" }, "end"]
      end

      <<~RUBY
        def initialize(#{params.join(", ")})
          #{body.join("\n  ")}
        end
      RUBY
    end

    def default_expression(value, inline_defaults)
      if INLINE_DEFAULT_TYPES.any? { |type| value.is_a?(type) }
        value.inspect
      else
        inline_defaults << value
        "DEFAULTS[#{inline_defaults.size - 1}]"
      end
    end

    # The generated method doesn't call super. If an ancestor below this module
    # defines its own initialize, fall back to the generic initialize so that
    # method still runs. Initializers further down will then see instances of
    # @klass, so they must fall back as well.
    def user_initialize_below?
      ancestors = @klass.ancestors
      below = ancestors[(ancestors.index(self) + 1)..]
      below = below.take_while { |mod| mod != InstanceMethods }
      return false if below.none? { |mod| !mod.is_a?(Initializer) && defines_initialize?(mod) }

      below.each { |mod| mod.share! if mod.is_a?(Initializer) }
      true
    end

    def defines_initialize?(mod)
      mod.private_method_defined?(:initialize, false) || mod.method_defined?(:initialize, false)
    end
  end
end
