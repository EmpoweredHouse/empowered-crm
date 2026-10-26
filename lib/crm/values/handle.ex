defmodule Crm.Values.Handle do
  @moduledoc """
  What every blocklisted handle keeps, as Twenty's blocklist does: an email address, or a domain
  written `@domain`, which also covers its subdomains.
  """

  use Crm.Domain, value: :handle

  @impl true
  def email_or_domain(handle), do: String.match?(handle, ~r/\A[^@\s]*@[^@\s]+\.[^@\s]+\z/)
end
