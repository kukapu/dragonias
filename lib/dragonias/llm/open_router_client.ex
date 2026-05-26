defmodule Dragonias.LLM.OpenRouterClient do
  @moduledoc """
  Req-backed OpenRouter client implementing the Dragonias.LLM.Client behaviour.

  This module translates prompt maps into Req requests targeting the OpenRouter
  chat completions endpoint and parses responses back into typed results.

  Configuration:
    - `:open_router_api_key` — API key (or pass `api_key` in the prompt map)
  """

  @behaviour Dragonias.LLM.Client

  @open_router_url "https://openrouter.ai/api/v1/chat/completions"

  require Logger

  @impl true
  def complete(prompt) do
    api_key = resolve_api_key(prompt)
    prompt_without_key = Map.drop(prompt, [:api_key])

    Logger.info(
      "[OpenRouter] Sending request — model: #{prompt_without_key[:model]}, messages: #{length(prompt_without_key[:messages] || [])}"
    )

    case Req.post(
           url: @open_router_url,
           json: prompt_without_key,
           headers: [
             {"authorization", "Bearer #{api_key}"}
           ]
         ) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        choices = Map.get(body, "choices", [])
        content = get_in(body, ["choices", Access.at(0), "message", "content"])

        Logger.info(
          "[OpenRouter] Response 200 — choices: #{length(choices)}, content_type: #{if is_nil(content), do: "nil", else: if(is_binary(content), do: "string(#{String.length(content)} chars)", else: "map")}"
        )

        Logger.debug("[OpenRouter] Response body keys: #{inspect(Map.keys(body))}")
        parse_response(body)

      {:ok, %Req.Response{status: status, body: body}} ->
        Logger.error("[OpenRouter] HTTP #{status} — body: #{inspect(body)}")
        {:error, %{reason: :http_error, status: status, body: body}}

      {:error, exception} ->
        Logger.error("[OpenRouter] Request failed: #{inspect(exception)}")
        parse_error(exception)
    end
  end

  @doc """
  Builds a Req request struct from a prompt map for inspection/testing.
  """
  def build_request(prompt) when is_map(prompt) do
    api_key = resolve_api_key(prompt)
    prompt_without_key = Map.drop(prompt, [:api_key])

    req = Req.new(url: @open_router_url, method: :post)

    req
    |> Req.Request.put_header("content-type", "application/json")
    |> Req.Request.put_header("authorization", "Bearer #{api_key}")
    |> Map.put(:body, Jason.encode!(prompt_without_key))
  end

  @doc """
  Parses an OpenRouter response body, extracting the first choice's message content.
  Attempts JSON decode; falls back to returning the raw content string.
  """
  def parse_response(%{"choices" => [%{"message" => %{"content" => content}} | _]})
      when is_binary(content) do
    case Jason.decode(content) do
      {:ok, parsed} -> {:ok, parsed}
      {:error, _} -> {:ok, content}
    end
  end

  def parse_response(%{"choices" => [%{"message" => %{"content" => nil}} | _]}) do
    {:error, %{reason: :empty_content}}
  end

  def parse_response(body) when is_map(body) do
    {:error, %{reason: :unexpected_response_format, body: body}}
  end

  @doc """
  Normalizes a Req error into a tagged error tuple.
  """
  def parse_error(%{reason: reason} = error) do
    {:error, %{reason: reason, detail: error}}
  end

  def parse_error(error) do
    {:error, %{reason: :unknown, detail: error}}
  end

  defp resolve_api_key(prompt) do
    key =
      Map.get(prompt, :api_key) ||
        Application.get_env(:dragonias, :open_router_api_key) ||
        System.get_env("OPEN_ROUTER_API_KEY") ||
        ""

    if key == "" or is_nil(key) do
      require Logger
      Logger.error("OpenRouter API key is empty! Set OPEN_ROUTER_API_KEY env var.")
    end

    key
  end
end
