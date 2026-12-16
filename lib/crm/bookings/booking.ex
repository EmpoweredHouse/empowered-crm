defmodule Crm.Bookings.Booking do
  @moduledoc "A permanent order number with one current attribution."
  use Crm.Contracts.Bookings, aggregate: :booking

  @impl true
  def confirm_booking(c, s) do
    cond do
      not c.confirmed ->
        reject(:booking_confirmation_required)

      s.revision != 0 or not Crm.Bookings.Terms.id?(c.booking_id) ->
        reject(:booking_identity_available)

      true ->
        with :ok <- reviewed(c, s), :ok <- terms(c) do
          emit(%BookingConfirmed{
            booking_id: c.booking_id,
            company_id: c.company_id,
            opportunity_id: c.opportunity_id,
            company_version: c.company_version,
            opportunity_version: c.opportunity_version,
            revision: 1,
            subject_id: c.subject_id,
            evidence_json: c.evidence_json,
            rule_version: c.rule_version
          })
        end
    end
  end

  @impl true
  def correct_booking(c, s) do
    with :ok <- existing(c, s), :ok <- prior(c), :ok <- terms(c) do
      emit(%BookingCorrected{
        booking_id: c.booking_id,
        company_id: c.company_id,
        opportunity_id: c.opportunity_id,
        company_version: c.company_version,
        opportunity_version: c.opportunity_version,
        revision: s.revision + 1,
        previous_revision: s.revision,
        reason: c.reason,
        prior_company_version: c.prior_company_version,
        prior_opportunity_version: c.prior_opportunity_version,
        subject_id: c.subject_id,
        evidence_json: c.evidence_json,
        rule_version: c.rule_version
      })
    end
  end

  @impl true
  def withdraw_booking(c, s) do
    with :ok <- existing(c, s),
         true <- c.company_id == s.company_id and c.opportunity_id == s.opportunity_id do
      emit(%BookingWithdrawn{
        booking_id: c.booking_id,
        company_id: c.company_id,
        opportunity_id: c.opportunity_id,
        company_version: c.company_version,
        opportunity_version: c.opportunity_version,
        revision: s.revision + 1,
        previous_revision: s.revision,
        reason: c.reason
      })
    else
      false -> reject(:booking_source_valid)
      error -> error
    end
  end

  defp existing(%{confirmed: false}, _), do: reject(:booking_confirmation_required)
  defp existing(_, %{confirmed: false}), do: reject(:booking_is_confirmed)
  defp existing(c, s), do: reviewed(c, s)

  defp reviewed(c, s) do
    cond do
      c.expected_revision != s.revision ->
        reject(:booking_revision_current)

      not c.source_valid ->
        reject(:booking_source_valid)

      c.company_version != c.expected_company_version or
          c.opportunity_version != c.expected_opportunity_version ->
        reject(:booking_versions_current)

      true ->
        :ok
    end
  end

  defp prior(c) do
    if c.prior_company_version == c.expected_prior_company_version and
         c.prior_opportunity_version == c.expected_prior_opportunity_version,
       do: :ok,
       else: reject(:booking_versions_current)
  end

  defp terms(c) do
    cond do
      not c.terms_valid or Date.after?(c.effective_date, c.business_date) ->
        reject(:booking_terms_valid)

      not c.benchmark_current ->
        reject(:booking_benchmark_current)

      true ->
        :ok
    end
  end

  @impl true
  def evolve(s, e),
    do: %{
      s
      | revision: e.revision,
        company_id: e.company_id,
        opportunity_id: e.opportunity_id,
        confirmed: not is_struct(e, BookingWithdrawn)
    }
end

defmodule Crm.Bookings.Benchmark do
  @moduledoc "Annual plans advance independently of accepted orders."
  use Crm.Contracts.Bookings, aggregate: :booking_day_benchmark
  @impl true
  def set_booking_day_benchmark(c, s) do
    with true <- c.confirmed and Regex.match?(~r/\A[0-9]{4}\z/, c.benchmark_id),
         {:ok, first} <- Date.from_iso8601(c.benchmark_id <> "-01-01"),
         true <- c.annual_days in 1..Date.day_of_year(Date.new!(first.year, 12, 31)),
         true <- Regex.match?(~r/\Aplan-[0-9]{4}(?:-[0-9]{1,8})?\z/, c.source_code) do
      if c.expected_revision == s.revision do
        emit(%BookingDayBenchmarkSet{
          benchmark_id: c.benchmark_id,
          annual_days: c.annual_days,
          unit: :day,
          from: first,
          through: Date.new!(first.year, 12, 31),
          revision: s.revision + 1,
          source_code: c.source_code
        })
      else
        reject(:booking_benchmark_revision_current)
      end
    else
      _ -> reject(:booking_benchmark_valid)
    end
  end

  @impl true
  def evolve(s, e), do: %{s | revision: e.revision}
end
