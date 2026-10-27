defmodule Crm.Import.Ids do
  @moduledoc """
  The ids the imports give what they record, derived rather than drawn, so a second run over the
  same mail or calendar records nothing twice: an email's, a thread's and a meeting's from the
  account and the provider's own id, and a correspondent's from their handle in lower case, so
  one address is one correspondent whichever account saw it.
  """

  @doc "The id of the provider's item `provider_id` of `kind`, within the account."
  @spec of(String.t(), String.t(), String.t()) :: String.t()
  def of(kind, account_id, provider_id), do: uuid("#{kind}:#{account_id}:#{provider_id}")

  @doc "The correspondent a handle belongs to."
  @spec correspondent(String.t()) :: String.t()
  def correspondent(handle), do: uuid("correspondent:" <> String.downcase(String.trim(handle)))

  defp uuid(text) do
    <<a::binary-8, b::binary-4, c::binary-4, d::binary-4, e::binary-12, _::binary>> =
      Base.encode16(:crypto.hash(:sha256, text), case: :lower)

    Enum.join([a, b, c, d, e], "-")
  end
end
