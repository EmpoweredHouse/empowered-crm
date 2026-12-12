defmodule Crm.Import.GmailTest do
  use ExUnit.Case, async: false

  alias Crm.Import.Gmail

  defp message(id) do
    %{
      "id" => id,
      "threadId" => "thread-" <> id,
      "internalDate" => "1790000000000",
      "labelIds" => ["INBOX"],
      "payload" => %{
        "mimeType" => "text/plain",
        "headers" => [
          %{"name" => "From", "value" => "brian@airbnb.com"},
          %{"name" => "To", "value" => "tim@apple.dev"}
        ],
        "body" => %{"data" => Base.url_encode64("Hi", padding: false)}
      }
    }
  end

  defp ids(messages), do: messages |> Enum.map(& &1.provider_id) |> Enum.sort()

  test "the first run reads every page of the last 30 days" do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)

      case {conn.request_path, conn.query_params["pageToken"]} do
        {"/gmail/v1/users/me/profile", _} ->
          Req.Test.json(conn, %{"historyId" => "100"})

        {"/gmail/v1/users/me/messages", nil} ->
          Req.Test.json(conn, %{"messages" => [%{"id" => "m1"}], "nextPageToken" => "p2"})

        {"/gmail/v1/users/me/messages", "p2"} ->
          Req.Test.json(conn, %{"messages" => [%{"id" => "m2"}]})

        {"/gmail/v1/users/me/messages/" <> id, _} ->
          Req.Test.json(conn, message(id))
      end
    end)

    assert {:ok, messages, "100"} = Gmail.fetch(fn -> {:ok, "token"} end, nil)
    assert ids(messages) == ["m1", "m2"]
  end

  test "a later run reads every page of the history, and goes on from its end" do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      added = &%{"id" => &2, "messagesAdded" => [%{"message" => %{"id" => &1}}]}

      case {conn.request_path, conn.query_params["pageToken"]} do
        {"/gmail/v1/users/me/history", nil} ->
          Req.Test.json(conn, %{
            "historyId" => "105",
            "history" => [added.("m1", "101")],
            "nextPageToken" => "p2"
          })

        {"/gmail/v1/users/me/history", "p2"} ->
          Req.Test.json(conn, %{"historyId" => "105", "history" => [added.("m2", "104")]})

        {"/gmail/v1/users/me/messages/" <> id, _} ->
          Req.Test.json(conn, message(id))
      end
    end)

    assert {:ok, messages, "105"} = Gmail.fetch(fn -> {:ok, "token"} end, "100")
    assert ids(messages) == ["m1", "m2"]
  end
end
