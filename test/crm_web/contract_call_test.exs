defmodule CrmWeb.ContractCallTest do
  use CrmWeb.LiveCase

  alias CrmWeb.ContractCall
  alias EhosContract.Auth.{Session, Testing}

  setup %{conn: conn} do
    %{member: signed_in(conn), key: Ecto.UUID.generate()}
  end

  describe "command/4" do
    test "a retry returns the original receipt and another form creates another task", %{
      member: member,
      key: key
    } do
      input = %{title: "Call", status: :in_progress}
      assert {:ok, first} = ContractCall.command(member, "crm.create_task", input, key)

      assert ContractCall.command(member, "crm.create_task", input, key) ==
               {:ok, %{first | duplicate: true}}

      assert {:ok, next} =
               ContractCall.command(member, "crm.create_task", input, Ecto.UUID.generate())

      refute next.duplicate
      refute next.identity == first.identity
      assert length(ContractCall.rows(member, "crm.list_tasks")) == 2
    end

    test "a revoked browser session cannot recover an accepted receipt", %{
      member: member,
      key: key
    } do
      socket = %Phoenix.LiveView.Socket{assigns: %{session: get_session(member)}}
      assert {:ok, _receipt} = ContractCall.command(socket, "crm.create_task", %{}, key)
      Testing.sign_out(get_session(member, Session.session_key()))

      assert ContractCall.command(socket, "crm.create_task", %{}, key) ==
               {:error, "Your sign-in has ended. Sign in again."}
    end

    test "a new session without the grant cannot recover a receipt", %{
      conn: conn,
      member: member,
      key: key
    } do
      assert {:ok, _task} = ContractCall.command(member, "crm.create_task", %{}, key)
      restricted = signed_in(conn, "member-tim", without(["crm.create_task"]))

      assert ContractCall.command(restricted, "crm.create_task", %{}, key) ==
               {:error, "Your roles do not let you do this."}
    end

    test "the caller cannot supply a host decision", %{member: member, key: key} do
      input = %{name: "Example", domain_in_use: false}
      assert {:error, _message} = ContractCall.command(member, "crm.add_company", input, key)

      assert {:ok, _company} =
               ContractCall.command(
                 member,
                 "crm.add_company",
                 Map.delete(input, :domain_in_use),
                 key
               )
    end

    test "a key cannot be reused for another operation", %{member: member, key: key} do
      assert {:ok, task} = ContractCall.command(member, "crm.create_task", %{}, key)

      assert {:error, _message} =
               ContractCall.command(member, "crm.delete_task", task.identity, key)

      assert [_task] = ContractCall.rows(member, "crm.list_tasks")
    end

    test "a link receipt only confirms the original task and record", %{member: member, key: key} do
      task = given("crm.create_task", %{}, :task_id)
      other = given("crm.create_task", %{}, :task_id)
      link = %{task_id: task, person_id: Ecto.UUID.generate()}
      assert {:ok, first} = ContractCall.command(member, "crm.link_task", link, key)

      assert ContractCall.command(member, "crm.link_task", link, key) ==
               {:ok, %{first | duplicate: true}}

      for changed <- [
            %{link | task_id: other},
            %{link | person_id: Ecto.UUID.generate()},
            %{task_id: task, company_id: link.person_id}
          ] do
        assert {:error, _message} = ContractCall.command(member, "crm.link_task", changed, key)
      end
    end

    test "an absent key, invalid fields and caller-supplied identity are refused", %{
      member: member,
      key: key
    } do
      task = given("crm.create_task", %{})

      assert {:error, _message} =
               ContractCall.command(member, "crm.delete_task", task.identity, nil)

      for input <- [%{status: :unknown}, %{task_id: Ecto.UUID.generate()}] do
        assert {:error, _message} = ContractCall.command(member, "crm.create_task", input, key)
      end

      assert [_task] = ContractCall.rows(member, "crm.list_tasks")
    end
  end

  test "command/3 still sends each call separately", %{member: member} do
    assert {:ok, first} = ContractCall.command(member, "crm.create_task", %{})
    assert {:ok, next} = ContractCall.command(member, "crm.create_task", %{})
    refute first.identity == next.identity
  end
end
