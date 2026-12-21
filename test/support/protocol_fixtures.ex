defmodule ExJSON.EncoderTestSupport.PlainStruct do
  @moduledoc false
  defstruct name: "default", count: 0
end

defmodule ExJSON.EncoderTestSupport.CustomValid do
  @moduledoc false
  defstruct value: nil

  defimpl ExJSON.Encoder do
    def encode(%{value: v}), do: {:ok, "{\"custom\":#{v}}"}
    def typeof(_), do: :object
  end
end

defmodule ExJSON.EncoderTestSupport.CustomInvalidUtf8 do
  @moduledoc false
  defstruct []

  defimpl ExJSON.Encoder do
    def encode(_), do: {:ok, <<0xFF>>}
    def typeof(_), do: :string
  end
end

defmodule ExJSON.EncoderTestSupport.CustomError do
  @moduledoc false
  defstruct reason: :custom_encoder_error

  defimpl ExJSON.Encoder do
    def encode(%{reason: reason}), do: {:error, reason}
    def typeof(_), do: :object
  end
end

defmodule ExJSON.EncoderTestSupport.CustomUnexpected do
  @moduledoc false
  defstruct return_value: :not_a_result_tuple

  defimpl ExJSON.Encoder do
    def encode(%{return_value: value}), do: value
    def typeof(_), do: :object
  end
end

defmodule ExJSON.DecoderTestSupport.CustomOk do
  @moduledoc false
  defstruct value: :decoded_custom

  defimpl ExJSON.Decoder do
    def decode(%{value: value}), do: {:ok, value}
  end
end

defmodule ExJSON.DecoderTestSupport.CustomUnknownError do
  @moduledoc false
  defstruct reason: :custom_failure

  defimpl ExJSON.Decoder do
    def decode(%{reason: reason}), do: {:error, reason}
  end
end

defmodule ExJSON.EncoderTestSupport.DerivedAll do
  @moduledoc false
  @derive ExJSON.Encoder
  defstruct [:id, :name, :inserted_at]
end

defmodule ExJSON.EncoderTestSupport.DerivedOnly do
  @moduledoc false
  @derive {ExJSON.Encoder, only: [:name, :id]}
  defstruct [:id, :name, :secret]
end

defmodule ExJSON.EncoderTestSupport.DerivedExcept do
  @moduledoc false
  @derive {ExJSON.Encoder, except: [:secret, :internal]}
  defstruct [:id, :name, :secret, :internal]
end

defmodule ExJSON.EncoderTestSupport.DerivedEmpty do
  @moduledoc false
  @derive {ExJSON.Encoder, only: []}
  defstruct [:secret]
end

defmodule ExJSON.EncoderTestSupport.DerivedSpecialKeys do
  @moduledoc false
  @derive ExJSON.Encoder
  defstruct [:"a/b", :"x<y", :café, :_]
end

defmodule ExJSON.EncoderTestSupport.ExternalStruct do
  @moduledoc false
  defstruct [:label, :hidden]
end

require Protocol
Protocol.derive(ExJSON.Encoder, ExJSON.EncoderTestSupport.ExternalStruct, only: [:label])
