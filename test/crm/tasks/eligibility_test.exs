Hammox.defmock(Crm.Tasks.Eligibility.EvidenceMock, for: Crm.Tasks.Eligibility.Evidence)

defmodule Crm.Tasks.EligibilityTest do
  use ExUnit.Case, async: true

  alias Crm.Tasks.Eligibility
  alias Crm.Tasks.Eligibility.EvidenceMock

  setup {Crm.Mocks, :setup_mocks}

  @source {"pilot", EvidenceMock}
  @company %{kind: :company, id: "shared"}
  @renewal %{kind: :opportunity, id: "shared"}
  @person %{kind: :person, id: "contact"}

  describe "candidates/3" do
    test "shows a recipient once and omits a colleague denied the renewal despite company access" do
      links = [@company, @renewal, @person]
      mock_fetch("one", links, evidence("one", links))
      mock_fetch("two", links, evidence("two", links, %{@renewal => false}))

      assert Eligibility.candidates(@source, ["one", "two", "one"], [@company | links]) ==
               {:ok, ["one"]}
    end

    test "accepts an empty page and checks all twenty in order" do
      assert Eligibility.candidates(@source, [], []) == {:ok, []}
      page = Enum.map(1..20, &Integer.to_string/1)
      for subject <- page, do: mock_fetch(subject, [], evidence(subject, []))
      assert Eligibility.candidates(@source, page, []) == {:ok, page}
    end

    test "rejects malformed or oversized pages before any lookup, even for repeats" do
      for page <- [nil, ["one", ""], ["one" | nil], List.duplicate("one", 21)] do
        assert Eligibility.candidates(@source, page, []) == :unverifiable
      end
    end

    test "withholds a partial page when the next lookup fails" do
      mock_fetch("one", [], evidence("one", []))
      mock_fetch("two", [], :unverifiable)
      assert Eligibility.candidates(@source, ["one", "two"], []) == :unverifiable
    end
  end

  describe "check/3" do
    test "requires affirmative CRM evidence even without links" do
      mock_fetch("one", [], evidence("one", []))
      mock_fetch("one", [], %{subject: "one", environment: "pilot", crm: false, reads: %{}})
      mock_fetch("one", [], %{subject: "one", environment: "pilot", reads: %{}})
      assert Eligibility.check(@source, "one", []) == :eligible
      assert Eligibility.check(@source, "one", []) == :ineligible
      assert Eligibility.check(@source, "one", []) == :unverifiable
    end

    test "rechecks current and intended links after selection, revocation, outage and restoration" do
      links = [@company, @renewal]
      mock_fetch("one", links, evidence("one", links))
      assert Eligibility.candidates(@source, ["one"], links) == {:ok, ["one"]}

      all = [@person | links]
      mock_fetch("one", all, evidence("one", all, %{@renewal => false}))
      assert Eligibility.check(@source, "one", all) == :ineligible
      mock_fetch("one", all, evidence("one", all, %{@person => false}))
      assert Eligibility.check(@source, "one", [@person | all]) == :ineligible
      mock_fetch("one", all, :unverifiable)
      assert Eligibility.check(@source, "one", all) == :unverifiable
      mock_fetch("one", all, evidence("one", all))
      assert Eligibility.check(@source, "one", all) == :eligible
    end

    test "rejects mismatched, missing or inconclusive evidence" do
      links = [@company, @renewal]
      valid = evidence("one", links)

      for reply <- [
            %{valid | environment: "other"},
            %{valid | subject: "two"},
            evidence("one", [@company]),
            evidence("one", links, %{@renewal => nil}),
            %{valid | crm: nil}
          ] do
        mock_fetch("one", links, reply)
        assert Eligibility.check(@source, "one", links) == :unverifiable
      end
    end

    test "invalid scope, subject or target cannot authorize or drop a link" do
      assert Eligibility.check({"", EvidenceMock}, "one", []) == :unverifiable
      assert Eligibility.check(@source, " ", []) == :unverifiable

      for links <- [
            nil,
            [@company | nil],
            [@company, %{id: "shared"}],
            [%{@person | id: ""}],
            [%{@company | kind: :task}],
            [Map.put(@company, :extra, true)]
          ] do
        assert Eligibility.check(@source, "one", links) == :unverifiable
        assert Eligibility.candidates(@source, ["one"], links) == :unverifiable
      end
    end
  end

  defp mock_fetch(subject, links, reply) do
    Hammox.expect(EvidenceMock, :fetch, fn "pilot", ^subject, ^links -> reply end)
  end

  defp evidence(subject, links, overrides \\ %{}) do
    reads = Map.new(links, &{&1, true})
    %{environment: "pilot", subject: subject, crm: true, reads: Map.merge(reads, overrides)}
  end
end
