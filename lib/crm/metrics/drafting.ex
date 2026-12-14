defmodule Crm.Metrics.Drafting do
  @moduledoc "Optional advisory transport. Only the reviewed JSON body crosses this boundary."
  @doc "Check eligibility and call the authorization callback immediately before sending. Return untrusted JSON or fail closed."
  @callback suggest(binary(), (-> boolean())) :: {:ok, binary()} | :unavailable
  @spec current() :: module()
  def current, do: Application.get_env(:crm, __MODULE__, Crm.Metrics.DraftingImpl)
end

defmodule Crm.Metrics.DraftingImpl do
  @moduledoc "Azure-only OpenRouter transport with per-request retention and spend checks."
  @behaviour Crm.Metrics.Drafting
  alias Crm.Metrics.Proposal
  @model "openai/gpt-6.1-terra"

  @spec body(map()) :: binary()
  def body(prompt) do
    Jason.encode!(%{
      model: @model,
      max_completion_tokens: 1024,
      stream: false,
      provider: %{
        only: ["azure"],
        allow_fallbacks: false,
        require_parameters: true,
        zdr: true,
        data_collection: "deny"
      },
      messages: [%{role: "user", content: Jason.encode!(prompt)}],
      response_format: %{
        type: "json_schema",
        json_schema: %{name: "monthly_rule", strict: true, schema: Proposal.schema()}
      }
    })
  end

  @spec configured?(keyword()) :: boolean()
  def configured?(opts) do
    key = opts[:key]

    opts[:enabled] == true and is_binary(key) and byte_size(key) > 0 and
      not String.contains?(key, [" ", "\t", "\r", "\n"])
  end

  @impl true
  @spec suggest(binary(), (-> boolean())) :: {:ok, binary()} | :unavailable
  def suggest(body, authorize) do
    suggest(body, authorize, Application.get_env(:crm, __MODULE__, []))
  end

  @spec suggest(binary(), (-> boolean()), keyword()) :: {:ok, binary()} | :unavailable
  def suggest(body, authorize, opts) do
    with true <- configured?(opts),
         true <- reviewed_body?(body),
         %{"data" => endpoints} when is_list(endpoints) <-
           request(opts, "/endpoints/zdr", nil, 8_000_000),
         true <- eligible?(endpoints),
         %{
           "data" => %{
             "is_management_key" => false,
             "is_provisioning_key" => false,
             "limit" => cap,
             "limit_reset" => "monthly",
             "limit_remaining" => remaining,
             "include_byok_in_limit" => true
           }
         }
         when cap == 10 and is_number(remaining) and remaining > 0 and remaining <= 10 <-
           request(opts, "/key", nil, 16384),
         true <- authorize.(),
         %{
           "model" => @model,
           "choices" => [%{"finish_reason" => "stop", "message" => %{"content" => content} = msg}]
         } = result
         when is_binary(content) and byte_size(content) <= 4096 <-
           request(opts, "/chat/completions", body, 32768),
         true <- not Map.has_key?(result, "provider") or result["provider"] == "Azure",
         nil <- result["error"],
         nil <- msg["refusal"],
         nil <- msg["tool_calls"] do
      {:ok, content}
    else
      _ -> :unavailable
    end
  rescue
    _ -> :unavailable
  catch
    _, _ -> :unavailable
  end

  defp reviewed_body?(bytes) do
    with %{"messages" => [%{"content" => content}]} <- Proposal.decode(bytes),
         %{"description" => description, "aliases" => aliases} = prompt <-
           Proposal.decode(content),
         true <- Proposal.valid_prompt?(prompt) do
      bytes == body(%{Proposal.prompt(description, %{}) | aliases: aliases})
    else
      _ -> false
    end
  end

  defp eligible?(endpoints) do
    routes =
      Enum.filter(
        endpoints,
        &(&1["model_id"] == @model and (&1["provider_name"] == "Azure" or &1["tag"] == "azure"))
      )

    routes != [] and
      Enum.all?(routes, fn
        %{
          "provider_name" => "Azure",
          "tag" => "azure",
          "safety_retention" => false,
          "status" => 0,
          "supported_parameters" => p
        }
        when is_list(p) ->
          "structured_outputs" in p and "response_format" in p and "max_completion_tokens" in p

        _ ->
          false
      end)
  end

  defp request(opts, path, body, limit) do
    req = opts |> Keyword.get(:req_options, []) |> Req.new() |> EhosContract.Auth.Egress.attach()

    options =
      if body,
        do: [method: :post, body: body, headers: [{"content-type", "application/json"}]],
        else: [method: :get]

    into = fn {:data, chunk}, {request, response} ->
      if byte_size(response.body) + byte_size(chunk) <= limit do
        {:cont, {request, %{response | body: response.body <> chunk}}}
      else
        {:halt, {request, %{response | body: :oversize}}}
      end
    end

    options =
      options ++
        [
          url: "https://openrouter.ai/api/v1" <> path,
          auth: {:bearer, opts[:key]},
          redirect: false,
          retry: false,
          compressed: false,
          decode_body: false,
          into: into,
          receive_timeout: 8000,
          connect_options: [timeout: 3000]
        ]

    with {:ok, %{status: 200, body: bytes}} when is_binary(bytes) <- Req.request(req, options) do
      Proposal.decode(bytes)
    end
  end
end
