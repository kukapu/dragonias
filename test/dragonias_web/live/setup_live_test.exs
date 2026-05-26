defmodule DragoniasWeb.SetupLiveTest do
  use DragoniasWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    previous_client = Application.get_env(:dragonias, :llm_client)
    Application.put_env(:dragonias, :llm_client, Dragonias.Test.StaticLLMClient)

    on_exit(fn -> Application.put_env(:dragonias, :llm_client, previous_client) end)

    :ok
  end

  describe "setup live view" do
    test "renders the setup form with all required fields" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      # Form container exists
      assert has_element?(view, "#session-setup-form")

      # Scenario select
      assert has_element?(view, "#session-setup-form select[name='setup[scenario]']")

      # DM personality field
      assert has_element?(view, "#session-setup-form textarea[name='setup[dm_personality]']")

      # Optional human-controlled character selector
      assert has_element?(view, "#setup-human-player-select[name='setup[human_player_index]']")

      # At least 2 player character slots by default
      assert has_element?(view, "[name='setup[players][0][name]']")
      assert has_element?(view, "[name='setup[players][0][role]']")
      assert has_element?(view, "[name='setup[players][0][description]']")
      assert has_element?(view, "[name='setup[players][1][name]']")
      assert has_element?(view, "[name='setup[players][1][role]']")
      assert has_element?(view, "[name='setup[players][1][description]']")

      # Start button
      assert has_element?(view, "#session-setup-form button[type='submit']")
    end

    test "submit valid config redirects to session page" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      valid_params = %{
        "scenario" => "Dungeon Crawl",
        "dm_personality" => "A grumpy dwarf with a heart of gold",
        "players" => %{
          "0" => %{
            "name" => "Aragorn",
            "role" => "Ranger",
            "description" => "Exiled heir who hides his doubts behind quiet resolve"
          },
          "1" => %{
            "name" => "Gandalf",
            "role" => "Wizard",
            "description" => "Ancient wanderer with dry humor and a burden of secrets"
          }
        }
      }

      result =
        view
        |> form("#session-setup-form", setup: valid_params)
        |> render_submit()

      # Should redirect to /sessions/:session_id
      assert {:error, redirect} = result
      assert {:live_redirect, %{to: to}} = redirect
      assert to =~ "/sessions/"

      # Extract session_id from redirect path
      session_id = String.replace_prefix(to, "/sessions/", "")

      # Director should be registered in the Registry
      assert [{pid, _}] = Registry.lookup(Dragonias.Session.Registry, session_id)
      :ok = Dragonias.Session.Director.stop_loop(pid)
    end

    test "submit with empty DM personality shows error" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      invalid_params = %{
        "scenario" => "Dungeon Crawl",
        "dm_personality" => "",
        "players" => %{
          "0" => %{
            "name" => "Aragorn",
            "role" => "Ranger",
            "description" => "Exiled heir who avoids the crown"
          },
          "1" => %{
            "name" => "Gandalf",
            "role" => "Wizard",
            "description" => "Old wizard who tests others with riddles"
          }
        }
      }

      html =
        view
        |> form("#session-setup-form", setup: invalid_params)
        |> render_submit()

      # Should show error, not redirect
      assert html =~ "DM personality"
      refute html =~ "redirect"
    end

    test "submit with empty scenario shows error" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      invalid_params = %{
        "scenario" => "",
        "dm_personality" => "A grumpy dwarf",
        "players" => %{
          "0" => %{
            "name" => "Aragorn",
            "role" => "Ranger",
            "description" => "Exiled heir who avoids the crown"
          },
          "1" => %{
            "name" => "Gandalf",
            "role" => "Wizard",
            "description" => "Old wizard who tests others with riddles"
          }
        }
      }

      html =
        view
        |> form("#session-setup-form", setup: invalid_params)
        |> render_submit()

      assert html =~ "scenario"
      refute html =~ "redirect"
    end

    test "submit with 1 player and 1 empty slot succeeds" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      params = %{
        "scenario" => "Dungeon Crawl",
        "dm_personality" => "A grumpy dwarf",
        "players" => %{
          "0" => %{
            "name" => "Aragorn",
            "role" => "Ranger",
            "description" => "Exiled heir who avoids the crown"
          }
        }
      }

      result =
        view
        |> form("#session-setup-form", setup: params)
        |> render_submit()

      assert {:error, redirect} = result
      assert {:live_redirect, %{to: to}} = redirect
      assert to =~ "/sessions/"

      session_id = String.replace_prefix(to, "/sessions/", "")
      assert [{pid, _}] = Registry.lookup(Dragonias.Session.Registry, session_id)
      :ok = Dragonias.Session.Director.stop_loop(pid)
    end

    test "submit with empty player name shows error" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      invalid_params = %{
        "scenario" => "Dungeon Crawl",
        "dm_personality" => "A grumpy dwarf",
        "players" => %{
          "0" => %{"name" => "", "role" => "Ranger", "description" => "Quiet hunter"},
          "1" => %{
            "name" => "Gandalf",
            "role" => "Wizard",
            "description" => "Old wizard who tests others with riddles"
          }
        }
      }

      html =
        view
        |> form("#session-setup-form", setup: invalid_params)
        |> render_submit()

      assert html =~ "name"
      refute html =~ "redirect"
    end

    test "submit with empty player role shows error" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      invalid_params = %{
        "scenario" => "Dungeon Crawl",
        "dm_personality" => "A grumpy dwarf",
        "players" => %{
          "0" => %{"name" => "Aragorn", "role" => "", "description" => "Quiet hunter"},
          "1" => %{
            "name" => "Gandalf",
            "role" => "Wizard",
            "description" => "Old wizard who tests others with riddles"
          }
        }
      }

      html =
        view
        |> form("#session-setup-form", setup: invalid_params)
        |> render_submit()

      assert html =~ "role"
      refute html =~ "redirect"
    end

    test "submit with empty player description shows error" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      invalid_params = %{
        "scenario" => "Dungeon Crawl",
        "dm_personality" => "A grumpy dwarf",
        "players" => %{
          "0" => %{"name" => "Aragorn", "role" => "Ranger", "description" => ""},
          "1" => %{
            "name" => "Gandalf",
            "role" => "Wizard",
            "description" => "Old wizard who tests others with riddles"
          }
        }
      }

      html =
        view
        |> form("#session-setup-form", setup: invalid_params)
        |> render_submit()

      assert html =~ "description"
      refute html =~ "redirect"
    end

    test "can add up to 4 player characters" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      # Should have an "add player" button
      assert has_element?(view, "#add-player-btn")

      # Add a 3rd player
      view
      |> element("#add-player-btn")
      |> render_click()

      assert has_element?(view, "[name='setup[players][2][name]']")
      assert has_element?(view, "[name='setup[players][2][role]']")
      assert has_element?(view, "[name='setup[players][2][description]']")

      # Add a 4th player
      view
      |> element("#add-player-btn")
      |> render_click()

      assert has_element?(view, "[name='setup[players][3][name]']")
      assert has_element?(view, "[name='setup[players][3][role]']")
      assert has_element?(view, "[name='setup[players][3][description]']")
    end

    test "cannot add more than 4 player characters" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      # Add 3rd and 4th players
      view |> element("#add-player-btn") |> render_click()
      view |> element("#add-player-btn") |> render_click()

      # No more add button at max
      refute has_element?(view, "#add-player-btn")
    end

    test "can remove a player character (keeping minimum 2)" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      # Add a 3rd player
      view |> element("#add-player-btn") |> render_click()

      # Should have remove buttons for players
      assert has_element?(view, ".remove-player-btn")

      # Remove the 3rd player
      _html = view |> element(".remove-player-btn[data-index='2']") |> render_click()

      refute has_element?(view, "[name='setup[players][2][name]']")
    end

    test "can randomize all visible setup fields with coherent defaults" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      view |> element("#add-player-btn") |> render_click()

      html =
        view
        |> element("#randomize-setup-btn")
        |> render_click()

      assert html =~ "selected=\"\""
      assert has_element?(view, "#setup-dm-personality")
      assert has_element?(view, "#setup-players-0-name[value]")
      assert has_element?(view, "#setup-players-1-name[value]")
      assert has_element?(view, "#setup-players-2-name[value]")

      assert Enum.any?(
               [
                 "cracked lucky coin",
                 "runaway academy prodigy",
                 "Polite thief",
                 "faith was shaken",
                 "burned sacred grove",
                 "collecting heroic songs"
               ],
               &String.contains?(html, &1)
             )
    end
  end

  describe "setup live view — valid submission registers Director" do
    test "session config is passed through to Director" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/new")

      # Add a 3rd player slot first
      view |> element("#add-player-btn") |> render_click()

      valid_params = %{
        "scenario" => "Dragon's Lair",
        "dm_personality" => "Ancient and wise",
        "human_player_index" => "2",
        "players" => %{
          "0" => %{
            "name" => "Boromir",
            "role" => "Fighter",
            "description" => "Proud noble carrying the pressure of a failing city"
          },
          "1" => %{
            "name" => "Legolas",
            "role" => "Ranger",
            "description" => "Detached elf learning to trust mortal companions"
          },
          "2" => %{
            "name" => "Frodo",
            "role" => "Rogue",
            "description" => "Small and frightened, but stubbornly merciful"
          }
        }
      }

      result =
        view
        |> form("#session-setup-form", setup: valid_params)
        |> render_submit()

      assert {:error, redirect} = result
      assert {:live_redirect, %{to: to}} = redirect
      session_id = String.replace_prefix(to, "/sessions/", "")

      # Director should be registered
      assert [{director_pid, _}] = Registry.lookup(Dragonias.Session.Registry, session_id)
      assert is_pid(director_pid)

      assert Dragonias.Session.Director.human_input_status(director_pid).human_player_id ==
               "player-2"

      :ok = Dragonias.Session.Director.stop_loop(director_pid)
    end
  end

  defp conn do
    Phoenix.ConnTest.build_conn()
  end
end
