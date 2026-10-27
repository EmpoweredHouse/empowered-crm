defmodule Crm.Import.Filters do
  @moduledoc """
  Twenty's filters on what an import records:

  - **The owner's blocklist**: an email whose sender is blocked, or whose every other participant
    is, and a meeting whose organizer is blocked, are not imported. A handle `@domain` blocks the
    domain and every subdomain of it.
  - **Group addresses** (`noreply@`, `notifications@`, mailing lists), when the account excludes
    group emails.
  - **Private meetings**, when the account excludes them.
  - **Non-professional addresses** (gmail.com, outlook.com…) create no people (`work?/1`).
  """

  @group ~w(noreply no-reply donotreply do-not-reply notifications notification mailer-daemon
            postmaster newsletter news bounce bounces mailer info support marketing)

  @personal ~w(gmail.com googlemail.com outlook.com hotmail.com live.com msn.com yahoo.com
               ymail.com icloud.com me.com mac.com aol.com proton.me protonmail.com gmx.com
               gmx.de web.de mail.ru yandex.com zoho.com fastmail.com hey.com wp.pl o2.pl
               onet.pl interia.pl)

  @doc "Whether `handle` is blocked by any of `blocklist`'s handles."
  @spec blocked?(String.t(), [String.t()]) :: boolean()
  def blocked?(handle, blocklist) do
    handle = String.downcase(handle)
    domain = domain(handle)

    Enum.any?(blocklist, fn
      "@" <> blocked -> domain == blocked or String.ends_with?(domain, "." <> blocked)
      blocked -> handle == String.downcase(blocked)
    end)
  end

  @doc "Whether an email from `sender` to `others` (not the owner) is kept."
  @spec keep_email?(String.t(), [String.t()], [String.t()], boolean(), boolean()) :: boolean()
  def keep_email?(sender, others, blocklist, exclude_group?, list?) do
    not blocked?(sender, blocklist) and
      not (others != [] and Enum.all?(others, &blocked?(&1, blocklist))) and
      not (exclude_group? and (list? or group?(sender)))
  end

  @doc "Whether a meeting organized by `organizer` is kept."
  @spec keep_meeting?(String.t() | nil, [String.t()], boolean(), boolean()) :: boolean()
  def keep_meeting?(organizer, blocklist, private?, exclude_private?) do
    not (organizer && blocked?(organizer, blocklist)) and not (private? and exclude_private?)
  end

  @doc "Whether `handle` is a group's or a machine's address rather than a person's."
  @spec group?(String.t()) :: boolean()
  def group?(handle) do
    local = handle |> String.downcase() |> String.split("@") |> hd()
    local in @group or String.starts_with?(local, ["noreply", "no-reply", "notifications"])
  end

  @doc "Whether `handle` is a work address: not a group's, not at a personal mail provider."
  @spec work?(String.t()) :: boolean()
  def work?(handle), do: not group?(handle) and domain(handle) not in @personal

  @doc "The domain of a handle, in lower case."
  @spec domain(String.t()) :: String.t()
  def domain(handle), do: handle |> String.downcase() |> String.split("@") |> List.last()
end
