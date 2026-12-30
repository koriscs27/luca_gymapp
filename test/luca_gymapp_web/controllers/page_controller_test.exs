defmodule LucaGymappWeb.PageControllerTest do
  use LucaGymappWeb.ConnCase
  import Swoosh.TestAssertions

  alias LucaGymapp.Accounts.User
  alias LucaGymapp.Bookings
  alias LucaGymapp.Bookings.AdminDraftStore
  alias LucaGymapp.Bookings.CalendarSlot
  alias LucaGymapp.Bookings.CrossBooking
  alias LucaGymapp.Bookings.PersonalBooking
  alias LucaGymapp.Repo
  alias LucaGymapp.SeasonPasses
  alias LucaGymapp.SeasonPasses.SeasonPass

  test "coupon verification returns discounted HUF price and normalizes the code", %{conn: conn} do
    previous_codes = Application.get_env(:luca_gymapp, :coupon_codes)
    on_exit(fn -> Application.put_env(:luca_gymapp, :coupon_codes, previous_codes) end)
    Application.put_env(:luca_gymapp, :coupon_codes, [%{name: "  HALFOFF ", discount: 0.5}])

    conn =
      conn
      |> put_req_header("accept", "text/html")
      |> get(~p"/berletek/verify-coupon?pass_name=10_alkalmas_berlet&coupon_code=halfoff")

    assert json_response(conn, 200) == %{
             "valid" => true,
             "price_huf" => 30_000,
             "message" => "Kuponkód elfogadva."
           }
  end

  test "coupon verification rejects a coupon worse than the active campaign", %{conn: conn} do
    previous_codes = Application.get_env(:luca_gymapp, :coupon_codes)
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :coupon_codes, previous_codes)
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    today = Date.utc_today()

    Application.put_env(:luca_gymapp, :coupon_codes, [%{name: "TWENTYOFF", discount: 0.2}])

    Application.put_env(:luca_gymapp, :pass_discount_campaign, %{
      name: "test_active",
      starts_on: Date.add(today, -1),
      ends_on: Date.add(today, 1),
      default_percent: 27,
      overrides: %{}
    })

    conn =
      conn
      |> put_req_header("accept", "text/html")
      |> get(~p"/berletek/verify-coupon?pass_name=5_alkalmas_berlet&coupon_code=twentyoff")

    assert json_response(conn, 200) == %{
             "valid" => false,
             "price_huf" => 23_700,
             "message" => "Az alap kedvezmény jobb ár, ezért a kupon jelenleg nem használható."
           }
  end

  test "discounted pass purchase persists the discounted price", %{conn: conn} do
    previous_codes = Application.get_env(:luca_gymapp, :coupon_codes)
    on_exit(fn -> Application.put_env(:luca_gymapp, :coupon_codes, previous_codes) end)
    Application.put_env(:luca_gymapp, :coupon_codes, [%{name: "HALFOFF", discount: 0.5}])

    {:ok, user} =
      LucaGymapp.Accounts.create_user(%{
        email: "coupon-#{System.unique_integer([:positive])}@example.com",
        name: "Coupon User",
        billing_country: "HU",
        billing_zip: "1111",
        billing_city: "Budapest",
        billing_address: "Main street 1"
      })

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/berletek/purchase", %{
        "pass_name" => "10_alkalmas_berlet",
        "coupon_code" => " halfoff ",
        "accept_aszf" => "true"
      })

    assert redirected_to(conn) == ~p"/berletek"
    pass = Repo.get_by!(SeasonPass, user_id: user.id)
    assert pass.purchase_price == 30_000
  end

  test "pass modal contains coupon verification and price targets", %{conn: conn} do
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    Application.put_env(:luca_gymapp, :pass_discount_campaign, active_test_campaign())

    user = %User{email: "coupon-modal@example.com", name: "Coupon Modal"} |> Repo.insert!()
    conn = conn |> init_test_session(%{user_id: user.id}) |> get(~p"/berletek")
    html = html_response(conn, 200)
    assert html =~ "Kuponkód"
    assert html =~ "data-verify-coupon"
    assert html =~ "data-original-price=\"43800\""
  end

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    html = html_response(conn, 200)

    assert html =~ "PL logo"
    assert html =~ "Luca GymApp"
    assert html =~ "home-video-personal"
    assert html =~ ~s(id="homepage-terms-link")
    assert html =~ ~s(href="/aszf?return_to=%2F")
    assert html =~ ~s(id="homepage-privacy-link")
    assert html =~ ~s(href="/adatkezelesi-tajekoztato?return_to=%2F")
  end

  test "GET / renders Barion Pixel base code when pixel id is configured", %{conn: conn} do
    previous_value = Application.get_env(:luca_gymapp, :barion_pixel_id)
    pixel_id = "BP-TEST-PIXEL-ID"

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :barion_pixel_id, previous_value)
    end)

    Application.put_env(:luca_gymapp, :barion_pixel_id, pixel_id)

    conn = get(conn, ~p"/")
    html = html_response(conn, 200)

    assert html =~ "https://pixel.barion.com/bp.js"
    assert html =~ ~s(window["barion_pixel_id"] = "#{pixel_id}")
    assert html =~ "bp(\"init\", \"addBarionPixelId\", window[\"barion_pixel_id\"]);"

    encoded_pixel_id = URI.encode_www_form(pixel_id)

    assert html =~ "https://pixel.barion.com/a.gif?ba_pixel_id=#{encoded_pixel_id}"
    assert html =~ "ev=contentView"
    assert html =~ "noscript=1"
  end

  test "GET / does not render Barion Pixel code when pixel id is missing", %{conn: conn} do
    previous_value = Application.get_env(:luca_gymapp, :barion_pixel_id)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :barion_pixel_id, previous_value)
    end)

    Application.delete_env(:luca_gymapp, :barion_pixel_id)

    conn = get(conn, ~p"/")
    html = html_response(conn, 200)

    refute html =~ "https://pixel.barion.com/bp.js"
    refute html =~ "https://pixel.barion.com/a.gif?"
    refute html =~ "bp(\"init\", \"addBarionPixelId\""
  end

  test "GET /rolam", %{conn: conn} do
    conn = get(conn, ~p"/rolam")
    html = html_response(conn, 200)

    assert html =~ "Pankotai Luca vagyok"
    assert html =~ "rolam-video-1"
  end

  test "GET /aszf supports return_to and renders back link", %{conn: conn} do
    conn = get(conn, ~p"/aszf?return_to=%2Fprofile")
    html = html_response(conn, 200)

    assert html =~ ~s(id="aszf-back-button")
    assert html =~ ~s(href="/profile")
  end

  test "GET /adatkezelesi-tajekoztato supports return_to and renders back link", %{conn: conn} do
    conn = get(conn, ~p"/adatkezelesi-tajekoztato?return_to=%2Fprofile")
    html = html_response(conn, 200)

    assert html =~ ~s(id="adatkezelesi-back-button")
    assert html =~ ~s(href="/profile")
  end

  test "berletek purchase buttons are inactive for guests", %{conn: conn} do
    conn = get(conn, ~p"/berletek")
    html = html_response(conn, 200)
    doc = LazyHTML.from_document(html)

    SeasonPasses.list_type_definitions()
    |> Enum.each(fn pass ->
      button_id = "purchase-button-#{pass.key}"
      button = LazyHTML.query_by_id(doc, button_id)

      assert LazyHTML.tag(button) == ["button"]
      assert LazyHTML.attribute(button, "disabled") == [""]
    end)
  end

  test "admin pass user picker initially renders only the first 20 users", %{conn: conn} do
    {admin, _users} = insert_admin_picker_data(25)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/berletek")

    doc = conn |> html_response(200) |> LazyHTML.from_document()
    options = LazyHTML.query(doc, "#admin-pass-user-select option")
    option_labels = Enum.map(options, &LazyHTML.text/1)
    next_link = LazyHTML.query_by_id(doc, "admin-pass-user-next")
    previous_button = LazyHTML.query_by_id(doc, "admin-pass-user-previous")

    assert Enum.count(options) == 21
    assert Enum.any?(option_labels, &String.starts_with?(&1, "picker-00-"))
    assert Enum.any?(option_labels, &String.starts_with?(&1, "picker-19-"))
    refute Enum.any?(option_labels, &String.starts_with?(&1, "picker-20-"))
    assert LazyHTML.attribute(next_link, "href") == ["/berletek?user_offset=20"]
    assert LazyHTML.tag(previous_button) == ["button"]
    assert LazyHTML.attribute(previous_button, "disabled") == [""]
  end

  test "admin pass user picker replaces the page and allows navigating back", %{conn: conn} do
    {admin, _users} = insert_admin_picker_data(45)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/berletek?user_offset=20")

    doc = conn |> html_response(200) |> LazyHTML.from_document()
    options = LazyHTML.query(doc, "#admin-pass-user-select option")
    option_labels = Enum.map(options, &LazyHTML.text/1)
    previous_link = LazyHTML.query_by_id(doc, "admin-pass-user-previous")
    next_link = LazyHTML.query_by_id(doc, "admin-pass-user-next")

    assert Enum.count(options) == 21
    assert Enum.any?(option_labels, &String.starts_with?(&1, "picker-20-"))
    assert Enum.any?(option_labels, &String.starts_with?(&1, "picker-39-"))
    refute Enum.any?(option_labels, &String.starts_with?(&1, "picker-19-"))
    refute Enum.any?(option_labels, &String.starts_with?(&1, "picker-40-"))
    assert LazyHTML.attribute(previous_link, "href") == ["/berletek?user_offset=0"]
    assert LazyHTML.attribute(next_link, "href") == ["/berletek?user_offset=40"]

    last_page =
      build_conn()
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/berletek?user_offset=40")

    last_doc = last_page |> html_response(200) |> LazyHTML.from_document()
    last_options = LazyHTML.query(last_doc, "#admin-pass-user-select option")
    last_labels = Enum.map(last_options, &LazyHTML.text/1)
    last_next_button = LazyHTML.query_by_id(last_doc, "admin-pass-user-next")

    assert Enum.count(last_options) == 7
    assert Enum.any?(last_labels, &String.starts_with?(&1, "picker-40-"))
    assert Enum.any?(last_labels, &String.starts_with?(&1, "picker-44-"))
    assert LazyHTML.tag(last_next_button) == ["button"]
    assert LazyHTML.attribute(last_next_button, "disabled") == [""]
  end

  test "admin pass user picker disables navigation at an exact page boundary", %{conn: conn} do
    {admin, _users} = insert_admin_picker_data(19)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/berletek?user_offset=0")

    doc = conn |> html_response(200) |> LazyHTML.from_document()
    options = LazyHTML.query(doc, "#admin-pass-user-select option")
    previous_button = LazyHTML.query_by_id(doc, "admin-pass-user-previous")
    next_button = LazyHTML.query_by_id(doc, "admin-pass-user-next")

    assert Enum.count(options) == 21
    assert LazyHTML.attribute(previous_button, "disabled") == [""]
    assert LazyHTML.attribute(next_button, "disabled") == [""]
  end

  test "berletek renders campaign discounted prices for every pass", %{conn: conn} do
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    today = Date.utc_today()

    Application.put_env(:luca_gymapp, :pass_discount_campaign, %{
      name: "test_active",
      starts_on: Date.add(today, -1),
      ends_on: Date.add(today, 1),
      default_percent: 27,
      overrides: %{"5_alkalmas_kezdo" => 50}
    })

    html = conn |> get(~p"/berletek") |> html_response(200)

    assert html =~ "5 100 Ft"
    assert html =~ "23 700 Ft"
    assert html =~ "10 000 Ft"
  end

  test "logged-in berletek renders campaign discounted prices", %{conn: conn} do
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    today = Date.utc_today()

    Application.put_env(:luca_gymapp, :pass_discount_campaign, %{
      name: "test_active",
      starts_on: Date.add(today, -1),
      ends_on: Date.add(today, 1),
      default_percent: 27,
      overrides: %{"5_alkalmas_kezdo" => 50}
    })

    user =
      %User{
        email: "discount-page@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    html =
      conn
      |> init_test_session(%{user_id: user.id})
      |> get(~p"/berletek")
      |> html_response(200)

    assert html =~ "5 100 Ft"
    assert html =~ "23 700 Ft"
    assert html =~ "10 000 Ft"
  end

  test "owned pass purchase prices do not change with an active campaign", %{conn: conn} do
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    today = Date.utc_today()

    Application.put_env(:luca_gymapp, :pass_discount_campaign, %{
      name: "test_active",
      starts_on: Date.add(today, -1),
      ends_on: Date.add(today, 1),
      default_percent: 27,
      overrides: %{"5_alkalmas_kezdo" => 50}
    })

    user =
      %User{
        email: "owned-pass@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{
      pass_name: "10_alkalmas_berlet",
      pass_type: "personal",
      occasions: 10,
      purchase_price: 60_000
    })

    html =
      conn
      |> init_test_session(%{user_id: user.id})
      |> get(~p"/berletek")
      |> html_response(200)

    assert html =~ "60 000 Ft"
  end

  test "berletek renders normal pass prices when no campaign is active", %{conn: conn} do
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    today = Date.utc_today()

    Application.put_env(:luca_gymapp, :pass_discount_campaign, %{
      name: "test_inactive",
      starts_on: Date.add(today, 30),
      ends_on: Date.add(today, 31),
      default_percent: 27,
      overrides: %{"5_alkalmas_kezdo" => 50}
    })

    html = conn |> get(~p"/berletek") |> html_response(200)

    assert html =~ "7 000 Ft"
    assert html =~ "32 500 Ft"
    assert html =~ "20 000 Ft"
  end

  test "campaign UI and prices are unchanged before start and after expiry", %{conn: conn} do
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    for campaign <- [
          %{
            name: "test_before_start",
            starts_on: ~D[2099-01-01],
            ends_on: ~D[2099-01-31],
            default_percent: 27,
            overrides: %{"5_alkalmas_kezdo" => 50}
          },
          %{
            name: "test_after_expiry",
            starts_on: ~D[2000-01-01],
            ends_on: ~D[2000-01-31],
            default_percent: 27,
            overrides: %{"5_alkalmas_kezdo" => 50}
          }
        ] do
      Application.put_env(:luca_gymapp, :pass_discount_campaign, campaign)

      home_html =
        conn
        |> recycle()
        |> get(~p"/")
        |> html_response(200)

      passes_html =
        conn
        |> recycle()
        |> get(~p"/berletek")
        |> html_response(200)

      refute home_html =~ ~s(id="campaign-home-banner")
      refute home_html =~ ~s(id="campaign-home-popup")
      refute passes_html =~ ~s(id="campaign-banner")
      refute home_html <> passes_html =~ "kedvezmény"
      refute home_html <> passes_html =~ "27%"
      refute home_html <> passes_html =~ "50%"

      assert passes_html =~ "7 000 Ft"
      assert passes_html =~ "20 000 Ft"
      assert passes_html =~ "32 500 Ft"
      assert passes_html =~ "60 000 Ft"
      assert passes_html =~ "10 000 Ft"
      assert passes_html =~ "45 000 Ft"
      assert passes_html =~ "80 000 Ft"
      assert passes_html =~ "3 000 Ft"
      assert passes_html =~ "28 000 Ft"
    end
  end

  test "berletek hides recent passes when only expired passes exist", %{conn: conn} do
    user =
      %User{
        email: "expired-pass@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{
      pass_name: "10_alkalmas_berlet",
      pass_type: "personal",
      occasions: 5,
      expiry_date: Date.add(Date.utc_today(), -1)
    })

    conn = conn |> init_test_session(%{user_id: user.id}) |> get(~p"/berletek")
    html = html_response(conn, 200)
    doc = LazyHTML.from_document(html)

    headings =
      doc
      |> LazyHTML.query("h2")
      |> Enum.map(&LazyHTML.text/1)

    refute Enum.any?(
             headings,
             &String.contains?(&1, "Legutobbi berletek")
           )
  end

  test "berletek shows latest valid personal and paros passes separately and no empty-state text",
       %{
         conn: conn
       } do
    user =
      %User{
        email: "passes@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    insert_pass(user.id, %{
      pass_name: "personal_valid_older",
      pass_type: "personal",
      occasions: 3,
      purchase_timestamp: DateTime.add(now, -3, :day),
      expiry_date: Date.add(Date.utc_today(), 10)
    })

    insert_pass(user.id, %{
      pass_name: "personal_invalid_newest",
      pass_type: "personal",
      occasions: 0,
      purchase_timestamp: DateTime.add(now, -1, :day),
      expiry_date: Date.add(Date.utc_today(), 10)
    })

    insert_pass(user.id, %{
      pass_name: "other_valid_latest",
      pass_type: "other",
      occasions: 0,
      purchase_timestamp: now,
      expiry_date: Date.add(Date.utc_today(), 20)
    })

    insert_pass(user.id, %{
      pass_name: "paros_valid_latest",
      pass_type: "paros",
      occasions: 2,
      purchase_timestamp: DateTime.add(now, -2, :day),
      expiry_date: Date.add(Date.utc_today(), 20)
    })

    conn = conn |> init_test_session(%{user_id: user.id}) |> get(~p"/berletek")
    html = html_response(conn, 200)
    doc = LazyHTML.from_document(html)

    recent_titles =
      doc
      |> LazyHTML.query("section.bg-neutral-950 .grid p.mt-2")
      |> Enum.map(fn node -> node |> LazyHTML.text() |> String.trim() end)

    assert "Personal valid older" in recent_titles
    assert "Páros valid latest" in recent_titles
    assert "Other valid latest" in recent_titles
    refute "Personal invalid newest" in recent_titles

    refute String.contains?(
             LazyHTML.text(doc),
             "Nincs meg berlet ebben a kategoriaban."
           )
  end

  test "berletek shows paros passes in personal section", %{conn: conn} do
    previous_campaign = Application.get_env(:luca_gymapp, :pass_discount_campaign)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :pass_discount_campaign, previous_campaign)
    end)

    Application.put_env(:luca_gymapp, :pass_discount_campaign, active_test_campaign())

    conn = get(conn, ~p"/berletek")
    html = html_response(conn, 200)
    doc = LazyHTML.from_document(html)

    personal_text =
      doc
      |> LazyHTML.query_by_id("passes-personal-section")
      |> LazyHTML.text()

    assert String.contains?(personal_text, "7 300 Ft")
    assert String.contains?(personal_text, "32 800 Ft")
    assert String.contains?(personal_text, "58 400 Ft")
  end

  test "purchase shows specific error when user already has active pass in category", %{
    conn: conn
  } do
    user =
      %User{
        email: "active-pass@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{
      pass_name: "10_alkalmas_berlet",
      pass_type: "personal",
      occasions: 5,
      expiry_date: Date.add(Date.utc_today(), 30)
    })

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/berletek/purchase", %{
        "pass_name" => "1_alkalmas_jegy",
        "payment_method" => "barion",
        "accept_aszf" => "true"
      })

    assert redirected_to(conn) == ~p"/berletek"

    assert Phoenix.Flash.get(conn.assigns.flash, :error)
  end

  test "purchase requires billing profile data before starting payment", %{conn: conn} do
    user =
      %User{
        email: "missing-billing@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second),
        name: nil,
        billing_country: nil,
        billing_zip: nil,
        billing_city: nil,
        billing_address: nil
      }
      |> Repo.insert!()

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/berletek/purchase", %{
        "pass_name" => "10_alkalmas_berlet",
        "accept_aszf" => "true"
      })

    assert redirected_to(conn) == ~p"/berletek"

    assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
             "A vásárláshoz töltsd ki a nevedet és a számlázási adatokat a profil oldalon."
  end

  test "personal booking too close shows preparation-time message", %{conn: conn} do
    user =
      %User{
        email: "personal-too-close@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{pass_name: "personal_close", pass_type: "personal", occasions: 1})

    start_time =
      DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(2 * 60 * 60, :second)

    end_time = DateTime.add(start_time, 60 * 60, :second)
    insert_calendar_slot("personal", start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/foglalas/personal", %{
        "start_time" => DateTime.to_iso8601(start_time),
        "end_time" => DateTime.to_iso8601(end_time)
      })

    assert redirected_to(conn) == ~p"/foglalas?type=personal&view=week"

    assert Phoenix.Flash.get(conn.assigns.flash, :error)
  end

  test "booking without valid pass shows a specific message", %{conn: conn} do
    user =
      %User{
        email: "no-valid-pass@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    start_time =
      DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(8 * 60 * 60, :second)

    end_time = DateTime.add(start_time, 60 * 60, :second)
    insert_calendar_slot("personal", start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/foglalas/personal", %{
        "start_time" => DateTime.to_iso8601(start_time),
        "end_time" => DateTime.to_iso8601(end_time)
      })

    assert redirected_to(conn) == ~p"/foglalas?type=personal&view=week"

    assert Phoenix.Flash.get(conn.assigns.flash, :error)
  end

  test "personal booking keeps selected week after successful booking", %{conn: conn} do
    user =
      %User{
        email: "personal-week-keep@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{pass_name: "personal_week_keep", pass_type: "personal", occasions: 1})

    slot_date = Date.add(Date.utc_today(), 14)
    start_time = DateTime.new!(slot_date, ~T[10:00:00], "Etc/UTC")
    end_time = DateTime.add(start_time, 60 * 60, :second)
    insert_calendar_slot("personal", start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/foglalas/personal", %{
        "start_time" => DateTime.to_iso8601(start_time),
        "end_time" => DateTime.to_iso8601(end_time),
        "week" => "2"
      })

    assert redirected_to(conn) == ~p"/foglalas?type=personal&view=week&week=2"
  end

  test "cross booking keeps selected week after successful booking", %{conn: conn} do
    user =
      %User{
        email: "cross-week-keep@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{pass_name: "cross_week_keep", pass_type: "cross", occasions: 1})

    slot_date = Date.add(Date.utc_today(), 14)
    start_time = DateTime.new!(slot_date, ~T[18:00:00], "Etc/UTC")
    end_time = DateTime.add(start_time, 60 * 60, :second)
    insert_calendar_slot("cross", start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/foglalas/cross", %{
        "start_time" => DateTime.to_iso8601(start_time),
        "end_time" => DateTime.to_iso8601(end_time),
        "week" => "2"
      })

    assert redirected_to(conn) == ~p"/foglalas?type=cross&view=week&week=2"
  end

  test "booking page lists all active passes in selected category", %{conn: conn} do
    user =
      %User{
        email: "multi-pass-booking@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{
      pass_name: "alpha_pass",
      pass_type: "personal",
      occasions: 1,
      purchase_timestamp: DateTime.add(DateTime.utc_now() |> DateTime.truncate(:second), -1, :day)
    })

    insert_pass(user.id, %{
      pass_name: "beta_pass",
      pass_type: "paros",
      occasions: 2,
      purchase_timestamp: DateTime.utc_now() |> DateTime.truncate(:second)
    })

    conn =
      conn |> init_test_session(%{user_id: user.id}) |> get(~p"/foglalas?type=personal&week=0")

    html = html_response(conn, 200)

    assert html =~ "Alpha pass"
    assert html =~ "Beta pass"
  end

  test "personal booking confirm modal shows pass selector when user has personal and paros passes",
       %{
         conn: conn
       } do
    user =
      %User{
        email: "personal-paros-selector@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{
      pass_name: "personal_selector_pass",
      pass_type: "personal",
      occasions: 2
    })

    insert_pass(user.id, %{pass_name: "paros_selector_pass", pass_type: "paros", occasions: 2})

    {start_time, end_time, week_offset} = future_slot_and_week()
    insert_calendar_slot("personal", start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> get(~p"/foglalas?type=personal&week=#{week_offset}")

    html = html_response(conn, 200)
    assert html =~ "Berlet kivalasztasa"
    assert html =~ ~s(name="pass_id")
    assert html =~ "Personal selector pass"
    assert Regex.match?(~r/selector pass/i, html)
  end

  test "personal booking uses selected paros pass and decrements only that pass", %{conn: conn} do
    user =
      %User{
        email: "personal-paros-selected-booking@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    personal_pass =
      insert_pass(user.id, %{
        pass_name: "selected_personal_pass",
        pass_type: "personal",
        occasions: 2
      })

    paros_pass =
      insert_pass(user.id, %{pass_name: "selected_paros_pass", pass_type: "paros", occasions: 2})

    slot_date = Date.add(Date.utc_today(), 2)
    start_time = DateTime.new!(slot_date, ~T[10:00:00], "Etc/UTC")
    end_time = DateTime.add(start_time, 60 * 60, :second)
    insert_calendar_slot("personal", start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/foglalas/personal", %{
        "start_time" => DateTime.to_iso8601(start_time),
        "end_time" => DateTime.to_iso8601(end_time),
        "pass_id" => paros_pass.pass_id
      })

    assert redirected_to(conn) == ~p"/foglalas?type=personal&view=week"

    booking =
      PersonalBooking
      |> Repo.all()
      |> Enum.find(&(&1.user_id == user.id))

    assert booking
    assert booking.pass_id == paros_pass.pass_id

    updated_personal = Repo.get_by!(SeasonPass, pass_id: personal_pass.pass_id)
    updated_paros = Repo.get_by!(SeasonPass, pass_id: paros_pass.pass_id)
    assert updated_personal.occasions == 2
    assert updated_paros.occasions == 1
  end

  test "users cannot navigate to previous week and week offset is clamped at current week", %{
    conn: conn
  } do
    user =
      %User{
        email: "week-clamp-user@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> get(~p"/foglalas?type=personal&week=-1")

    html = html_response(conn, 200)

    assert html =~ "cursor-not-allowed"
    refute html =~ ~s(href="/foglalas?type=personal&amp;week=-1")
  end

  test "admins can still navigate to previous week from current week", %{conn: conn} do
    admin =
      %User{
        email: "week-clamp-admin@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/foglalas?type=personal&week=0")

    html = html_response(conn, 200)

    assert html =~ ~s(href="/foglalas?type=personal&amp;week=-1")
  end

  test "admin can delete draft slot before upload and stays on selected week", %{conn: conn} do
    admin =
      %User{
        email: "draft-delete-admin@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday) |> Date.add(14)
    start_time = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    end_time = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")

    draft_slot = %CalendarSlot{slot_type: "personal", start_time: start_time, end_time: end_time}
    :ok = AdminDraftStore.add_slot(admin.id, :personal, draft_slot)
    draft_key = AdminDraftStore.slot_key(draft_slot)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/foglalas/admin/slot/delete", %{
        "admin_delete" => %{
          "type" => "personal",
          "slot_key" => draft_key,
          "draft_key" => draft_key,
          "week" => "2"
        }
      })

    assert redirected_to(conn) == ~p"/foglalas?type=personal&view=week&week=2"
    draft = Bookings.AdminDraftStore.list(admin.id, :personal)
    assert draft.adds == %{}
  end

  test "admin upload keeps selected week and persists draft slots", %{conn: conn} do
    admin =
      %User{
        email: "upload-week-admin@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday) |> Date.add(14)
    start_time = DateTime.new!(monday, ~T[09:00:00], "Etc/UTC")
    end_time = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")

    draft_slot = %CalendarSlot{slot_type: "personal", start_time: start_time, end_time: end_time}
    :ok = AdminDraftStore.add_slot(admin.id, :personal, draft_slot)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/foglalas/admin/upload", %{
        "admin_upload" => %{
          "type" => "personal",
          "week" => "2"
        }
      })

    assert redirected_to(conn) == ~p"/admin/foglalas?week=2"

    assert Repo.get_by(CalendarSlot,
             slot_type: "personal",
             start_time: start_time,
             end_time: end_time
           )
  end

  test "admin weekly upload does not delete already booked classes", %{conn: conn} do
    admin =
      %User{
        email: "weekly-upload-booked-protect-admin@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    booked_user =
      %User{
        email: "weekly-upload-booked-protect-user@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    start_time = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    end_time = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")

    slot = insert_calendar_slot("personal", start_time, end_time)

    pass =
      insert_pass(booked_user.id, %{
        pass_name: "weekly_upload_booked_protect",
        pass_type: "personal",
        occasions: 1
      })

    booking = insert_personal_booking(booked_user.id, pass.pass_id, start_time, end_time)
    :ok = AdminDraftStore.mark_delete(admin.id, :personal, slot.id)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/foglalas/admin/upload", %{
        "admin_upload" => %{
          "type" => "personal",
          "week" => "0"
        }
      })

    assert redirected_to(conn) == ~p"/foglalas?type=personal&view=week"
    assert Phoenix.Flash.get(conn.assigns.flash, :error)

    assert Repo.get(CalendarSlot, slot.id)
    assert Repo.get!(PersonalBooking, booking.id).status == "booked"
  end

  test "admin upload ignores stale deleted slots and still applies remaining drafts", %{
    conn: conn
  } do
    admin =
      %User{
        email: "stale-delete-upload-admin@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    deleted_start = DateTime.new!(monday, ~T[08:00:00], "Etc/UTC")
    deleted_end = DateTime.new!(monday, ~T[09:00:00], "Etc/UTC")
    added_start = DateTime.new!(monday, ~T[09:00:00], "Etc/UTC")
    added_end = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")

    deleted_slot = insert_calendar_slot("personal", deleted_start, deleted_end)

    added_slot = %CalendarSlot{
      slot_type: "personal",
      start_time: added_start,
      end_time: added_end
    }

    :ok = AdminDraftStore.mark_delete(admin.id, :personal, deleted_slot.id)
    {:ok, _} = Repo.delete(deleted_slot)
    :ok = AdminDraftStore.add_slot(admin.id, :personal, added_slot)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/foglalas/admin/upload", %{
        "admin_upload" => %{
          "type" => "personal",
          "week" => "0"
        }
      })

    assert redirected_to(conn) == ~p"/admin/foglalas?week=0"
    assert Phoenix.Flash.get(conn.assigns.flash, :info)

    assert Repo.get(CalendarSlot, deleted_slot.id) == nil

    assert Repo.get_by(CalendarSlot,
             slot_type: "personal",
             start_time: added_start,
             end_time: added_end
           )
  end

  test "admin upload next month fills both types and skips already occupied days", %{conn: conn} do
    admin =
      %User{
        email: "upload-next-month-admin@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    next_week_start =
      Date.utc_today()
      |> Date.add(7)
      |> Date.beginning_of_week(:monday)

    week_starts = Enum.map(0..3, fn offset -> Date.add(next_week_start, offset * 7) end)
    period_end = Date.add(next_week_start, 27)

    personal_template_slots =
      Enum.flat_map(week_starts, fn week_start ->
        Bookings.build_default_week_slots(:personal, week_start)
      end)

    cross_template_slots =
      Enum.flat_map(week_starts, fn week_start ->
        Bookings.build_default_week_slots(:cross, week_start)
      end)

    [occupied_personal_slot | _] = personal_template_slots
    [occupied_cross_slot | _] = cross_template_slots

    occupied_personal_date = DateTime.to_date(occupied_personal_slot.start_time)
    occupied_cross_date = DateTime.to_date(occupied_cross_slot.start_time)

    insert_calendar_slot(
      "personal",
      occupied_personal_slot.start_time,
      occupied_personal_slot.end_time
    )

    insert_calendar_slot("cross", occupied_cross_slot.start_time, occupied_cross_slot.end_time)

    expected_personal_new_count =
      personal_template_slots
      |> Enum.reject(&(DateTime.to_date(&1.start_time) == occupied_personal_date))
      |> length()

    expected_cross_new_count =
      cross_template_slots
      |> Enum.reject(&(DateTime.to_date(&1.start_time) == occupied_cross_date))
      |> length()

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/foglalas/admin/upload-next-month", %{
        "admin_upload" => %{
          "type" => "personal",
          "week" => "0"
        }
      })

    assert redirected_to(conn) == ~p"/foglalas?type=personal&view=week&week=0"

    in_period_slots =
      Repo.all(CalendarSlot)
      |> Enum.filter(fn slot ->
        slot_date = DateTime.to_date(slot.start_time)

        Date.compare(slot_date, next_week_start) != :lt and
          Date.compare(slot_date, period_end) != :gt
      end)

    personal_count = Enum.count(in_period_slots, &(&1.slot_type == "personal"))
    cross_count = Enum.count(in_period_slots, &(&1.slot_type == "cross"))

    assert personal_count == expected_personal_new_count + 1
    assert cross_count == expected_cross_new_count + 1

    personal_occupied_day_count =
      in_period_slots
      |> Enum.filter(&(&1.slot_type == "personal"))
      |> Enum.count(&(DateTime.to_date(&1.start_time) == occupied_personal_date))

    cross_occupied_day_count =
      in_period_slots
      |> Enum.filter(&(&1.slot_type == "cross"))
      |> Enum.count(&(DateTime.to_date(&1.start_time) == occupied_cross_date))

    assert personal_occupied_day_count == 1
    assert cross_occupied_day_count == 1
  end

  test "booking a past cross slot shows a specific message", %{conn: conn} do
    user =
      %User{
        email: "past-cross@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(user.id, %{pass_name: "cross_past", pass_type: "cross", occasions: 1})

    start_time =
      DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-2 * 60 * 60, :second)

    end_time = DateTime.add(start_time, 60 * 60, :second)
    insert_calendar_slot("cross", start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> post(~p"/foglalas/cross", %{
        "start_time" => DateTime.to_iso8601(start_time),
        "end_time" => DateTime.to_iso8601(end_time)
      })

    assert redirected_to(conn) == ~p"/foglalas?type=cross&view=week"

    assert Phoenix.Flash.get(conn.assigns.flash, :error)
  end

  test "cross slot shows full for non-booked user when capacity reached", %{conn: conn} do
    user =
      %User{
        email: "cross-viewer@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    {start_time, end_time, week_offset} = future_slot_and_week()
    insert_calendar_slot("cross", start_time, end_time)

    user_a =
      %User{
        email: "cross-full-a@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    user_b =
      %User{
        email: "cross-full-b@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    pass_a =
      insert_pass(user_a.id, %{pass_name: "cross_test_a", pass_type: "cross", occasions: 1})

    pass_b =
      insert_pass(user_b.id, %{pass_name: "cross_test_b", pass_type: "cross", occasions: 1})

    insert_cross_booking(user_a.id, pass_a.pass_id, start_time, end_time)
    insert_cross_booking(user_b.id, pass_b.pass_id, start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user.id})
      |> get(~p"/foglalas?type=cross&week=#{week_offset}")

    html = html_response(conn, 200)

    assert html =~ "MEGTELT"
    refute html =~ "Igen, foglalok"
  end

  test "personal slot shows occupied for non-booked user", %{conn: conn} do
    viewer =
      %User{
        email: "personal-viewer@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    booked_user =
      %User{
        email: "personal-booked@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    start_time = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    end_time = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")
    insert_calendar_slot("personal", start_time, end_time)

    pass =
      insert_pass(booked_user.id, %{
        pass_name: "personal_booked",
        pass_type: "personal",
        occasions: 1
      })

    insert_personal_booking(booked_user.id, pass.pass_id, start_time, end_time)

    conn =
      conn |> init_test_session(%{user_id: viewer.id}) |> get(~p"/foglalas?type=personal&week=0")

    html = html_response(conn, 200)

    refute html =~ "falseFoglalt"
    refute html =~ "Igen, foglalok"
  end

  test "cross slot shows booked for user even when capacity reached", %{conn: conn} do
    {start_time, end_time, week_offset} = future_slot_and_week()
    insert_calendar_slot("cross", start_time, end_time)

    user_a =
      %User{
        email: "cross-booked-a@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    user_b =
      %User{
        email: "cross-booked-b@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    pass_a =
      insert_pass(user_a.id, %{pass_name: "cross_booked_a", pass_type: "cross", occasions: 1})

    pass_b =
      insert_pass(user_b.id, %{pass_name: "cross_booked_b", pass_type: "cross", occasions: 1})

    insert_cross_booking(user_a.id, pass_a.pass_id, start_time, end_time)
    insert_cross_booking(user_b.id, pass_b.pass_id, start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: user_a.id})
      |> get(~p"/foglalas?type=cross&week=#{week_offset}")

    html = html_response(conn, 200)

    assert html =~ "Foglalva"
    assert html =~ "Lemond"
  end

  test "admin can cancel personal booking and user receives email", %{conn: conn} do
    admin =
      %User{
        email: "admin-personal-cancel@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    booked_user =
      %User{
        email: "booked-personal@example.com",
        password_hash: "hash",
        name: "Booked Personal",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    start_time = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    end_time = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")

    pass =
      insert_pass(booked_user.id, %{
        pass_name: "admin_cancel_personal",
        pass_type: "personal",
        occasions: 0
      })

    booking =
      %PersonalBooking{}
      |> PersonalBooking.changeset(%{
        user_name: "Booked Personal",
        start_time: start_time,
        end_time: end_time,
        booking_timestamp: DateTime.utc_now() |> DateTime.truncate(:second),
        status: "booked",
        pass_id: pass.pass_id
      })
      |> Ecto.Changeset.put_change(:user_id, booked_user.id)
      |> Repo.insert!()

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/foglalas/admin/booking/delete", %{
        "admin_booking_delete" => %{
          "type" => "personal",
          "booking_id" => Integer.to_string(booking.id),
          "week" => "0"
        }
      })

    assert redirected_to(conn) == ~p"/admin/foglalas?week=0"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) == "A foglalas torolve lett."

    cancelled = Repo.get!(PersonalBooking, booking.id)
    assert cancelled.status == "cancelled"

    reloaded_pass = Repo.get_by!(SeasonPass, pass_id: pass.pass_id)
    assert reloaded_pass.occasions == 1

    assert_email_sent(to: {booked_user.name, booked_user.email})
  end

  test "admin foglalasok lists booked slots before open slots within a day", %{conn: conn} do
    admin =
      %User{
        email: "admin-day-order@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    booked_user_a =
      %User{
        email: "booked-a-day-order@example.com",
        password_hash: "hash",
        name: "Booked A",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    booked_user_b =
      %User{
        email: "booked-b-day-order@example.com",
        password_hash: "hash",
        name: "Booked B",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday)

    start_booked_early = DateTime.new!(monday, ~T[09:00:00], "Etc/UTC")
    end_booked_early = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    start_open = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    end_open = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")
    start_booked_late = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")
    end_booked_late = DateTime.new!(monday, ~T[12:00:00], "Etc/UTC")

    insert_calendar_slot("personal", start_booked_early, end_booked_early)
    insert_calendar_slot("personal", start_open, end_open)
    insert_calendar_slot("personal", start_booked_late, end_booked_late)

    pass_a =
      insert_pass(booked_user_a.id, %{
        pass_name: "order_personal_a",
        pass_type: "personal",
        occasions: 1
      })

    pass_b =
      insert_pass(booked_user_b.id, %{
        pass_name: "order_personal_b",
        pass_type: "personal",
        occasions: 1
      })

    insert_personal_booking(
      booked_user_a.id,
      pass_a.pass_id,
      start_booked_early,
      end_booked_early
    )

    insert_personal_booking(booked_user_b.id, pass_b.pass_id, start_booked_late, end_booked_late)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/admin/foglalas?week=0")

    html = html_response(conn, 200)

    assert {early_idx, _} = :binary.match(html, "09:00 - 10:00")
    assert {late_idx, _} = :binary.match(html, "11:00 - 12:00")
    assert {open_idx, _} = :binary.match(html, "10:00 - 11:00")
    assert early_idx < late_idx
    assert late_idx < open_idx
  end

  test "admin bookings page shows user selector", %{conn: conn} do
    admin =
      %User{
        email: "admin-selector-visible@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    target_user =
      %User{
        email: "selector-user@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/admin/foglalas?week=0")

    html = html_response(conn, 200)
    doc = LazyHTML.from_document(html)
    selector = LazyHTML.query_by_id(doc, "admin-booking-user-id")
    type_selector = LazyHTML.query_by_id(doc, "admin-booking-type")
    pass_selector = LazyHTML.query_by_id(doc, "admin-booking-pass-id")
    option_labels = selector |> LazyHTML.query("option") |> Enum.map(&LazyHTML.text/1)

    assert LazyHTML.tag(selector) == ["select"]
    assert LazyHTML.tag(type_selector) == ["select"]
    assert LazyHTML.tag(pass_selector) == ["select"]
    assert Enum.any?(option_labels, &String.contains?(&1, target_user.email))
    selection_form = LazyHTML.query_by_id(doc, "admin-booking-selection-form")
    user_offset = LazyHTML.query_by_id(doc, "admin-booking-user-offset")

    assert LazyHTML.attribute(selection_form, "data-pass-options-url") == [
             "/admin/foglalas/pass-options"
           ]

    assert LazyHTML.attribute(user_offset, "value") == ["0"]
  end

  test "admin bookings user selector pages 20 at a time and keeps the selected page", %{
    conn: conn
  } do
    {admin, _users} = insert_admin_picker_data(45)

    first_page =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/admin/foglalas?week=0")

    first_doc = first_page |> html_response(200) |> LazyHTML.from_document()
    first_options = LazyHTML.query(first_doc, "#admin-booking-user-id option")
    next_link = LazyHTML.query_by_id(first_doc, "admin-booking-user-next")
    previous_button = LazyHTML.query_by_id(first_doc, "admin-booking-user-previous")

    assert Enum.count(first_options) == 21
    assert LazyHTML.attribute(next_link, "href") == ["/admin/foglalas?week=0&user_offset=20"]
    assert LazyHTML.attribute(previous_button, "disabled") == [""]

    second_page =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/admin/foglalas?week=0&user_offset=20")

    second_doc = second_page |> html_response(200) |> LazyHTML.from_document()
    second_options = LazyHTML.query(second_doc, "#admin-booking-user-id option")
    second_labels = Enum.map(second_options, &LazyHTML.text/1)
    previous_link = LazyHTML.query_by_id(second_doc, "admin-booking-user-previous")
    next_link = LazyHTML.query_by_id(second_doc, "admin-booking-user-next")
    user_offset = LazyHTML.query_by_id(second_doc, "admin-booking-user-offset")

    assert Enum.count(second_options) == 21
    assert Enum.any?(second_labels, &String.starts_with?(&1, "picker-20-"))
    assert Enum.any?(second_labels, &String.starts_with?(&1, "picker-39-"))
    refute Enum.any?(second_labels, &String.starts_with?(&1, "picker-19-"))
    refute Enum.any?(second_labels, &String.starts_with?(&1, "picker-40-"))
    assert LazyHTML.attribute(previous_link, "href") == ["/admin/foglalas?week=0&user_offset=0"]
    assert LazyHTML.attribute(user_offset, "value") == ["20"]

    assert LazyHTML.attribute(next_link, "href") == [
             "/admin/foglalas?week=0&user_offset=40"
           ]

    last_page =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/admin/foglalas?week=0&user_offset=40")

    last_doc = last_page |> html_response(200) |> LazyHTML.from_document()
    last_options = LazyHTML.query(last_doc, "#admin-booking-user-id option")
    last_next_button = LazyHTML.query_by_id(last_doc, "admin-booking-user-next")
    last_previous_link = LazyHTML.query_by_id(last_doc, "admin-booking-user-previous")

    assert Enum.count(last_options) == 7

    assert LazyHTML.attribute(last_previous_link, "href") == [
             "/admin/foglalas?week=0&user_offset=20"
           ]

    assert LazyHTML.attribute(last_next_button, "disabled") == [""]
  end

  test "admin bookings pass selector shows only active appropriate passes for selected type", %{
    conn: conn
  } do
    admin =
      %User{
        email: "admin-pass-filter@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    user =
      %User{
        email: "pass-filter-user@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    active_personal =
      insert_pass(user.id, %{
        pass_name: "personal_active_for_selector",
        pass_type: "personal",
        occasions: 2,
        expiry_date: Date.add(Date.utc_today(), 15)
      })

    _active_paros =
      insert_pass(user.id, %{
        pass_name: "paros_active_for_selector",
        pass_type: "paros",
        occasions: 2,
        expiry_date: Date.add(Date.utc_today(), 15)
      })

    _expired_personal =
      insert_pass(user.id, %{
        pass_name: "personal_expired_for_selector",
        pass_type: "personal",
        occasions: 2,
        expiry_date: Date.add(Date.utc_today(), -1)
      })

    active_cross =
      insert_pass(user.id, %{
        pass_name: "cross_active_for_selector",
        pass_type: "cross",
        occasions: 2,
        expiry_date: Date.add(Date.utc_today(), 15)
      })

    _zero_cross =
      insert_pass(user.id, %{
        pass_name: "cross_zero_for_selector",
        pass_type: "cross",
        occasions: 0,
        expiry_date: Date.add(Date.utc_today(), 15)
      })

    personal_conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(
        ~p"/admin/foglalas?week=0&user_id=#{user.id}&type=personal&pass_id=#{active_personal.pass_id}"
      )

    personal_html = html_response(personal_conn, 200)
    personal_doc = LazyHTML.from_document(personal_html)

    personal_option_labels =
      personal_doc
      |> LazyHTML.query("#admin-booking-pass-id option")
      |> Enum.map(&LazyHTML.text/1)

    assert Enum.any?(
             personal_option_labels,
             &String.contains?(&1, "Personal active for selector")
           )

    assert length(personal_option_labels) == 3

    refute Enum.any?(
             personal_option_labels,
             &String.contains?(&1, "Personal expired for selector")
           )

    refute Enum.any?(personal_option_labels, &String.contains?(&1, "Cross active for selector"))

    cross_conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(
        ~p"/admin/foglalas?week=0&user_id=#{user.id}&type=cross&pass_id=#{active_cross.pass_id}"
      )

    cross_html = html_response(cross_conn, 200)
    cross_doc = LazyHTML.from_document(cross_html)

    cross_option_labels =
      cross_doc
      |> LazyHTML.query("#admin-booking-pass-id option")
      |> Enum.map(&LazyHTML.text/1)

    assert Enum.any?(cross_option_labels, &String.contains?(&1, "Cross active for selector"))
    refute Enum.any?(cross_option_labels, &String.contains?(&1, "Cross zero for selector"))
    refute Enum.any?(cross_option_labels, &String.contains?(&1, "Personal active for selector"))
    refute Enum.any?(cross_option_labels, &Regex.match?(~r/ros active for selector/i, &1))
  end

  test "admin booking button appears on free slots for personal, paros and cross", %{conn: conn} do
    admin =
      %User{
        email: "admin-free-slot-book-button@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    target_user =
      %User{
        email: "free-slot-target@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    personal_pass =
      insert_pass(target_user.id, %{
        pass_name: "free_slot_personal_pass",
        pass_type: "personal",
        occasions: 2
      })

    cross_pass =
      insert_pass(target_user.id, %{
        pass_name: "free_slot_cross_pass",
        pass_type: "cross",
        occasions: 2
      })

    paros_pass =
      insert_pass(target_user.id, %{
        pass_name: "free_slot_paros_pass",
        pass_type: "paros",
        occasions: 2
      })

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    personal_start = DateTime.new!(monday, ~T[09:00:00], "Etc/UTC")
    personal_end = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    cross_start = DateTime.new!(monday, ~T[17:00:00], "Etc/UTC")
    cross_end = DateTime.new!(monday, ~T[18:00:00], "Etc/UTC")

    personal_slot = insert_calendar_slot("personal", personal_start, personal_end)
    cross_slot = insert_calendar_slot("cross", cross_start, cross_end)

    personal_conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(
        ~p"/admin/foglalas?week=0&user_id=#{target_user.id}&type=personal&pass_id=#{personal_pass.pass_id}"
      )

    personal_html = html_response(personal_conn, 200)

    assert personal_html =~ ~s(id="admin-book-personal-slot-#{personal_slot.id}")
    refute personal_html =~ ~s(id="admin-book-cross-slot-#{cross_slot.id}")

    paros_conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(
        ~p"/admin/foglalas?week=0&user_id=#{target_user.id}&type=personal&pass_id=#{paros_pass.pass_id}"
      )

    paros_html = html_response(paros_conn, 200)
    assert paros_html =~ ~s(id="admin-book-personal-slot-#{personal_slot.id}")
    refute paros_html =~ ~s(id="admin-book-cross-slot-#{cross_slot.id}")

    cross_conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(
        ~p"/admin/foglalas?week=0&user_id=#{target_user.id}&type=cross&pass_id=#{cross_pass.pass_id}"
      )

    cross_html = html_response(cross_conn, 200)
    assert cross_html =~ ~s(id="admin-book-cross-slot-#{cross_slot.id}")
    refute cross_html =~ ~s(id="admin-book-personal-slot-#{personal_slot.id}")
  end

  test "admin booking button appears when selection is submitted as nested form params", %{
    conn: conn
  } do
    admin =
      %User{
        email: "admin-nested-selection@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    target_user =
      %User{
        email: "nested-selection-target@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    personal_pass =
      insert_pass(target_user.id, %{
        pass_name: "nested_selection_personal_pass",
        pass_type: "personal",
        occasions: 2
      })

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    personal_start = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")
    personal_end = DateTime.new!(monday, ~T[12:00:00], "Etc/UTC")
    personal_slot = insert_calendar_slot("personal", personal_start, personal_end)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/admin/foglalas", %{
        "admin_booking_selection" => %{
          "week" => "0",
          "user_id" => Integer.to_string(target_user.id),
          "type" => "personal",
          "pass_id" => personal_pass.pass_id
        }
      })

    html = html_response(conn, 200)
    assert html =~ ~s(id="admin-book-personal-slot-#{personal_slot.id}")
  end

  test "admin booking infers personal calendar from selected paros pass when type is missing", %{
    conn: conn
  } do
    admin =
      %User{
        email: "admin-infer-paros-type@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    target_user =
      %User{
        email: "infer-paros-type-target@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    paros_pass =
      insert_pass(target_user.id, %{
        pass_name: "infer_paros_type_pass",
        pass_type: "paros",
        occasions: 2
      })

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    personal_start = DateTime.new!(monday, ~T[13:00:00], "Etc/UTC")
    personal_end = DateTime.new!(monday, ~T[14:00:00], "Etc/UTC")
    personal_slot = insert_calendar_slot("personal", personal_start, personal_end)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(~p"/admin/foglalas", %{
        "admin_booking_selection" => %{
          "week" => "0",
          "user_id" => Integer.to_string(target_user.id),
          "pass_id" => paros_pass.pass_id
        }
      })

    html = html_response(conn, 200)
    assert html =~ ~s(id="admin-book-personal-slot-#{personal_slot.id}")
  end

  test "admin booking button does not appear on fully booked personal and cross slots", %{
    conn: conn
  } do
    admin =
      %User{
        email: "admin-full-slot-no-button@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    target_user =
      %User{
        email: "full-slot-target@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    personal_pass =
      insert_pass(target_user.id, %{
        pass_name: "full_slot_personal_pass",
        pass_type: "personal",
        occasions: 2
      })

    cross_pass =
      insert_pass(target_user.id, %{
        pass_name: "full_slot_cross_pass",
        pass_type: "cross",
        occasions: 2
      })

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    personal_start = DateTime.new!(monday, ~T[10:00:00], "Etc/UTC")
    personal_end = DateTime.new!(monday, ~T[11:00:00], "Etc/UTC")
    cross_start = DateTime.new!(monday, ~T[18:00:00], "Etc/UTC")
    cross_end = DateTime.new!(monday, ~T[19:00:00], "Etc/UTC")

    personal_slot = insert_calendar_slot("personal", personal_start, personal_end)
    cross_slot = insert_calendar_slot("cross", cross_start, cross_end)

    personal_booked_user =
      %User{
        email: "full-slot-personal-booked@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    personal_booked_pass =
      insert_pass(personal_booked_user.id, %{
        pass_name: "full_slot_personal_booked_pass",
        pass_type: "personal",
        occasions: 1
      })

    insert_personal_booking(
      personal_booked_user.id,
      personal_booked_pass.pass_id,
      personal_start,
      personal_end
    )

    cross_capacity = Application.get_env(:luca_gymapp, :cross_max_overlap, 8)

    Enum.each(1..cross_capacity, fn idx ->
      booked_user =
        %User{
          email: "full-slot-cross-booked-#{idx}@example.com",
          password_hash: "hash",
          email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
        }
        |> Repo.insert!()

      booked_pass =
        insert_pass(booked_user.id, %{
          pass_name: "full_slot_cross_booked_pass_#{idx}",
          pass_type: "cross",
          occasions: 1
        })

      insert_cross_booking(booked_user.id, booked_pass.pass_id, cross_start, cross_end)
    end)

    personal_conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(
        ~p"/admin/foglalas?week=0&user_id=#{target_user.id}&type=personal&pass_id=#{personal_pass.pass_id}"
      )

    personal_html = html_response(personal_conn, 200)

    refute personal_html =~ ~s(id="admin-book-personal-slot-#{personal_slot.id}")

    cross_conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> get(
        ~p"/admin/foglalas?week=0&user_id=#{target_user.id}&type=cross&pass_id=#{cross_pass.pass_id}"
      )

    cross_html = html_response(cross_conn, 200)
    refute cross_html =~ ~s(id="admin-book-cross-slot-#{cross_slot.id}")
  end

  test "admin can book past near and far personal slots and pass loses occasions", %{conn: conn} do
    admin =
      %User{
        email: "admin-time-window-bypass@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    target_user =
      %User{
        email: "time-window-target@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    pass =
      insert_pass(target_user.id, %{
        pass_name: "admin_time_window_bypass_pass",
        pass_type: "personal",
        occasions: 3,
        expiry_date: Date.add(Date.utc_today(), 20)
      })

    now = DateTime.utc_now() |> DateTime.truncate(:second)
    past_start = DateTime.add(now, -2 * 60 * 60, :second)
    near_start = DateTime.add(now, 2 * 60 * 60, :second)
    far_start = DateTime.add(now, 24 * 60 * 60, :second)

    past_end = DateTime.add(past_start, 60 * 60, :second)
    near_end = DateTime.add(near_start, 60 * 60, :second)
    far_end = DateTime.add(far_start, 60 * 60, :second)

    insert_calendar_slot("personal", past_start, past_end)
    insert_calendar_slot("personal", near_start, near_end)
    insert_calendar_slot("personal", far_start, far_end)

    Enum.each(
      [{past_start, past_end}, {near_start, near_end}, {far_start, far_end}],
      fn {start_time, end_time} ->
        conn =
          conn
          |> init_test_session(%{user_id: admin.id})
          |> post(~p"/foglalas/admin/booking/create", %{
            "admin_booking_create" => %{
              "type" => "personal",
              "user_id" => Integer.to_string(target_user.id),
              "pass_id" => pass.pass_id,
              "start_time" => DateTime.to_iso8601(start_time),
              "end_time" => DateTime.to_iso8601(end_time),
              "week" => "0",
              "selected_type" => "personal"
            }
          })

        assert redirected_to(conn) ==
                 "/admin/foglalas?pass_id=#{pass.pass_id}&type=personal&user_id=#{target_user.id}&week=0"
      end
    )

    booking_count =
      PersonalBooking
      |> Repo.all()
      |> Enum.count(&(&1.user_id == target_user.id and &1.status == "booked"))

    assert booking_count == 3

    updated_pass = Repo.get_by!(SeasonPass, pass_id: pass.pass_id)
    assert updated_pass.occasions == 0
  end

  test "admin can cancel cross booking and user receives email", %{conn: conn} do
    admin =
      %User{
        email: "admin-cross-cancel@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    booked_user =
      %User{
        email: "booked-cross@example.com",
        password_hash: "hash",
        name: "Booked Cross",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    monday = Date.beginning_of_week(Date.utc_today(), :monday)
    start_time = DateTime.new!(monday, ~T[17:00:00], "Etc/UTC")
    end_time = DateTime.new!(monday, ~T[18:00:00], "Etc/UTC")

    pass =
      insert_pass(booked_user.id, %{
        pass_name: "admin_cancel_cross",
        pass_type: "cross",
        occasions: 0
      })

    booking = insert_cross_booking(booked_user.id, pass.pass_id, start_time, end_time)

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/foglalas/admin/booking/delete", %{
        "admin_booking_delete" => %{
          "type" => "cross",
          "booking_id" => Integer.to_string(booking.id),
          "week" => "0"
        }
      })

    assert redirected_to(conn) == ~p"/admin/foglalas?week=0"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) == "A foglalas torolve lett."

    cancelled = Repo.get!(CrossBooking, booking.id)
    assert cancelled.status == "cancelled"

    reloaded_pass = Repo.get_by!(SeasonPass, pass_id: pass.pass_id)
    assert reloaded_pass.occasions == 1

    assert_email_sent(to: {booked_user.name, booked_user.email})
  end

  test "admin purchase shows specific error when target user already has active pass", %{
    conn: conn
  } do
    admin =
      %User{
        email: "admin-pass-error@example.com",
        password_hash: "hash",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    target_user =
      %User{
        email: "target-pass-error@example.com",
        password_hash: "hash",
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    insert_pass(target_user.id, %{
      pass_name: "10_alkalmas_berlet",
      pass_type: "personal",
      occasions: 3,
      expiry_date: Date.add(Date.utc_today(), 30)
    })

    conn =
      conn
      |> init_test_session(%{user_id: admin.id})
      |> post(~p"/berletek/admin/purchase", %{
        "admin_purchase" => %{
          "user_id" => Integer.to_string(target_user.id),
          "pass_name" => "1_alkalmas_jegy"
        }
      })

    assert redirected_to(conn) == ~p"/berletek"

    assert Phoenix.Flash.get(conn.assigns.flash, :error)
  end

  defp insert_pass(user_id, attrs) do
    %SeasonPass{}
    |> SeasonPass.changeset(
      Map.merge(
        %{
          pass_id: Ecto.UUID.generate(),
          pass_name: "default_pass",
          pass_type: "personal",
          payment_method: "cash",
          occasions: 1,
          purchase_timestamp: DateTime.utc_now() |> DateTime.truncate(:second),
          purchase_price: 10_000,
          expiry_date: Date.add(Date.utc_today(), 30),
          user_id: user_id
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp insert_admin_picker_data(count) do
    suffix = System.unique_integer([:positive])

    admin =
      %User{
        email: "zz-admin-picker-#{suffix}@example.test",
        admin: true,
        email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

    users =
      Enum.map(0..(count - 1), fn index ->
        padded_index = String.pad_leading(Integer.to_string(index), 2, "0")

        %User{
          email: "picker-#{padded_index}-#{suffix}@example.test",
          name: "Picker #{padded_index}"
        }
        |> Repo.insert!()
      end)

    {admin, users}
  end

  defp active_test_campaign do
    today = Date.utc_today()

    %{
      name: "test_active",
      starts_on: Date.add(today, -1),
      ends_on: Date.add(today, 1),
      default_percent: 27,
      overrides: %{"5_alkalmas_kezdo" => 50}
    }
  end

  defp insert_calendar_slot(slot_type, %DateTime{} = start_time, %DateTime{} = end_time) do
    %CalendarSlot{}
    |> CalendarSlot.changeset(%{
      slot_type: slot_type,
      start_time: start_time,
      end_time: end_time
    })
    |> Repo.insert!()
  end

  defp insert_cross_booking(user_id, pass_id, %DateTime{} = start_time, %DateTime{} = end_time) do
    %CrossBooking{}
    |> CrossBooking.changeset(%{
      user_name: "Cross User",
      start_time: start_time,
      end_time: end_time,
      booking_timestamp: DateTime.utc_now() |> DateTime.truncate(:second),
      status: "booked",
      pass_id: pass_id
    })
    |> Ecto.Changeset.put_change(:user_id, user_id)
    |> Repo.insert!()
  end

  defp insert_personal_booking(user_id, pass_id, %DateTime{} = start_time, %DateTime{} = end_time) do
    %LucaGymapp.Bookings.PersonalBooking{}
    |> LucaGymapp.Bookings.PersonalBooking.changeset(%{
      user_name: "Personal User",
      start_time: start_time,
      end_time: end_time,
      booking_timestamp: DateTime.utc_now() |> DateTime.truncate(:second),
      status: "booked",
      pass_id: pass_id
    })
    |> Ecto.Changeset.put_change(:user_id, user_id)
    |> Repo.insert!()
  end

  defp future_slot_and_week do
    start_time =
      DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(2 * 60 * 60, :second)

    end_time = DateTime.add(start_time, 60 * 60, :second)
    week_offset = Date.diff(DateTime.to_date(start_time), Date.utc_today()) |> div(7)

    {start_time, end_time, week_offset}
  end
end
