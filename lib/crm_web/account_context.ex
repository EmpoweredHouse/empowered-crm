defmodule CrmWeb.AccountContext do
  @moduledoc """
  Independent company forms. Each encrypted submission binds the original viewer,
  company, action and field revision. Reconnecting can restore a draft without writing.
  """
  use CrmWeb, :html
  alias CrmWeb.{ContractCall, Endpoint}
  @salt "account field v1"
  @actions %{
    "brief" => {"crm.set_account_brief", :brief_revision},
    "tags" => {"crm.set_account_tags", :tags_revision},
    "rating" => {"crm.set_account_rating", :rating_revision},
    "clear" => {"crm.clear_account_rating", :rating_revision}
  }

  @spec load(map()) :: map() | nil
  def load(socket) do
    drafts =
      case socket.assigns[:account] do
        %{forms: forms} -> forms
        _ -> %{}
      end

    refresh(socket, drafts, nil)
  end

  defp refresh(%{assigns: %{company_id: id, actor: %{subject: subject}}} = socket, drafts, saved) do
    with {:ok, %{subject: ^subject} = actor} <- ContractCall.actor(socket),
         %{} = row <- ContractCall.row(actor, "crm.find_account_context", %{company_id: id}) do
      forms =
        for {field, {name, column}} <- @actions,
            Crm.Authorizer.permits?(
              actor,
              Crm.Contracts.Companies,
              "company_id",
              [name],
              :command
            ),
            into: %{} do
          form =
            if drafts[field] && column != saved do
              drafts[field]
            else
              token =
                Phoenix.Token.encrypt(
                  Endpoint,
                  @salt,
                  {subject, id, field, Map.fetch!(row, column), Ecto.UUID.generate()}
                )

              build(field, token, value(row, field))
            end

          {field, form}
        end

      %{row: row, forms: forms}
    else
      _ -> nil
    end
  end

  defp value(row, "brief"), do: row.brief
  defp value(row, "tags"), do: Enum.map_join(row.tags, "\n", &tag_line/1)
  defp value(row, "rating"), do: row.rating
  defp value(_, "clear"), do: nil

  # An API label can itself contain a line break. Preserve its boundary on a form round trip.
  defp tag_line(label) do
    label
    |> String.replace("\\", "\\\\")
    |> String.replace("\r", "\\r")
    |> String.replace("\n", "\\n")
  end

  defp tag_value(line) do
    Regex.replace(~r/\\[\\nr]/, line, fn
      "\\\\" -> "\\"
      "\\n" -> "\n"
      "\\r" -> "\r"
    end)
  end

  defp build(field, token, value) do
    to_form(%{"submission" => token, field => value},
      as: :account_context,
      id: "account-#{field}"
    )
  end

  @spec handle(map(), String.t(), map()) :: {map() | nil, String.t() | nil}
  def handle(%{assigns: %{account: nil}}, _, _), do: {nil, nil}

  def handle(socket, "reload-account", %{"field" => field}) when is_map_key(@actions, field) do
    {_, column} = @actions[field]
    {refresh(socket, socket.assigns.account.forms, column), nil}
  end

  def handle(socket, event, %{"account_context" => %{"submission" => token} = params})
      when is_binary(token) do
    %{company_id: id, actor: %{subject: subject}, account: account} = socket.assigns

    with {:ok, {^subject, ^id, field, revision, key}} <-
           Phoenix.Token.decrypt(Endpoint, @salt, token),
         {name, column} <- @actions[field],
         %{forms: forms} = current <- refresh(socket, account.forms, nil),
         true <- Map.has_key?(forms, field),
         true <- field == "clear" or is_binary(params[field]) do
      draft = build(field, token, params[field])
      state = %{current | forms: Map.put(forms, field, draft)}
      apply_form(event, socket, state, {field, name, column, key}, revision, params[field])
    else
      _ ->
        {load(socket), "Access or form changed. Review the current account before trying again."}
    end
  end

  def handle(socket, _, _), do: {load(socket), "Reload the account before trying again."}

  defp apply_form("draft-account", _, state, _, _, _), do: {state, nil}

  defp apply_form("save-account", socket, state, {field, name, column, key}, revision, value) do
    attrs = %{company_id: socket.assigns.company_id, expected_revision: revision}

    with {:ok, changes} <- input(field, value),
         {:ok, receipt} <- ContractCall.command(socket, name, Map.merge(attrs, changes), key) do
      next = refresh(socket, state.forms, column)

      message =
        if receipt.duplicate,
          do: "Already submitted. Check the current value.",
          else: "Account updated."

      {next, message}
    else
      {:error, message} -> {refresh(socket, state.forms, nil), message}
    end
  end

  defp input("brief", text), do: {:ok, %{brief: text}}
  defp input("tags", ""), do: {:ok, %{tags: []}}

  defp input("tags", text),
    do: {:ok, %{tags: text |> String.split(~r/\r?\n/) |> Enum.map(&tag_value/1)}}

  defp input("clear", _), do: {:ok, %{}}
  defp input("rating", n) when n in ~w(1 2 3 4 5), do: {:ok, %{rating: String.to_integer(n)}}
  defp input("rating", _), do: {:error, "Choose a rating from 1 to 5."}

  attr :account, :map, required: true
  attr :message, :string, default: nil

  def panel(assigns) do
    ~H"""
    <section
      :if={@account}
      id="account-context"
      class="space-y-3 border-t border-line-faint px-2 py-4 text-sm"
    >
      <h2 class="font-semibold">Account context</h2>
      <p
        :if={@account.forms["brief"] || @account.forms["tags"]}
        id="account-warning"
        class="text-xs text-fg-secondary"
      >
        Business information only. Keep personal details, secrets and private correspondence out of briefs and tags.
        Earlier versions remain recoverable until permanent company deletion triggers key erasure.
        Deleting a person leaves this text intact.
      </p>
      <p :if={@message} role="status" class="font-medium">{@message}</p>
      <div :for={
        {field, label} <- [
          {"brief", "Brief"},
          {"tags", "Tags"},
          {"rating", "Business attractiveness"},
          {"clear", "Clear rating"}
        ]
      }>
        <.form
          :if={form = @account.forms[field]}
          for={form}
          id={"account-#{field}"}
          phx-submit="save-account"
          phx-change="draft-account"
          autocomplete="off"
        >
          <input type="hidden" name="account_context[submission]" value={form[:submission].value} />
          <.input
            :if={field == "brief"}
            field={form[:brief]}
            type="textarea"
            label="Brief · up to 2,000 characters"
            rows="4"
            aria-describedby="account-warning"
          />
          <.input
            :if={field == "tags"}
            field={form[:tags]}
            type="textarea"
            label="Tags · up to 20 lines, 40 characters each"
            rows="2"
            aria-describedby="account-warning"
          />
          <.input
            :if={field == "rating"}
            field={form[:rating]}
            type="select"
            label={label}
            prompt="Unrated"
            options={1..5 |> Enum.to_list()}
          />
          <div class="flex flex-wrap gap-2">
            <.button id={"save-account-#{field}"} class="btn btn-sm" phx-disable-with="Saving…">
              {if field == "clear", do: label, else: "Save #{field}"}
            </.button>
            <button
              :if={field != "clear" || !@account.forms["rating"]}
              type="button"
              class="btn btn-sm btn-ghost"
              phx-click="reload-account"
              phx-value-field={field}
              aria-label={"Reload #{field} and discard draft"}
            >Reload</button>
          </div>
        </.form>
        <div :if={!@account.forms[field] && field != "clear"} class="min-w-0">
          <h3 class="font-medium">{label}</h3>
          <p class="whitespace-pre-wrap break-words">{display(@account.row, field)}</p>
        </div>
      </div>
    </section>
    """
  end

  defp display(%{rating: nil}, "rating"), do: "Unrated"
  defp display(row, field), do: value(row, field)
end
