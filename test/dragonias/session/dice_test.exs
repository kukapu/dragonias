defmodule Dragonias.Session.DiceTest do
  use ExUnit.Case, async: true

  alias Dragonias.Session.Dice

  test "seeded d20 rolls are deterministic per actor" do
    first = Dice.roll_d20("combat-1", "player-a")
    second = Dice.roll_d20("combat-1", "player-a")
    third = Dice.roll_d20("combat-1", "player-b")

    assert first == second
    assert first in 1..20
    refute first == third
  end

  test "initiative ordering is stable across repeated calculations" do
    actors = ["player-a", "player-b", "player-c"]

    first = Dice.initiative_order(actors, "combat-1")
    second = Dice.initiative_order(actors, "combat-1")

    assert first == second

    assert Enum.map(first, & &1.actor_id) ==
             Enum.sort_by(first, &{-&1.roll, &1.actor_id}) |> Enum.map(& &1.actor_id)
  end

  test "parses composite dice expressions with several die types" do
    assert {:ok, parsed} = Dice.parse_expression("2d6 1d4")
    assert parsed.expression == "2d6+1d4"
    assert parsed.terms == [%{count: 2, sides: 6}, %{count: 1, sides: 4}]

    assert {:ok, parsed_with_modifier} = Dice.parse_expression("1d20 + 3")
    assert parsed_with_modifier.expression == "1d20+3"
    assert parsed_with_modifier.modifier == 3
  end

  test "rolls composite expressions deterministically with salt" do
    assert {:ok, first} = Dice.roll("2d6 1d4", "combat-1", "player-a", "turn-1")
    assert {:ok, second} = Dice.roll("2d6 1d4", "combat-1", "player-a", "turn-1")

    assert first == second
    assert first.expression == "2d6+1d4"
    assert length(first.rolls) == 2
    assert first.total in 3..16
  end

  test "roll requests include modifiers, DCs, and outcomes" do
    request = %{type: "roll", dice: "1d20", reason: "forzar puerta", dc: 12, modifier: 2}

    assert {:ok, result} = Dice.roll_request(request, "seed", "player-a", "turn-1")
    assert result.reason == "forzar puerta"
    assert result.request_modifier == 2
    assert result.dc == 12
    assert result.outcome in [:success, :failure]
    assert result.total in 3..22
  end

  test "dice requests are rejected outside allowed phases" do
    request = %{type: :roll, dice: "1d20", reason: "attack"}

    assert Dice.allowed_request?(:awaiting_action, request)
    refute Dice.allowed_request?(:session_boot, request)
  end

  test "legacy d20 requests remain allowed" do
    request = %{type: :roll_d20, reason: "attack"}

    assert Dice.allowed_request?(:awaiting_action, request)
    assert {:ok, result} = Dice.roll_request(request, "seed", "player-a", "turn-1")
    assert result.expression == "1d20"
  end
end
