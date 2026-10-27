defmodule Crm.Import.FiltersTest do
  use ExUnit.Case, async: true

  alias Crm.Import.{Addresses, Filters, Ids}

  test "a blocked @domain covers its subdomains, and an address blocks itself alone" do
    assert Filters.blocked?("ann@mail.spam.example", ["@spam.example"])
    assert Filters.blocked?("Ann@Spam.Example", ["@spam.example"])
    refute Filters.blocked?("ann@notspam.example", ["@spam.example"])
    assert Filters.blocked?("bob@x.org", ["bob@x.org"])
    refute Filters.blocked?("rob@x.org", ["bob@x.org"])
  end

  test "an email from a blocked sender, or to blocked people only, is not kept" do
    refute Filters.keep_email?("a@spam.example", ["b@x.org"], ["@spam.example"], false, false)
    refute Filters.keep_email?("b@x.org", ["a@spam.example"], ["@spam.example"], false, false)

    assert Filters.keep_email?(
             "b@x.org",
             ["a@spam.example", "c@y.org"],
             ["@spam.example"],
             false,
             false
           )
  end

  test "group addresses and lists are left out only when the account says so" do
    refute Filters.keep_email?("noreply@stripe.com", [], [], true, false)
    assert Filters.keep_email?("noreply@stripe.com", [], [], false, false)
    refute Filters.keep_email?("brian@airbnb.com", [], [], true, true)
  end

  test "a work address is neither a group's nor at a personal mail provider" do
    assert Filters.work?("brian@airbnb.com")
    refute Filters.work?("brian@gmail.com")
    refute Filters.work?("notifications@airbnb.com")
  end

  test "private meetings are left out when the account says so" do
    refute Filters.keep_meeting?("a@x.org", [], true, true)
    assert Filters.keep_meeting?("a@x.org", [], true, false)
    refute Filters.keep_meeting?("a@spam.example", ["@spam.example"], false, false)
  end

  test "addresses are read from headers, names and quoted commas included" do
    assert [
             %{handle: "brian@airbnb.com", display_name: "Chesky, Brian"},
             %{handle: "anna@x.org", display_name: nil}
           ] = Addresses.parse(~s("Chesky, Brian" <Brian@Airbnb.com>, anna@x.org))
  end

  test "one handle is one correspondent, whatever its case" do
    assert Ids.correspondent("Brian@Airbnb.com") == Ids.correspondent("brian@airbnb.com")
    refute Ids.of("message", "a-1", "m-1") == Ids.of("message", "a-2", "m-1")
  end
end
