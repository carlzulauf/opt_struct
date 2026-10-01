module OptStruct
  module InstanceMethods
    def initialize(*arguments, **options)
      with_init_callbacks do
        @options = options
        assign_arguments(arguments)
        assign_defaults
        check_required_keys
      end
    end

    # Instances built by a generated initializer keep options in instance
    # variables; the Hash is assembled the first time it's asked for and is
    # the source of truth from then on.
    def options
      @options || (frozen? ? _opt_materialize : (@options = _opt_materialize))
    end

    def inspect
      ivars = instance_variables - self.class._opt_ivars.values - [:@options]
      fields = ["@options=#{(@options || _opt_materialize).inspect}"]
      ivars.each { |ivar| fields << "#{ivar}=#{instance_variable_get(ivar).inspect}" }
      "#{Kernel.instance_method(:to_s).bind_call(self).chomp(">")} #{fields.join(", ")}>"
    end

    def fetch(*a, &b)
      options.fetch(*a, &b)
    end

    def defaults
      self.class.defaults
    end

    def ==(other)
      options == other.options
    end

    private

    def check_required_keys
      missing = self.class.required_keys.reject { |key| options.key?(key) }
      if missing.any?
        raise ArgumentError, "missing required keywords: #{missing.inspect}"
      end
    end

    def assign_defaults
      defaults.each do |key, default_value|
        next if options.key?(key)
        options[key] = _opt_resolve_default(default_value)
      end
    end

    def _opt_resolve_default(default_value)
      case default_value
      when Proc
        instance_exec(&default_value)
      when Symbol
        respond_to?(default_value, true) ? send(default_value) : default_value
      else
        default_value
      end
    end

    def _opt_materialize
      options = {}
      self.class._opt_ivars.each do |key, ivar|
        options[key] = instance_variable_get(ivar) if instance_variable_defined?(ivar)
      end
      options
    end

    # Applies a default unless a value is already present.
    # Used by generated initializers for defaults that must be evaluated per instance.
    def _opt_default(key, ivar)
      return if @options ? @options.key?(key) : instance_variable_defined?(ivar)
      value = _opt_resolve_default(defaults[key])
      @options ? @options[key] = value : instance_variable_set(ivar, value)
    end

    # Stores keyword arguments that the generated initializer didn't capture:
    # positional options passed by keyword, and options that weren't declared.
    # Values already present came from positional arguments, which take precedence.
    def _opt_absorb(extra)
      ivars = self.class._opt_ivars
      extra.each do |key, value|
        if @options
          @options[key] = value unless @options.key?(key)
        elsif (ivar = ivars[key])
          instance_variable_set(ivar, value) unless instance_variable_defined?(ivar)
        else
          @options = _opt_materialize
          @options[key] = value
        end
      end
    end

    def assign_arguments(args)
      self.class.expected_arguments.each_with_index do |key, i|
        options[key] = args[i] if args.length > i
      end
    end

    def with_init_callbacks(&init_block)
      callbacks = self.class.all_callbacks
      return yield if callbacks.nil? || callbacks.empty?

      around, before, after = [:around_init, :before_init, :init].map do |type|
        callbacks.fetch(type) { [] }
      end

      if around.any?
        init = proc { run_befores_and_afters(before, after, &init_block) }
        init = around.reduce(init) do |chain, callback|
          proc { run_callback(callback, &chain) }
        end
        instance_exec(&init)
      else
        run_befores_and_afters(before, after, &init_block)
      end
    end

    def run_befores_and_afters(before, after)
      before.each { |cb| run_callback(cb) }
      yield
      after.each { |cb| run_callback(cb) }
    end

    def run_callback(callback, &to_yield)
      case callback
      when Symbol, String
        send(callback, &to_yield)
      when Proc
        instance_exec(to_yield, &callback)
      end
    end
  end
end
