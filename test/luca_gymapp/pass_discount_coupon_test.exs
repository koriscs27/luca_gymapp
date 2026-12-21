defmodule LucaGymapp.PassDiscountCouponTest do
  use ExUnit.Case, async: false

  alias LucaGymapp.SeasonPasses

  test "a better coupon wins over the campaign" do
    previous_coupon_codes = Application.get_env(:luca_gymapp, :coupon_codes)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :coupon_codes, previous_coupon_codes)
    end)

    Application.put_env(:luca_gymapp, :coupon_codes, [%{name: "HALFOFF", discount: 0.5}])

    assert SeasonPasses.coupon_selection(
             32_500,
             "HALFOFF",
             "5_alkalmas_berlet",
             ~U[2026-12-25 12:00:00Z],
             campaign()
           ) == {:coupon, 16_250}
  end

  test "a worse coupon falls back to the campaign" do
    previous_coupon_codes = Application.get_env(:luca_gymapp, :coupon_codes)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :coupon_codes, previous_coupon_codes)
    end)

    Application.put_env(:luca_gymapp, :coupon_codes, [%{name: "TWENTYOFF", discount: 0.2}])

    assert SeasonPasses.coupon_selection(
             32_500,
             "TWENTYOFF",
             "5_alkalmas_berlet",
             ~U[2026-12-25 12:00:00Z],
             campaign()
           ) == {:campaign_worse_than_coupon, 23_700}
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
