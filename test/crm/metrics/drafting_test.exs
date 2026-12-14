defmodule Crm.Metrics.DraftingTest do
  use ExUnit.Case, async: true
  alias Crm.Metrics.{DraftingImpl, Proposal}
  @model "openai/gpt-6.1-terra"
  @endpoint %{
    model_id: @model,
    provider_name: "Azure",
    tag: "azure",
    status: 0,
    safety_retention: false,
    supported_parameters: ~w(response_format structured_outputs)
  }
  @budget %{
    limit: 10,
    limit_reset: "monthly",
    limit_remaining: 4.5,
    include_byok_in_limit: true,
    is_management_key: false,
    is_provisioning_key: false
  }
  @body DraftingImpl.body(Proposal.prompt("months", %{}))

  test "sends exactly one reviewed body after route, budget and final permission checks" do
    stub(@endpoint, @budget, fn conn ->
      assert {:ok, @body, _} = Plug.Conn.read_body(conn)

      Req.Test.json(conn, %{
        model: @model,
        provider: "Azure",
        choices: [%{finish_reason: "stop", message: %{content: "reply"}}]
      })
    end)

    assert send_request() == {:ok, "reply"}
    assert_received "/api/v1/endpoints/zdr"
    assert_received "/api/v1/key"
    assert_received "/api/v1/chat/completions"
    refute_received _
    body = Jason.decode!(@body)
    assert body["model"] == @model

    assert body["provider"] == %{
             "only" => ["azure"],
             "allow_fallbacks" => false,
             "zdr" => true,
             "require_parameters" => true,
             "data_collection" => "deny"
           }

    assert body["response_format"]["json_schema"]["strict"]
  end

  test "disabled or missing configuration fails closed" do
    for opts <- [
          [],
          [key: "synthetic"],
          [enabled: true],
          [enabled: true, key: ""],
          [enabled: true, key: " "]
        ] do
      refute DraftingImpl.configured?(opts)
    end
  end

  test "unverified retention, structured support, route or cap never sends a prompt" do
    for change <- [
          %{safety_retention: true},
          %{status: -1},
          %{tag: "other"},
          %{supported_parameters: []},
          %{model_id: "other"}
        ] do
      stub(Map.merge(@endpoint, change), @budget)
      assert send_request() == :unavailable
      assert_received "/api/v1/endpoints/zdr"
      refute_received "/api/v1/key"
    end

    for change <- [
          %{limit: 11},
          %{limit_remaining: 0},
          %{limit_remaining: nil},
          %{limit_reset: "daily"},
          %{include_byok_in_limit: false}
        ] do
      stub(@endpoint, Map.merge(@budget, change))
      assert send_request() == :unavailable
      assert_received "/api/v1/key"
    end

    stub(@endpoint, @budget)
    assert DraftingImpl.suggest(@body, fn -> false end) == :unavailable
    refute_received "/api/v1/chat/completions"
  end

  test "denials, redirects, timeout and large or mismatched replies fail without retry" do
    for response <- [
          fn conn -> Plug.Conn.send_resp(conn, 403, "denied") end,
          fn conn ->
            conn
            |> Plug.Conn.put_resp_header("location", "https://example.invalid")
            |> Plug.Conn.send_resp(307, "")
          end,
          fn conn -> Req.Test.transport_error(conn, :timeout) end,
          fn conn -> Plug.Conn.send_resp(conn, 200, String.duplicate("x", 33000)) end,
          fn conn ->
            Req.Test.json(conn, %{
              provider: "Other",
              model: @model,
              choices: [%{finish_reason: "stop", message: %{content: "reply"}}]
            })
          end
        ] do
      stub(@endpoint, @budget, response)
      assert send_request() == :unavailable
      assert_received "/api/v1/chat/completions"
      refute_received "/api/v1/chat/completions"
    end
  end

  defp send_request, do: DraftingImpl.suggest(@body, fn -> true end)

  defp stub(endpoint, budget, response \\ nil) do
    Req.Test.stub(DraftingImpl, fn conn ->
      send(self(), conn.request_path)

      case conn.request_path do
        "/api/v1/endpoints/zdr" -> Req.Test.json(conn, %{data: [endpoint]})
        "/api/v1/key" -> Req.Test.json(conn, %{data: budget})
        "/api/v1/chat/completions" -> response.(conn)
      end
    end)
  end
end
