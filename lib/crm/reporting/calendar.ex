defmodule Crm.Reporting.Calendar do
  @moduledoc "TARGET publication days and the 18:00 Berlin delay warning under EU summer time rules."
  @spec expected(DateTime.t()) :: Date.t()
  def expected(%DateTime{utc_offset: 0, std_offset: 0} = now) do
    date = DateTime.to_date(now)

    summer =
      Date.compare(date, last_sunday(date.year, 3)) != :lt and
        Date.before?(date, last_sunday(date.year, 10))

    hour = if summer, do: 16, else: 17
    previous(if now.hour >= hour, do: date, else: Date.add(date, -1))
  end

  defp previous(date), do: if(open?(date), do: date, else: previous(Date.add(date, -1)))

  defp last_sunday(year, month) do
    last = Date.new!(year, month, 31)
    Date.add(last, -rem(Date.day_of_week(last), 7))
  end

  def open?(date) do
    sunday = easter(date.year)

    Date.day_of_week(date) <= 5 and
      {date.month, date.day} not in [{1, 1}, {5, 1}, {12, 25}, {12, 26}] and
      Date.diff(date, sunday) not in [-2, 1]
  end

  # Gregorian computus (Meeus/Jones/Butcher).
  defp easter(year) do
    a = rem(year, 19)
    b = div(year, 100)
    c = rem(year, 100)
    h = rem(19 * a + b - div(b, 4) - div(b - div(b + 8, 25) + 1, 3) + 15, 30)
    l = rem(32 + 2 * rem(b, 4) + 2 * div(c, 4) - h - rem(c, 4), 7)
    n = h + l - 7 * div(a + 11 * h + 22 * l, 451) + 114
    Date.new!(year, div(n, 31), rem(n, 31) + 1)
  end
end
