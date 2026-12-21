defmodule LucaGymapp.PassDiscountsTest do
  use ExUnit.Case, async: true

  alias LucaGymapp.SeasonPasses

  test "campaign prices apply the general discount and starter override" do
    campaign = campaign()
    at = ~U[2026-12-24 12:00:00Z]

    assert SeasonPasses.campaign_discounted_price(
             "1_alkalmas_jegy",
             7_000,
             at,
             campaign
           ) == 5_100

    assert SeasonPasses.campaign_discounted_price(
             "5_alkalmas_berlet",
             32_500,
             at,
             campaign
           ) == 23_700

    assert SeasonPasses.campaign_discounted_price(
             "5_alkalmas_kezdo",
             20_000,
             at,
             campaign
           ) == 10_000
  end

  test "campaign is inclusive and Budapest date boundaries are respected" do
    campaign = campaign()

    assert SeasonPasses.campaign_discounted_price(
             "1_alkalmas_jegy",
             7_000,
             ~U[2026-12-23 23:00:00Z],
             campaign
           ) == 5_100

    assert SeasonPasses.campaign_discounted_price(
             "1_alkalmas_jegy",
             7_000,
             ~U[2026-12-23 22:59:59Z],
             campaign
           ) == 7_000

    assert SeasonPasses.campaign_discounted_price(
             "1_alkalmas_jegy",
             7_000,
             ~U[2027-01-31 22:59:59Z],
             campaign
           ) == 5_100

    assert SeasonPasses.campaign_discounted_price(
             "1_alkalmas_jegy",
             7_000,
             ~U[2027-01-31 23:00:00Z],
             campaign
           ) == 7_000
  end

  test "campaign percentage is floored to the lower 100 HUF increment" do
    campaign = campaign()

    assert SeasonPasses.campaign_discounted_price(
             "5_alkalmas_berlet",
             32_500,
             ~U[2026-12-25 12:00:00Z],
             campaign
           ) == 23_700

    assert SeasonPasses.campaign_discounted_price(
             "1_alkalmas_jegy",
             7_000,
             ~U[2026-12-25 12:00:00Z],
             campaign
           ) == 5_100
  end

  test "outside campaign dates keep base prices" do
    campaign = campaign()

    assert SeasonPasses.campaign_discounted_price(
             "5_alkalmas_kezdo",
             20_000,
             ~U[2026-12-23 22:59:59Z],
             campaign
           ) == 20_000

    assert SeasonPasses.campaign_discounted_price(
             "5_alkalmas_kezdo",
             20_000,
             ~U[2027-02-01 12:00:00Z],
             campaign
           ) == 20_000
  end

  defp campaign do
    %{
      name: "winter_2026",
      starts_on: ~D[2026-12-24],
      ends_on: ~D[2027-01-31],
      default_percent: 27,
      overrides: %{"5_alkalmas_kezdo" => 50}
    }
  end
end
