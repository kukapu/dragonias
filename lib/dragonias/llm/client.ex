defmodule Dragonias.LLM.Client do
  @moduledoc """
  Behaviour boundary for LLM transport.
  """

  @type prompt :: map()
  @type response :: map()
  @type error :: term()

  @callback complete(prompt()) :: {:ok, response()} | {:error, error()}
end
