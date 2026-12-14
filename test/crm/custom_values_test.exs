defmodule Crm.CustomValuesTest do
  use CrmWeb.ApiCase
  alias Crm.DeclarationFixtures
  alias EhosContract.Auth.Testing

  for kind <- ~w(company person opportunity) do
    test "#{kind} enforces all named refusals, companion grants and receipt identity" do
      kind = unquote(kind)
      token = member("editor")

      for action <- ["set_#{kind}_custom_value", "clear_#{kind}_custom_value"] do
        %{success: params, refusals: refusals} = DeclarationFixtures.requests(action, token)
        name = "crm." <> action

        for {reason, input} <- refusals do
          assert %{"rejected" => ^reason} = json_response(command(token, name, input), 422)
        end

        key = Ecto.UUID.generate()
        accepted(command(token, name, params, key))
        assert %{"duplicate" => true} = json_response(command(token, name, params, key), 200)
        assert command(token, name, Map.put(params, "expected_revision", 99), key).status == 409
        assert command(Testing.credential("editor", [name]), name, params, key).status == 403
        accepted(command(token, name, params, key))
      end

      for action <- ["list_#{kind}_custom_values", "#{kind}_custom_value_history"] do
        %{success: params, expected: expected, read_grants: grants} =
          DeclarationFixtures.requests(action, token)

        name = "crm." <> action
        caps = [name | grants]

        for cap <- caps,
            do:
              assert(
                query(Testing.credential("editor", List.delete(caps, cap)), name, params).status ==
                  403
              )

        assert rows(query(Testing.credential("editor", caps), name, params)) == expected
      end
    end
  end
end
