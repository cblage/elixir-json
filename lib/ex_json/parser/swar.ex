defmodule ExJSON.Parser.SWAR do
  @moduledoc false

  # Compile-time-expanded total-`case` SWAR hit dispatchers avoid implicit `badmatch`
  # clauses so BEAM keeps match-context reuse (`bs_start_match4=[:resume]`) with zero
  # `bs_get_tail` allocations on live jump paths.

  defmacro skip_hit(bin, bits, fun, orig, start, len, extra) do
    after_hit = Macro.unique_var(:after_hit, __CALLER__.module)
    call = {fun, [], [after_hit, orig, start, len | extra]}

    quote do
      case unquote(bin) do
        <<_::unquote(bits), unquote(after_hit)::binary>> -> unquote(call)
        _ -> throw(:unexpected_end_of_buffer)
      end
    end
  end

  defmacro dispatch_hit(bin, ok, fun, orig, start, len, extra) do
    quote do
      if unquote(ok) < 0x80808080000000 do
        dispatch_hit_lo(
          unquote(bin),
          unquote(ok),
          unquote(fun),
          unquote(orig),
          unquote(start),
          unquote(len),
          unquote(extra)
        )
      else
        dispatch_hit_hi(
          unquote(bin),
          unquote(ok),
          unquote(fun),
          unquote(orig),
          unquote(start),
          unquote(len),
          unquote(extra)
        )
      end
    end
  end

  defmacro dispatch_hit_lo(bin, ok, fun, orig, start, len, extra) do
    quote do
      cond do
        unquote(ok) < 0x80000000000000 ->
          skip_hit(
            unquote(bin),
            8,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len),
            unquote(extra)
          )

        unquote(ok) < 0x80800000000000 ->
          skip_hit(
            unquote(bin),
            16,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 1,
            unquote(extra)
          )

        unquote(ok) < 0x80808000000000 ->
          skip_hit(
            unquote(bin),
            24,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 2,
            unquote(extra)
          )

        true ->
          skip_hit(
            unquote(bin),
            32,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 3,
            unquote(extra)
          )
      end
    end
  end

  defmacro dispatch_hit_hi(bin, ok, fun, orig, start, len, extra) do
    quote do
      cond do
        unquote(ok) < 0x80808080800000 ->
          skip_hit(
            unquote(bin),
            40,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 4,
            unquote(extra)
          )

        unquote(ok) < 0x80808080808000 ->
          skip_hit(
            unquote(bin),
            48,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 5,
            unquote(extra)
          )

        true ->
          skip_hit(
            unquote(bin),
            56,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 6,
            unquote(extra)
          )
      end
    end
  end
end
