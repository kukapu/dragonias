defmodule Dragonias.ApplicationTest do
  use DragoniasWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "runtime children declare PubSub and endpoint" do
    child_names = Dragonias.Application.runtime_children()

    assert Dragonias.PubSub in child_names
    assert DragoniasWeb.Endpoint in child_names
  end

  test "runtime children include DynamicSupervisor and Registry before Endpoint" do
    child_names = Dragonias.Application.runtime_children()

    assert Dragonias.Session.DynamicSupervisor in child_names
    assert Dragonias.Session.Registry in child_names

    # Both must appear before Endpoint
    dynamic_index = Enum.find_index(child_names, &(&1 == Dragonias.Session.DynamicSupervisor))
    registry_index = Enum.find_index(child_names, &(&1 == Dragonias.Session.Registry))
    endpoint_index = Enum.find_index(child_names, &(&1 == DragoniasWeb.Endpoint))

    assert dynamic_index < endpoint_index
    assert registry_index < endpoint_index
  end

  test "configured PubSub server is reachable" do
    assert Dragonias.pubsub_server() == Dragonias.PubSub
    assert is_pid(Process.whereis(Dragonias.PubSub))
  end

  test "home route boots a LiveView", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#home-title")
  end
end
