defmodule Dragonias.MoxCase do
  use ExUnit.CaseTemplate

  import Mox

  using do
    quote do
      import Mox
    end
  end

  setup :verify_on_exit!
end
