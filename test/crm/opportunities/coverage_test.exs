defmodule Crm.Opportunities.CoverageTest do
  use ExUnit.Case, async: true
  alias Crm.Opportunities.Coverage

  @now ~U[2026-12-19 12:00:00Z]
  @late ~U[2026-12-18 00:00:00Z]
  @window %{
    now: @now,
    today: ~D[2026-12-19],
    tomorrow: ~U[2026-12-19 23:00:00Z],
    later: ~U[2026-12-26 23:00:00Z]
  }
  @view %{
    opportunity_view_id: "pilot",
    revision: 2,
    shared: true,
    definition: ~s({"stages":["proposal"]})
  }

  defp review(ids, tasks) do
    deals = Map.new(ids, &{&1, %{open?: true, deleted_at: nil, owner_id: "anna"}})

    %{
      current: @view,
      resolution:
        @view |> Map.delete(:shared) |> Map.merge(%{opportunity_ids: ids, resolved_at: @now}),
      opportunities: {:authorized, :complete, deals},
      tasks: {:authorized, :complete, tasks},
      window: @window
    }
  end

  defp task(ids, attrs \\ %{}) do
    Map.merge(
      %{
        kind: :task,
        opportunity_ids: ids,
        deleted_at: nil,
        status: :todo,
        due_at: ~U[2026-12-21 00:00:00Z],
        due_kind: :calendar_day,
        assignee_id: "ben",
        access: :allowed
      },
      attrs
    )
  end

  defp change_deal(review, id, attrs) do
    {:authorized, :complete, deals} = review.opportunities

    %{
      review
      | opportunities: {:authorized, :complete, Map.update!(deals, id, &Map.merge(&1, attrs))}
    }
  end

  test "a shared review counts each open deal once before and after completion" do
    tasks = [
      task(["A"]),
      task(["A"], %{status: :in_progress}),
      task([], %{company_ids: ["C"]}),
      task(["C"], %{kind: :meeting}),
      task(["C"], %{deleted_at: @late}),
      task(["D"])
    ]

    base =
      review(~w(A A B C D closed trash), tasks)
      |> change_deal("D", %{owner_id: nil})
      |> change_deal("closed", %{open?: false})
      |> change_deal("trash", %{deleted_at: @late})

    late = task(["B"], %{due_at: @late})

    expected = %{
      opportunity_view_id: "pilot",
      revision: 2,
      filters: %{"stages" => ["proposal"]},
      opportunity_ids: ~w(A B C D),
      resolved_at: @now,
      total: 4,
      covered: 2,
      overdue: 1,
      attention: %{"B" => [:overdue], "C" => [:missing_follow_up], "D" => [:missing_owner]}
    }

    assert Coverage.calculate(%{base | tasks: {:authorized, :complete, [late | tasks]}}) ==
             {:ok, expected}

    done = %{late | status: :done}

    assert Coverage.calculate(%{base | tasks: {:authorized, :complete, [done | tasks]}}) ==
             {:ok,
              %{
                expected
                | covered: 1,
                  overdue: 0,
                  attention: Map.put(expected.attention, "B", [:missing_follow_up])
              }}
  end

  test "late unassigned work warns independently and typed links can cover several deals" do
    input =
      review(~w(A B C), [
        task(~w(A B B)),
        task(~w(A C), %{assignee_id: nil, due_at: @late}),
        task(["C"], %{due_at: nil, due_kind: nil, access: :blocked}),
        task(["A"], %{access: :blocked})
      ])
      |> change_deal("C", %{owner_id: nil})

    assert {:ok, result} = Coverage.calculate(input)

    assert {result.covered, result.overdue, result.attention} ==
             {2, 2,
              %{
                "A" => [:overdue, :access_blocked],
                "C" => [:missing_owner, :missing_follow_up, :overdue, :access_blocked]
              }}
  end

  test "restricted work retains coverage and lateness without returning protected fields" do
    blocked = task(["A"], %{access: :blocked, title: "hidden", due_at: @late})
    assert {:ok, result} = Coverage.calculate(review(["A"], [blocked]))

    assert result == %{
             opportunity_view_id: "pilot",
             revision: 2,
             filters: %{"stages" => ["proposal"]},
             opportunity_ids: ["A"],
             resolved_at: @now,
             total: 1,
             covered: 1,
             overdue: 1,
             attention: %{"A" => [:overdue, :access_blocked]}
           }

    assert Coverage.calculate(review(["A"], [%{blocked | access: :allowed}])) ==
             {:ok, %{result | attention: %{"A" => [:overdue]}}}
  end

  test "private, stale, unavailable and incomplete snapshots withhold all results until retry" do
    input = review(["A"], [task(["A"])])

    for change <- [
          %{resolution: nil},
          %{current: nil},
          %{current: %{@view | shared: false}},
          %{current: %{@view | revision: 3}},
          %{current: %{@view | opportunity_view_id: "other"}},
          %{current: %{@view | definition: ~s({"stages":["new"]})}},
          %{tasks: :hidden},
          %{tasks: {:authorized, :partial, []}},
          %{opportunities: :unavailable},
          %{opportunities: {:authorized, :complete, %{}}},
          %{window: %{@window | now: @late}},
          %{tasks: {:authorized, :complete, [task(["A"], %{access: :unavailable})]}},
          %{tasks: {:authorized, :complete, [Map.delete(task(["A"]), :opportunity_ids)]}}
        ] do
      assert Coverage.calculate(Map.merge(input, change)) == {:error, :unavailable}
    end

    assert {:ok, retry} = Coverage.calculate(input)
    assert {retry.covered, retry.attention} == {1, %{}}

    assert {:ok, empty} = Coverage.calculate(review(["A"], []))
    assert empty.attention == %{"A" => [:missing_follow_up]}

    assert {:ok, %{total: 0, covered: 0, overdue: 0, opportunity_ids: []}} =
             Coverage.calculate(review([], []))
  end

  test "Warsaw midnight after short and long Sundays separates date labels from exact instants" do
    for {date, midnight} <- [
          {~U[2026-03-29 00:00:00Z], ~U[2026-03-29 22:00:00Z]},
          {~U[2026-10-25 00:00:00Z], ~U[2026-10-25 23:00:00Z]}
        ] do
      input =
        review(~w(A B), [
          task(["A"], %{due_at: date}),
          task(["B"], %{due_at: midnight, due_kind: :instant})
        ])

      before = DateTime.add(midnight, -1, :microsecond)

      previous = %{
        now: before,
        today: DateTime.to_date(date),
        tomorrow: midnight,
        later: DateTime.add(midnight, 7, :day)
      }

      assert {:ok, on_time} =
               Coverage.calculate(%{
                 input
                 | window: previous,
                   resolution: %{input.resolution | resolved_at: before}
               })

      assert on_time.attention == %{}

      window = %{
        now: midnight,
        today: Date.add(DateTime.to_date(date), 1),
        tomorrow: DateTime.add(midnight, 1, :day),
        later: DateTime.add(midnight, 8, :day)
      }

      assert {:ok, result} =
               Coverage.calculate(%{
                 input
                 | window: window,
                   resolution: %{input.resolution | resolved_at: midnight}
               })

      assert result.attention == %{"A" => [:overdue]}
    end
  end
end
