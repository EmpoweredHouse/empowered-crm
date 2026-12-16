defmodule Crm.Explanations.Runtime do
  @moduledoc "The node's UTC clock and dedicated explanation key ring."
  @doc "Read the clock and runtime settings together. Missing settings disable issuance."
  @callback settings() :: {DateTime.t(), keyword()}
  @spec current() :: module()
  def current, do: Application.get_env(:crm, __MODULE__, Crm.Explanations.RuntimeImpl)
end

defmodule Crm.Explanations.RuntimeImpl do
  @moduledoc false
  @behaviour Crm.Explanations.Runtime
  @impl true
  def settings, do: {EhosContract.Clock.now(), Application.get_env(:crm, :explanation_keys, [])}
end

defmodule Crm.Explanations.Reference do
  @moduledoc "Versioned, installation-bound locators. A cursor authenticates the exact parent ciphertext."
  alias Crm.Explanations.Runtime
  @spec runtime() :: map() | nil
  def runtime do
    {now, opts} = Runtime.current().settings()

    with true <- opts[:redacted] == true,
         installation when byte_size(installation) in 1..128 <- opts[:installation],
         raw when is_binary(raw) <- opts[:keys],
         entries = String.split(raw, ","),
         keys = Map.new(entries, &parse/1),
         true <-
           length(entries) == map_size(keys) and
             map_size(keys) == MapSet.size(MapSet.new(Map.values(keys))),
         true <- Map.has_key?(keys, opts[:issuer]) do
      %{now: now, installation: installation, issuer: opts[:issuer], keys: keys}
    else
      _ -> nil
    end
  catch
    :invalid -> nil
  end

  defp parse(entry) do
    with [id, key] <- String.split(entry, ":"),
         true <- Regex.match?(~r/\A[A-Za-z0-9_-]{1,32}\z/, id),
         {:ok, bytes} when byte_size(bytes) == 32 <- Base.decode64(key) do
      {id, bytes}
    else
      _ -> throw(:invalid)
    end
  end

  @spec digest(term()) :: binary()
  def digest(data),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary({1, data}, [:deterministic]))
      |> Base.url_encode64(padding: false)

  @spec seal(map(), term(), term()) :: binary()
  def seal(r, scope, data) do
    nonce = :crypto.strong_rand_bytes(12)

    {cipher, tag} =
      :crypto.crypto_one_time_aead(
        :aes_256_gcm,
        r.keys[r.issuer],
        nonce,
        Jason.encode!(data),
        aad(r, r.issuer, scope),
        true
      )

    "1." <> r.issuer <> "." <> Base.url_encode64(nonce <> tag <> cipher, padding: false)
  end

  defp aad(r, id, scope), do: digest({:crm_explanation, r.installation, id, scope})

  @spec open(map(), term(), binary()) :: term()
  def open(r, scope, token) when byte_size(token) <= 2048 do
    with ["1", id, raw] <- String.split(token, "."),
         key when is_binary(key) <- r.keys[id],
         {:ok, <<nonce::binary-12, tag::binary-16, cipher::binary>> = bytes} <-
           Base.url_decode64(raw, padding: false),
         true <- Base.url_encode64(bytes, padding: false) == raw,
         json when is_binary(json) <-
           :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             key,
             nonce,
             cipher,
             aad(r, id, scope),
             tag,
             false
           ),
         {:ok, data} <- Jason.decode(json),
         do: data,
         else: (_ -> nil)
  end

  def open(_, _, _), do: nil
end
