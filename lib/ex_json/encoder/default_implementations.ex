defimpl ExJSON.Encoder, for: Tuple do
  @doc """
  Encodes an Elixir tuple into a JSON array
  """
  def encode(term), do: ExJSON.Encoder.Helpers.encode(term)

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :array
end

defimpl ExJSON.Encoder, for: List do
  @doc """
  Encodes an Elixir List into a JSON array
  """
  def encode([]), do: {:ok, "[]"}

  def encode(list) do
    if Keyword.keyword?(list) do
      ExJSON.Encoder.Helpers.dict_encode(list)
    else
      ExJSON.Encoder.Helpers.enum_encode(list)
    end
  end

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof([]), do: :array

  def typeof(list) do
    if Keyword.keyword?(list) do
      :object
    else
      :array
    end
  end
end

defimpl ExJSON.Encoder, for: Integer do
  @doc """
  Converts Elixir Integers into JSON Numbers
  """
  def encode(number), do: {:ok, Integer.to_string(number)}

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :number
end

defimpl ExJSON.Encoder, for: Float do
  @doc """
  Converts Elixir Floats into JSON Numbers
  """
  def encode(number), do: {:ok, :erlang.float_to_binary(number, [:short])}

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :number
end

defimpl ExJSON.Encoder, for: Atom do
  @doc """
  Converts Elixir Atoms into their JSON equivalents
  """
  def encode(nil), do: {:ok, "null"}
  def encode(false), do: {:ok, "false"}
  def encode(true), do: {:ok, "true"}

  def encode(atom) when is_atom(atom),
    do: atom |> Atom.to_string() |> ExJSON.Encoder.Helpers.encode_string()

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(boolean) when is_boolean(boolean), do: :boolean
  def typeof(nil), do: :null
  def typeof(atom) when is_atom(atom), do: :string
end

defimpl ExJSON.Encoder, for: BitString do
  @doc """
  Converts Elixir String into JSON String
  """
  def encode(bitstring) when is_binary(bitstring),
    do: ExJSON.Encoder.Helpers.encode_string(bitstring)

  def encode(_bitstring), do: {:error, :invalid_bitstring}

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :string
end

defimpl ExJSON.Encoder, for: Map do
  @doc """
  Encodes maps into object
  """
  def encode(map), do: map |> ExJSON.Encoder.Helpers.dict_encode()

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :object
end

defimpl ExJSON.Encoder, for: [Date, Time, NaiveDateTime, DateTime] do
  @doc """
  Encodes a calendar struct as an ISO 8601 JSON string
  """
  def encode(value), do: {:ok, <<?", @for.to_iso8601(value)::binary, ?">>}

  @doc """
  Returns :string
  """
  def typeof(_), do: :string
end

if Code.ensure_loaded?(Duration) do
  defimpl ExJSON.Encoder, for: Duration do
    @doc """
    Encodes a Duration struct as an ISO 8601 JSON string
    """
    def encode(value), do: {:ok, <<?", Duration.to_iso8601(value)::binary, ?">>}

    @doc """
    Returns :string
    """
    def typeof(_), do: :string
  end
end

if Code.ensure_loaded?(Decimal) do
  defimpl ExJSON.Encoder, for: Decimal do
    @doc """
    Encodes a Decimal struct as a JSON string
    """
    def encode(value), do: {:ok, <<?", Decimal.to_string(value, :normal)::binary, ?">>}

    @doc """
    Returns :string
    """
    def typeof(_), do: :string
  end
end

defimpl ExJSON.Encoder, for: Any do
  @moduledoc """
  Fallback and `@derive` implementation for encoding structs and other values
  """

  defmacro __deriving__(module, struct, opts) do
    fields = fields_to_encode!(struct, opts)
    build_derived_impls(module, fields)
  end

  @doc """
  Encodes Elixir 1.18+ structs that explicitly implement `JSON.Encoder`, and raises
  `Protocol.UndefinedError` for structs and other terms without an explicit or derived
  `ExJSON.Encoder` (or `JSON.Encoder`) implementation.
  """
  if Code.ensure_loaded?(JSON.Encoder) do
    def encode(%_{} = struct) do
      case JSON.Encoder.impl_for(struct) do
        nil ->
          raise_struct_undefined!(struct)

        _impl ->
          cc = ExJSON.Encoder.Helpers.check_pattern()

          io =
            JSON.Encoder.encode(struct, fn val, _enc ->
              ExJSON.Encoder.Helpers.encode_iodata(val, cc)
            end)

          {:ok, ExJSON.Encoder.Helpers.validate_custom_utf8_iodata!(io)}
      end
    catch
      :throw, {:ex_json_encode_error, reason} -> {:error, reason}
    end
  else
    def encode(%_{} = struct), do: raise_struct_undefined!(struct)
  end

  def encode(value) do
    raise Protocol.UndefinedError,
      protocol: @protocol,
      value: value,
      description: "ExJSON.Encoder protocol must always be explicitly implemented"
  end

  defp raise_struct_undefined!(struct) do
    raise Protocol.UndefinedError,
      protocol: @protocol,
      value: struct,
      description: """
      ExJSON.Encoder protocol must always be explicitly implemented for structs.

      If you own the struct, you can derive the implementation specifying \
      which fields should be encoded to JSON:

          @derive {ExJSON.Encoder, only: [...]}
          defstruct ...

      It is also possible to encode all fields, although this should be \
      used carefully to avoid accidentally leaking private information \
      when new fields are added:

          @derive ExJSON.Encoder
          defstruct ...

      Finally, if you do not own the struct you want to encode to JSON, \
      you may use Protocol.derive/3 placed outside of any module:

          Protocol.derive(ExJSON.Encoder, NameOfTheStruct, only: [...])
          Protocol.derive(ExJSON.Encoder, NameOfTheStruct)
      """
  end

  @doc """
  Fallback method
  """
  def typeof(struct) when is_map(struct), do: :object
  def typeof(_), do: :string

  defp fields_to_encode!(struct, opts) when is_list(opts) do
    validate_derive_opts!(opts)
    fields = Map.keys(struct)
    only = Keyword.get(opts, :only)
    except = Keyword.get(opts, :except)

    cond do
      only != nil and except != nil ->
        raise ArgumentError, "cannot specify both :only and :except when deriving ExJSON.Encoder"

      only != nil ->
        validate_derive_keys!(only, fields, :only)
        validate_unique_keys!(only)
        only

      except != nil ->
        validate_derive_keys!(except, fields, :except)
        fields -- [:__struct__ | except]

      true ->
        fields -- [:__struct__]
    end
  end

  defp fields_to_encode!(_struct, opts) do
    raise ArgumentError,
          "expected keyword list when deriving ExJSON.Encoder, got: #{inspect(opts)}"
  end

  defp validate_derive_opts!(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError,
            "expected keyword list when deriving ExJSON.Encoder, got: #{inspect(opts)}"
    end

    case Keyword.keys(opts) -- [:only, :except] do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "unknown options #{inspect(unknown)} when deriving ExJSON.Encoder (expected :only or :except)"
    end
  end

  defp validate_derive_keys!(keys, fields, opt_name) when is_list(keys) do
    case keys -- fields do
      [] ->
        :ok

      missing ->
        valid = fields -- [:__struct__]

        raise ArgumentError,
              "`#{inspect(opt_name)}` specified keys #{inspect(missing)} that are not defined in defstruct: #{inspect(valid)}"
    end
  end

  defp validate_derive_keys!(keys, _fields, opt_name) do
    raise ArgumentError,
          "expected a list of field atoms for `#{inspect(opt_name)}`, got: #{inspect(keys)}"
  end

  defp validate_unique_keys!(keys) do
    if length(keys) != length(Enum.uniq(keys)) do
      raise ArgumentError, "`:only` contains duplicate keys: #{inspect(keys)}"
    end
  end

  defp build_derived_impls(module, []) do
    quote do
      defimpl ExJSON.Encoder, for: unquote(module) do
        def encode(_struct), do: {:ok, "{}"}
        def typeof(_struct), do: :object
      end

      defimpl ExJSON.Encoder.Iodata, for: unquote(module) do
        def encode_iodata(_struct, _opts), do: "{}"
      end
    end
  end

  defp build_derived_impls(module, fields) do
    kv = Enum.map(fields, &{&1, Macro.unique_var(:field, __MODULE__)})
    cc_var = Macro.unique_var(:cc, __MODULE__)
    opts_var = Macro.unique_var(:opts, __MODULE__)
    default_iodata = build_default_iodata(kv, cc_var)
    opts_iodata = build_opts_iodata(kv, opts_var)
    pretty_fields = Enum.map(kv, fn {field, var} -> {Atom.to_string(field), var} end)

    quote do
      defimpl ExJSON.Encoder, for: unquote(module) do
        def encode(%{unquote_splicing(kv)}) do
          unquote(cc_var) = ExJSON.Encoder.Helpers.check_pattern()
          {:ok, :erlang.iolist_to_binary(unquote(default_iodata))}
        catch
          :throw, {:ex_json_encode_error, reason} -> {:error, reason}
        end

        def typeof(_struct), do: :object
      end

      defimpl ExJSON.Encoder.Iodata, for: unquote(module) do
        def encode_iodata(%{unquote_splicing(kv)}, {:default, unquote(cc_var)}) do
          unquote(default_iodata)
        end

        def encode_iodata(%{unquote_splicing(kv)}, :default) do
          unquote(cc_var) = ExJSON.Encoder.Helpers.check_pattern()
          unquote(default_iodata)
        end

        def encode_iodata(%{unquote_splicing(kv)}, {:pretty, ctx, cfg}) do
          ExJSON.Encoder.Pretty.fields(unquote(pretty_fields), ctx, cfg)
        end

        def encode_iodata(%{unquote_splicing(kv)}, unquote(opts_var)) do
          unquote(opts_iodata)
        end
      end
    end
  end

  defp build_default_iodata(kv, cc_var) do
    kv
    |> Enum.with_index()
    |> Enum.flat_map(fn {{field, var}, idx} ->
      sep = if idx == 0, do: "{", else: ","
      {:ok, encoded_key} = ExJSON.Encoder.Helpers.encode_string(Atom.to_string(field))
      prefix = sep <> encoded_key <> ":"

      [
        prefix,
        quote(do: ExJSON.Encoder.Helpers.encode_iodata(unquote(var), unquote(cc_var)))
      ]
    end)
    |> close_improper_brace()
  end

  defp build_opts_iodata(kv, opts_var) do
    kv
    |> Enum.with_index()
    |> Enum.flat_map(fn {{field, var}, idx} ->
      sep = if idx == 0, do: "{", else: ","
      key_str = Atom.to_string(field)

      key_parts =
        if all_escape_safe_ascii?(key_str) do
          ["#{sep}\"#{key_str}\":"]
        else
          [
            sep,
            quote(do: ExJSON.Encoder.Options.encode_key(unquote(key_str), unquote(opts_var))),
            ?:
          ]
        end

      key_parts ++
        [quote(do: ExJSON.Encoder.Options.encode_value(unquote(var), unquote(opts_var)))]
    end)
    |> close_improper_brace()
  end

  defp close_improper_brace([last]), do: [{:|, [], [last, "}"]}]
  defp close_improper_brace([head | tail]), do: [head | close_improper_brace(tail)]

  defp all_escape_safe_ascii?(<<c, rest::binary>>)
       when c >= 0x20 and c < 0x7F and c != ?" and c != ?\\ and c != ?/ and c != ?<,
       do: all_escape_safe_ascii?(rest)

  defp all_escape_safe_ascii?(<<>>), do: true
  defp all_escape_safe_ascii?(_), do: false
end
