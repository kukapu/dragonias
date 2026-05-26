defmodule DragoniasWeb.HomeLive do
  use DragoniasWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Dragonias")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="flex min-h-[calc(100vh-4rem)] flex-col items-center justify-center gap-8 px-4">
      <div class="text-center space-y-4">
        <h1
          id="home-title"
          class="text-6xl font-bold tracking-tight text-slate-900 dark:text-slate-50"
        >
          Dragon<span class="text-violet-600">ias</span>
        </h1>
        <p class="text-lg text-slate-500 dark:text-slate-400 max-w-md mx-auto">
          AI-powered D&D sessions. The DM drives the story, players take initiative.
        </p>
      </div>

      <.link navigate={~p"/sessions/new"} class="btn btn-primary btn-lg text-base px-8">
        Get Started
      </.link>
    </section>
    """
  end
end
