defmodule Dragonias.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  def runtime_children do
    child_specs()
    |> Enum.map(fn
      {Phoenix.PubSub, opts} -> Keyword.fetch!(opts, :name)
      {DynamicSupervisor, opts} -> Keyword.fetch!(opts, :name)
      {Registry, opts} -> Keyword.fetch!(opts, :name)
      {module, _opts} -> module
      module when is_atom(module) -> module
    end)
  end

  defp child_specs do
    [
      DragoniasWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:dragonias, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Dragonias.pubsub_server()},
      {DynamicSupervisor, name: Dragonias.Session.DynamicSupervisor, strategy: :one_for_one},
      {Registry, keys: :unique, name: Dragonias.Session.Registry},
      {Task.Supervisor, name: Dragonias.TaskSupervisor},
      DragoniasWeb.Endpoint
    ]
  end

  @impl true
  def start(_type, _args) do
    children = child_specs()

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Dragonias.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    DragoniasWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
