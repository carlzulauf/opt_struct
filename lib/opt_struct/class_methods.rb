module OptStruct
  module ClassMethods
    def inherited(subclass)
      # intersection of defined vars and the ones we care about
      (instance_variables & OptStruct::CLASS_IVARS).each do |ivar|
        # copy each to the child class
        value =
          case ivar
          when :@_callbacks # Hash that we need to duplicate deeper
            instance_variable_get(ivar).transform_values(&:dup)
          else
            instance_variable_get(ivar).dup
          end
        subclass.send(:instance_variable_set, ivar, value)
      end
      super(subclass)
      subclass.send(:_opt_install_initializer)
    end

    def defined_keys
      @defined_keys ||= []
    end

    def required_keys
      @required_keys ||= []
    end

    def expected_arguments
      @expected_arguments ||= []
    end

    def defaults
      @defaults ||= {}
    end

    def required(*keys, **options)
      required_keys.concat keys
      option_accessor *keys, **options
      _opt_reset_initializer
    end

    # Options are stored in instance variables until #options is first called,
    # after which the options Hash holds them instead.
    def option_reader(*keys, **opts)
      keys.each do |key|
        if OptStruct::Initializer.simple_key?(key)
          class_eval <<~RUBY, __FILE__, __LINE__ + 1
            def #{key}
              @options ? @options[:#{key}] : #{_opt_ivar(key)}
            end
          RUBY
        else
          define_method(key) { options[key] }
        end
        private key if opts[:private]
      end
    end

    def option_writer(*keys, **opts)
      keys.each do |key|
        meth = "#{key}=".to_sym
        if OptStruct::Initializer.simple_key?(key)
          class_eval <<~RUBY, __FILE__, __LINE__ + 1
            def #{meth}(value)
              @options ? @options[:#{key}] = value : #{_opt_ivar(key)} = value
            end
          RUBY
        else
          define_method(meth) { |value| options[key] = value }
        end
        private meth if opts[:private]
      end
    end

    def option_accessor(*keys, **options)
      check_reserved_words(keys)
      defined_keys.concat keys
      option_reader *keys, **options
      option_writer *keys, **options
      _opt_reset_initializer
    end

    def option(key, default = OptStruct::DEFAULT, required: false, **options)
      default = options[:default] if options.key?(:default)
      defaults[key] = default unless default == OptStruct::DEFAULT
      required_keys << key if required
      option_accessor key, **options
    end

    def options(*keys, **keys_defaults)
      option_accessor *keys if keys.any?
      if keys_defaults.any?
        defaults.merge!(keys_defaults)
        option_accessor *(keys_defaults.keys - expected_arguments)
        _opt_reset_initializer
      end
    end

    def expect_arguments(*arguments)
      required(*arguments)
      expected_arguments.concat(arguments)
      _opt_reset_initializer
    end
    alias_method :expect_argument, :expect_arguments

    def init(meth = nil, &blk)
      add_callback(:init, meth || blk)
    end
    alias_method :after_init, :init

    def before_init(meth = nil, &blk)
      add_callback(:before_init, meth || blk)
    end

    def around_init(meth = nil, &blk)
      add_callback(:around_init, meth || blk)
    end

    def add_callback(name, callback)
      @_callbacks ||= {}
      @_callbacks[name] ||= []
      @_callbacks[name] << callback
      _opt_reset_initializer
    end

    def all_callbacks
      @_callbacks
    end

    # Instance variable used to store each option, keyed by option name
    def _opt_ivars
      @_opt_ivars ||= {}
    end

    private

    def _opt_ivar(key)
      _opt_ivars[key] ||= OptStruct::Initializer.ivar_for(key)
    end

    def _opt_install_initializer
      return if @_opt_initializer
      @_opt_initializer = OptStruct::Initializer.new(self)
      include @_opt_initializer
    end

    def _opt_reset_initializer
      @_opt_initializer&.reset!
    end

    def check_reserved_words(words)
      Array(words).each do |word|
        if OptStruct::RESERVED_WORDS.member?(word)
          raise ArgumentError, "Use of reserved word is not permitted: #{word.inspect}"
        end
      end
    end
  end
end
