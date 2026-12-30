defmodule LucaGymappWeb.PageController do
  use LucaGymappWeb, :controller

  alias LucaGymapp.Accounts
  alias LucaGymapp.Booking
  alias LucaGymapp.Bookings
  alias LucaGymapp.Notifications
  alias LucaGymapp.Payments
  alias LucaGymapp.SeasonPasses
  require Logger

  @admin_user_page_size 20

  def home(conn, _params) do
    form = Phoenix.Component.to_form(%{"email" => "", "password" => ""}, as: :user)
    {conn, current_user} = current_user_from_session(conn)
    current_user_is_admin = current_user && current_user.admin

    render(conn, :home,
      form: form,
      current_user: current_user,
      current_user_is_admin: current_user_is_admin,
      campaign_active: SeasonPasses.campaign_active?(),
      campaign_dates: SeasonPasses.campaign_dates()
    )
  end

  def rolam(conn, _params) do
    {conn, current_user} = current_user_from_session(conn)
    current_user_is_admin = !!(current_user && current_user.admin)

    render(conn, :rolam,
      current_user: current_user,
      current_user_is_admin: current_user_is_admin
    )
  end

  def berletek(conn, params) do
    form = Phoenix.Component.to_form(%{"email" => "", "password" => ""}, as: :user)
    {conn, current_user} = current_user_from_session(conn)
    current_user_id = current_user && current_user.id
    is_admin = !!(current_user && current_user.admin)
    season_passes = SeasonPasses.list_type_definitions()
    season_pass_categories = SeasonPasses.group_by_category(season_passes)

    recent_passes =
      if current_user_id do
        SeasonPasses.latest_passes_by_type(current_user_id)
      else
        %{personal: nil, paros: nil, cross: nil, other: nil}
      end

    admin_users_offset =
      if is_admin do
        params
        |> Map.get("user_offset", "0")
        |> normalized_admin_user_offset()
      else
        0
      end

    {admin_users, admin_users_has_more?} =
      if is_admin do
        Accounts.paginate_users_for_admin_select(admin_users_offset, @admin_user_page_size)
      else
        {[], false}
      end

    admin_pass_options = Enum.map(season_passes, fn pass -> {pass.name, pass.type} end)
    admin_form = Phoenix.Component.to_form(%{}, as: :admin_purchase)
    admin_users_range = admin_users_range(admin_users_offset, admin_users)

    render(conn, :berletek,
      form: form,
      current_user: current_user_id,
      current_user_is_admin: is_admin,
      season_pass_categories: season_pass_categories,
      recent_passes: recent_passes,
      admin_users: admin_users,
      admin_users_has_more: admin_users_has_more?,
      admin_user_page_size: @admin_user_page_size,
      admin_users_offset: admin_users_offset,
      admin_users_previous_offset: max(admin_users_offset - @admin_user_page_size, 0),
      admin_users_next_offset: admin_users_offset + @admin_user_page_size,
      admin_users_range: admin_users_range,
      admin_pass_options: admin_pass_options,
      admin_form: admin_form,
      campaign_active: SeasonPasses.campaign_active?(),
      campaign_dates: SeasonPasses.campaign_dates()
    )
  end

  def booking(conn, params) do
    {conn, current_user} = current_user_from_session(conn)
    current_user_id = current_user && current_user.id
    is_admin = !!(current_user && current_user.admin)

    type =
      case params["type"] do
        "cross" -> :cross
        _ -> :personal
      end

    view = :week

    today = Date.utc_today()
    week_offset = params["week"] |> parse_week_offset() |> normalize_week_offset(is_admin)
    base_date = Date.add(today, week_offset * 7)
    {week_start, week_end} = Booking.week_range(base_date)

    slots = Bookings.list_calendar_slots_for_week(type, week_start, week_end)

    {slots, draft_add_keys, draft_change_count} =
      if is_admin && current_user_id do
        draft = Bookings.AdminDraftStore.list(current_user_id, type)
        filtered_slots = Enum.reject(slots, &MapSet.member?(draft.deletes, &1.id))

        week_start_dt = DateTime.new!(week_start, ~T[00:00:00], "Etc/UTC")
        week_end_dt = DateTime.new!(Date.add(week_end, 1), ~T[00:00:00], "Etc/UTC")

        existing_keys =
          filtered_slots
          |> Enum.map(&slot_key_from_slot/1)
          |> MapSet.new()

        draft_adds =
          draft.adds
          |> Map.values()
          |> Enum.filter(fn slot ->
            DateTime.compare(slot.start_time, week_start_dt) != :lt and
              DateTime.compare(slot.start_time, week_end_dt) == :lt
          end)
          |> Enum.reject(fn slot -> MapSet.member?(existing_keys, slot_key_from_slot(slot)) end)

        draft_keys =
          draft_adds
          |> Enum.map(&slot_key_from_slot/1)
          |> MapSet.new()

        changes_count = map_size(draft.adds) + MapSet.size(draft.deletes)

        {filtered_slots ++ draft_adds, draft_keys, changes_count}
      else
        {slots, MapSet.new(), 0}
      end

    ordered_days =
      slots
      |> Booking.ordered_days_from_slots(week_start)
      |> filter_visible_booking_days(today, week_offset, is_admin)

    booked_slot_keys =
      if current_user_id do
        case type do
          :personal -> Bookings.list_personal_booked_slot_keys(current_user_id)
          :cross -> Bookings.list_cross_booked_slot_keys(current_user_id)
        end
      else
        MapSet.new()
      end

    full_slot_keys =
      case type do
        :cross -> Bookings.list_cross_full_slot_keys(week_start, week_end)
        :personal -> Bookings.list_personal_taken_slot_keys(week_start, week_end)
        _ -> MapSet.new()
      end

    admin_slot_form = Phoenix.Component.to_form(%{}, as: :admin_slot)
    admin_publish_form = Phoenix.Component.to_form(%{}, as: :admin_publish)
    admin_delete_form = Phoenix.Component.to_form(%{}, as: :admin_delete)
    admin_upload_form = Phoenix.Component.to_form(%{}, as: :admin_upload)

    current_passes =
      if current_user_id do
        case type do
          :personal -> SeasonPasses.active_passes_for_booking_type(current_user_id, "personal")
          :cross -> SeasonPasses.active_passes_by_type(current_user_id, "cross")
        end
      else
        []
      end

    personal_booking_pass_options =
      current_passes
      |> Enum.map(fn pass ->
        {
          "#{SeasonPasses.display_name(pass.pass_name)} - #{pass.occasions} alkalom - lejarat: #{Booking.format_date(pass.expiry_date)}",
          pass.pass_id
        }
      end)

    render(conn, :booking,
      current_user: current_user_id,
      current_user_is_admin: is_admin,
      booking_type: type,
      booking_view: view,
      booking_days: ordered_days,
      booking_availability: %{},
      booked_slot_keys: booked_slot_keys,
      full_slot_keys: full_slot_keys,
      can_go_previous_week: is_admin or week_offset > 0,
      week_offset: week_offset,
      week_start: week_start,
      week_end: week_end,
      admin_slot_form: admin_slot_form,
      admin_publish_form: admin_publish_form,
      admin_delete_form: admin_delete_form,
      admin_upload_form: admin_upload_form,
      current_passes: current_passes,
      personal_booking_pass_options: personal_booking_pass_options,
      draft_add_keys: draft_add_keys,
      admin_draft_changes: draft_change_count
    )
  end

  def verify_coupon(conn, %{"pass_name" => pass_name, "coupon_code" => coupon_code}) do
    case SeasonPasses.list_type_definitions() |> Enum.find(&(&1.type == pass_name)) do
      nil ->
        json(conn, %{valid: false, message: "Érvénytelen kuponkód."})

      pass ->
        case SeasonPasses.coupon_selection(
               pass.base_price_huf,
               coupon_code,
               pass.type
             ) do
          {:campaign, price_huf} ->
            if SeasonPasses.coupon_discount(coupon_code) do
              json(conn, %{valid: true, price_huf: price_huf, message: "Kuponkód elfogadva."})
            else
              json(conn, %{valid: false, message: "Érvénytelen kuponkód."})
            end

          {:coupon, price_huf} ->
            json(conn, %{valid: true, price_huf: price_huf, message: "Kuponkód elfogadva."})

          {:campaign_worse_than_coupon, price_huf} ->
            json(conn, %{
              valid: false,
              price_huf: price_huf,
              message: "Az alap kedvezmény jobb ár, ezért a kupon jelenleg nem használható."
            })
        end
    end
  end

  def verify_coupon(conn, _params),
    do: json(conn, %{valid: false, message: "Érvénytelen kuponkód."})

  def aszf(conn, params) do
    return_to = params |> Map.get("return_to") |> normalize_return_to()
    aszf_content = load_aszf_draft_content()

    render(conn, :aszf, aszf_content: aszf_content, return_to: return_to)
  end

  def adatkezelesi_tajekoztato(conn, params) do
    return_to = params |> Map.get("return_to") |> normalize_return_to()
    adatkezelesi_tajekoztato_content = load_adatkezelesi_tajekoztato_draft_content()

    render(conn, :adatkezelesi_tajekoztato,
      adatkezelesi_tajekoztato_content: adatkezelesi_tajekoztato_content,
      return_to: return_to
    )
  end

  def admin_bookings(conn, params) do
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin do
      selection_params = Map.get(params, "admin_booking_selection", %{})

      week_offset =
        parse_week_offset(admin_booking_selection_param(params, selection_params, "week"))

      base_date = Date.add(Date.utc_today(), week_offset * 7)
      {week_start, week_end} = Booking.week_range(base_date)

      admin_users_offset =
        selection_params
        |> Map.get("user_offset", Map.get(params, "user_offset", "0"))
        |> normalized_admin_user_offset()

      {admin_users, admin_users_has_more?} =
        Accounts.paginate_users_for_admin_select(admin_users_offset, @admin_user_page_size)

      selected_user_id =
        parse_optional_integer(admin_booking_selection_param(params, selection_params, "user_id"))

      selected_user = selected_admin_user(selected_user_id)

      selected_pass_param = admin_booking_selection_param(params, selection_params, "pass_id")

      selected_active_pass =
        selected_active_admin_booking_pass(selected_user, selected_pass_param)

      inferred_booking_type =
        case selected_active_pass do
          %{pass_type: "cross"} -> "cross"
          %{pass_type: pass_type} when pass_type in ["personal", "paros"] -> "personal"
          _ -> nil
        end

      selected_booking_type =
        parse_admin_booking_type(admin_booking_selection_param(params, selection_params, "type")) ||
          inferred_booking_type

      passes =
        case selected_user do
          nil ->
            []

          user ->
            case selected_booking_type do
              "personal" -> SeasonPasses.active_passes_for_booking_type(user.id, "personal")
              "cross" -> SeasonPasses.active_passes_by_type(user.id, "cross")
              _ -> []
            end
        end

      selected_pass_id =
        selected_pass_id(
          selected_pass_param,
          passes
        ) || (selected_active_pass && selected_active_pass.pass_id)

      selected_pass_booking_type =
        passes
        |> Enum.find(&(&1.pass_id == selected_pass_id))
        |> case do
          nil -> selected_active_pass && selected_active_pass.pass_type
          pass -> pass.pass_type
        end

      pass_options = Enum.map(passes, &admin_pass_option/1)

      personal_calendar = build_admin_calendar(:personal, week_start, week_end)
      cross_calendar = build_admin_calendar(:cross, week_start, week_end)
      admin_booking_delete_form = Phoenix.Component.to_form(%{}, as: :admin_booking_delete)
      admin_booking_create_form = Phoenix.Component.to_form(%{}, as: :admin_booking_create)

      admin_booking_selection_form =
        Phoenix.Component.to_form(
          %{
            "week" => Integer.to_string(week_offset),
            "user_id" => selected_user_id && Integer.to_string(selected_user_id),
            "user_offset" => Integer.to_string(admin_users_offset),
            "type" => selected_booking_type,
            "pass_id" => selected_pass_id
          },
          as: :admin_booking_selection
        )

      render(conn, :admin_bookings,
        current_user: current_user_id,
        current_user_is_admin: true,
        week_offset: week_offset,
        week_start: week_start,
        week_end: week_end,
        personal_calendar: personal_calendar,
        cross_calendar: cross_calendar,
        admin_booking_delete_form: admin_booking_delete_form,
        admin_booking_create_form: admin_booking_create_form,
        admin_booking_selection_form: admin_booking_selection_form,
        admin_users: admin_users,
        admin_users_has_more: admin_users_has_more?,
        admin_user_page_size: @admin_user_page_size,
        admin_users_offset: admin_users_offset,
        admin_users_previous_offset: max(admin_users_offset - @admin_user_page_size, 0),
        admin_users_next_offset: admin_users_offset + @admin_user_page_size,
        admin_users_range: admin_users_range(admin_users_offset, admin_users),
        selected_admin_user_id: selected_user_id,
        selected_booking_type: selected_booking_type,
        selected_pass_id: selected_pass_id,
        selected_pass_booking_type: selected_pass_booking_type,
        pass_options: pass_options
      )
    else
      false ->
        Logger.warning(
          "admin_bookings_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/")

      _ ->
        Logger.error("admin_bookings_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/")
    end
  end

  def admin_create_booking(conn, %{"admin_booking_create" => booking_params}) do
    current_user_id = get_session(conn, :user_id)
    type = Map.get(booking_params, "type")
    week = Map.get(booking_params, "week", "0")
    user_id = Map.get(booking_params, "user_id")
    pass_id = Map.get(booking_params, "pass_id")
    start_time = Map.get(booking_params, "start_time")
    end_time = Map.get(booking_params, "end_time")
    selected_type = parse_admin_booking_type(Map.get(booking_params, "selected_type"))

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {type, _} <- parse_booking_type(type),
         {user_id, _} <- Integer.parse(user_id),
         true <- is_binary(pass_id) and pass_id != "",
         {:ok, start_dt, _} <- DateTime.from_iso8601(start_time),
         {:ok, end_dt, _} <- DateTime.from_iso8601(end_time),
         {:ok, _booking} <- Bookings.admin_book_training(type, user_id, pass_id, start_dt, end_dt) do
      conn
      |> put_flash(:info, "A foglalas sikeresen letrehozva.")
      |> redirect(
        to:
          admin_booking_path_with_selection(
            week,
            user_id,
            selected_type || type,
            pass_id
          )
      )
    else
      false ->
        Logger.warning(
          "admin_create_booking_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/admin/foglalas")

      {:error, :capacity_reached} ->
        conn
        |> put_flash(:error, "A kivalasztott idopont mar megtelt.")
        |> redirect(
          to:
            admin_booking_path_with_selection(
              week,
              user_id,
              selected_type || type,
              pass_id
            )
        )

      {:error, :no_valid_pass} ->
        conn
        |> put_flash(:error, "Nincs ervenyes berlet a kivalasztott felhasznalonak.")
        |> redirect(
          to:
            admin_booking_path_with_selection(
              week,
              user_id,
              selected_type || type,
              pass_id
            )
        )

      {:error, :slot_not_available} ->
        conn
        |> put_flash(:error, "A kivalasztott idopont nem erheto el.")
        |> redirect(
          to:
            admin_booking_path_with_selection(
              week,
              user_id,
              selected_type || type,
              pass_id
            )
        )

      _ ->
        Logger.error("admin_create_booking_error reason=unknown admin_user_id=#{current_user_id}")

        generic_error(
          conn,
          admin_booking_path_with_selection(
            week,
            user_id,
            selected_type || type,
            pass_id
          )
        )
    end
  end

  def admin_booking_pass_options(conn, params) do
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin do
      user_id = parse_optional_integer(params["user_id"])
      type = parse_admin_booking_type(params["type"])
      selected_pass_id_param = Map.get(params, "selected_pass_id")

      passes =
        case {selected_admin_user(user_id), type} do
          {nil, _} ->
            []

          {_user, nil} ->
            []

          {user, "personal"} ->
            SeasonPasses.active_passes_for_booking_type(user.id, "personal")

          {user, "cross"} ->
            SeasonPasses.active_passes_by_type(user.id, "cross")
        end

      selected_pass_id = selected_pass_id(selected_pass_id_param, passes)

      options =
        Enum.map(passes, fn pass ->
          {label, value} = admin_pass_option(pass)
          %{label: label, value: value}
        end)

      json(conn, %{options: options, selected_pass_id: selected_pass_id})
    else
      _ ->
        json(conn, %{options: [], selected_pass_id: nil})
    end
  end

  def create_personal_booking(
        conn,
        %{"start_time" => start_time, "end_time" => end_time} = params
      ) do
    current_user_id = get_session(conn, :user_id)
    selected_pass_id = normalize_optional_pass_id(Map.get(params, "pass_id"))
    week = normalize_optional_week_param(Map.get(params, "week"))
    redirect_path = booking_week_path(:personal, week)

    with true <- current_user_id != nil,
         {:ok, user} <- fetch_user(current_user_id),
         {:ok, start_dt, _} <- DateTime.from_iso8601(start_time),
         {:ok, end_dt, _} <- DateTime.from_iso8601(end_time),
         {:ok, booking} <-
           Bookings.book_personal_training(user, start_dt, end_dt, selected_pass_id) do
      Logger.info(
        "booking_success type=personal user_id=#{user.id} pass_id=#{booking.pass_id} booking_id=#{booking.id}"
      )

      conn
      |> put_flash(:info, "Sikeres személyi edzés foglalás.")
      |> redirect(to: redirect_path)
    else
      false ->
        Logger.warning("booking_error_unauthorized type=personal")
        generic_error(conn, redirect_path)

      {:error, :unauthorized} ->
        Logger.warning("booking_error_unauthorized type=personal")
        generic_error(conn, redirect_path)

      {:error, :no_valid_pass} ->
        log_booking_error("personal", current_user_id, :no_valid_pass)
        booking_error(conn, :no_valid_pass, redirect_path)

      {:error, :capacity_reached} ->
        log_booking_error("personal", current_user_id, :capacity_reached)
        generic_error(conn, redirect_path)

      {:error, %Ecto.Changeset{}} ->
        log_booking_error("personal", current_user_id, :changeset)
        generic_error(conn, redirect_path)

      {:error, :slot_not_available} ->
        log_booking_error("personal", current_user_id, :slot_not_available)
        generic_error(conn, redirect_path)

      {:error, :booking_closed} ->
        log_booking_error("personal", current_user_id, :booking_closed)
        booking_error(conn, :booking_closed, redirect_path)

      {:error, :too_early_to_book} ->
        log_booking_error("personal", current_user_id, :too_early_to_book)
        booking_error(conn, :too_early_to_book, redirect_path)

      _ ->
        log_booking_error("personal", current_user_id, :unknown)
        generic_error(conn, redirect_path)
    end
  end

  def create_cross_booking(conn, %{"start_time" => start_time, "end_time" => end_time} = params) do
    current_user_id = get_session(conn, :user_id)
    week = normalize_optional_week_param(Map.get(params, "week"))
    redirect_path = booking_week_path(:cross, week)

    with true <- current_user_id != nil,
         {:ok, user} <- fetch_user(current_user_id),
         {:ok, start_dt, _} <- DateTime.from_iso8601(start_time),
         {:ok, end_dt, _} <- DateTime.from_iso8601(end_time),
         {:ok, booking} <- Bookings.book_cross_training(user, start_dt, end_dt) do
      Logger.info(
        "booking_success type=cross user_id=#{user.id} pass_id=#{booking.pass_id} booking_id=#{booking.id}"
      )

      conn
      |> put_flash(:info, "Sikeres cross edzés foglalás.")
      |> redirect(to: redirect_path)
    else
      false ->
        Logger.warning("booking_error_unauthorized type=cross")
        generic_error(conn, redirect_path)

      {:error, :unauthorized} ->
        Logger.warning("booking_error_unauthorized type=cross")
        generic_error(conn, redirect_path)

      {:error, :no_valid_pass} ->
        log_booking_error("cross", current_user_id, :no_valid_pass)
        booking_error(conn, :no_valid_pass, redirect_path)

      {:error, :capacity_reached} ->
        log_booking_error("cross", current_user_id, :capacity_reached)
        generic_error(conn, redirect_path)

      {:error, %Ecto.Changeset{}} ->
        log_booking_error("cross", current_user_id, :changeset)
        generic_error(conn, redirect_path)

      {:error, :slot_not_available} ->
        log_booking_error("cross", current_user_id, :slot_not_available)
        generic_error(conn, redirect_path)

      {:error, :booking_closed} ->
        log_booking_error("cross", current_user_id, :booking_closed)
        booking_error(conn, :booking_closed, redirect_path)

      {:error, :too_early_to_book} ->
        log_booking_error("cross", current_user_id, :too_early_to_book)
        booking_too_early_error(conn, :cross, redirect_path)

      _ ->
        log_booking_error("cross", current_user_id, :unknown)
        generic_error(conn, redirect_path)
    end
  end

  def cancel_personal_booking(
        conn,
        %{"start_time" => start_time, "end_time" => end_time} = params
      ) do
    current_user_id = get_session(conn, :user_id)
    week = normalize_optional_week_param(Map.get(params, "week"))
    redirect_path = booking_week_path(:personal, week)

    with true <- current_user_id != nil,
         {:ok, user} <- fetch_user(current_user_id),
         {:ok, start_dt, _} <- DateTime.from_iso8601(start_time),
         {:ok, end_dt, _} <- DateTime.from_iso8601(end_time),
         {:ok, _booking} <- Bookings.cancel_personal_booking(user, start_dt, end_dt) do
      conn
      |> put_flash(:info, "A személyi edzés foglalás törölve lett.")
      |> redirect(to: redirect_path)
    else
      {:error, :not_found} ->
        Logger.warning(
          "booking_cancel_error type=personal reason=not_found user_id=#{current_user_id}"
        )

        generic_error(conn, redirect_path)

      {:error, :too_late_to_cancel} ->
        Logger.warning(
          "booking_cancel_error type=personal reason=too_late user_id=#{current_user_id}"
        )

        cancellation_error(
          conn,
          :too_late_to_cancel,
          :personal,
          redirect_path
        )

      _ ->
        Logger.error(
          "booking_cancel_error type=personal reason=unknown user_id=#{current_user_id}"
        )

        generic_error(conn, redirect_path)
    end
  end

  def cancel_cross_booking(conn, %{"start_time" => start_time, "end_time" => end_time} = params) do
    current_user_id = get_session(conn, :user_id)
    week = normalize_optional_week_param(Map.get(params, "week"))
    redirect_path = booking_week_path(:cross, week)

    with true <- current_user_id != nil,
         {:ok, user} <- fetch_user(current_user_id),
         {:ok, start_dt, _} <- DateTime.from_iso8601(start_time),
         {:ok, end_dt, _} <- DateTime.from_iso8601(end_time),
         {:ok, _booking} <- Bookings.cancel_cross_booking(user, start_dt, end_dt) do
      conn
      |> put_flash(:info, "A cross edzés foglalás törölve lett.")
      |> redirect(to: redirect_path)
    else
      {:error, :not_found} ->
        Logger.warning(
          "booking_cancel_error type=cross reason=not_found user_id=#{current_user_id}"
        )

        generic_error(conn, redirect_path)

      {:error, :too_late_to_cancel} ->
        Logger.warning(
          "booking_cancel_error type=cross reason=too_late user_id=#{current_user_id}"
        )

        cancellation_error(conn, :too_late_to_cancel, :cross, redirect_path)

      _ ->
        Logger.error("booking_cancel_error type=cross reason=unknown user_id=#{current_user_id}")
        generic_error(conn, redirect_path)
    end
  end

  defp fetch_user(nil), do: {:error, :unauthorized}

  defp fetch_user(user_id) do
    case Accounts.get_user(user_id) do
      nil -> {:error, :unauthorized}
      user -> {:ok, user}
    end
  end

  def purchase_season_pass(conn, %{"pass_name" => pass_name} = params) do
    current_user_id = get_session(conn, :user_id)

    if current_user_id && required_purchase_consents_accepted?(params) do
      case fetch_user(current_user_id) do
        {:ok, user} ->
          cond do
            not Accounts.billing_profile_complete_for_pass_purchase?(user) ->
              Logger.warning("purchase_error user_id=#{user.id} reason=missing_billing_profile")
              pass_purchase_error(conn, :missing_billing_profile, ~p"/berletek")

            true ->
              case SeasonPasses.validate_purchase(user, pass_name) do
                {:ok, type_def} ->
                  amount_huf =
                    SeasonPasses.discounted_price(
                      type_def.base_price_huf,
                      params["coupon_code"],
                      type_def.type
                    )

                  redirect_url = LucaGymappWeb.Endpoint.url() <> ~p"/barion/return"
                  callback_url = LucaGymappWeb.Endpoint.url() <> ~p"/barion/callback"

                  case Payments.start_season_pass_payment(
                         user,
                         pass_name,
                         redirect_url,
                         callback_url,
                         amount_huf: amount_huf
                       ) do
                    {:ok, :skipped} ->
                      complete_pass_purchase(conn, user, pass_name, amount_huf)

                    {:ok, %{gateway_url: gateway_url}} when is_binary(gateway_url) ->
                      redirect(conn, external: gateway_url)

                    {:error, :missing_barion_payee_email} ->
                      Logger.error(
                        "payment_error reason=missing_payee_email pass_name=#{pass_name}"
                      )

                      generic_error(conn, ~p"/berletek")

                    {:error, reason} ->
                      Logger.error(
                        "payment_error user_id=#{user.id} pass_name=#{pass_name} reason=#{inspect(reason)}"
                      )

                      pass_purchase_error(conn, reason, ~p"/berletek")
                  end

                {:error, :active_pass_exists} ->
                  Logger.warning(
                    "purchase_error user_id=#{user.id} reason=active_pass_exists pass_name=#{pass_name}"
                  )

                  pass_purchase_error(conn, :active_pass_exists, ~p"/berletek")

                {:error, :once_per_user} ->
                  Logger.warning(
                    "purchase_error user_id=#{user.id} reason=once_per_user pass_name=#{pass_name}"
                  )

                  pass_purchase_error(conn, :once_per_user, ~p"/berletek")

                {:error, :invalid_type} ->
                  Logger.warning(
                    "purchase_error user_id=#{user.id} reason=invalid_type pass_name=#{pass_name}"
                  )

                  generic_error(conn, ~p"/berletek")

                {:error, _reason} ->
                  generic_error(conn, ~p"/berletek")
              end
          end

        {:error, :unauthorized} ->
          Logger.warning("purchase_error_unauthorized")
          generic_error(conn, ~p"/berletek")
      end
    else
      purchase_consent_error(conn)
    end
  end

  def purchase_season_pass(conn, _params), do: purchase_consent_error(conn)

  defp required_purchase_consents_accepted?(params) when is_map(params) do
    checkbox_checked?(params["accept_aszf"])
  end

  defp required_purchase_consents_accepted?(_), do: false

  defp checkbox_checked?(value) when value in ["true", "on", "1", true], do: true
  defp checkbox_checked?(_), do: false

  defp purchase_consent_error(conn) do
    if get_session(conn, :user_id) do
      Logger.warning("purchase_error_missing_required_consents")
      pass_purchase_error(conn, :missing_required_consents, ~p"/berletek")
    else
      Logger.warning("purchase_error_unauthorized")

      conn
      |> put_flash(:error, "A művelet nem sikerült. Próbáld újra.")
      |> redirect(to: ~p"/berletek")
    end
  end

  defp complete_pass_purchase(conn, user, pass_name, amount_huf) do
    case SeasonPasses.purchase_season_pass(user, pass_name, price_huf: amount_huf) do
      {:ok, pass} ->
        Logger.info(
          "purchase_success user_id=#{user.id} pass_id=#{pass.pass_id} pass_name=#{pass_name}"
        )

        conn
        |> put_flash(:info, "Sikeres foglalás. E-mailt küldtünk a részletekkel.")
        |> redirect(to: ~p"/berletek")

      {:error, :once_per_user} ->
        Logger.warning(
          "purchase_error user_id=#{user.id} reason=once_per_user pass_name=#{pass_name}"
        )

        pass_purchase_error(conn, :once_per_user, ~p"/berletek")

      {:error, :active_pass_exists} ->
        Logger.warning(
          "purchase_error user_id=#{user.id} reason=active_pass_exists pass_name=#{pass_name}"
        )

        pass_purchase_error(conn, :active_pass_exists, ~p"/berletek")

      {:error, :invalid_type} ->
        Logger.warning(
          "purchase_error user_id=#{user.id} reason=invalid_type pass_name=#{pass_name}"
        )

        generic_error(conn, ~p"/berletek")

      {:error, _reason} ->
        Logger.error("purchase_error user_id=#{user.id} reason=unknown pass_name=#{pass_name}")

        generic_error(conn, ~p"/berletek")
    end
  end

  def admin_purchase_season_pass(
        conn,
        %{"admin_purchase" => %{"user_id" => user_id, "pass_name" => pass_name}}
      ) do
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {:ok, target_user} <- fetch_user(user_id),
         {:ok, _payment} <- Payments.grant_cash_season_pass(target_user, pass_name) do
      conn
      |> put_flash(:info, "A bérlet sikeresen létrejött a kiválasztott felhasználónak.")
      |> redirect(to: ~p"/berletek")
    else
      false ->
        Logger.warning(
          "admin_purchase_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/berletek")

      {:error, :once_per_user} ->
        Logger.warning(
          "admin_purchase_error reason=once_per_user admin_user_id=#{current_user_id}"
        )

        admin_pass_purchase_error(conn, :once_per_user, ~p"/berletek")

      {:error, :active_pass_exists} ->
        Logger.warning(
          "admin_purchase_error reason=active_pass_exists admin_user_id=#{current_user_id}"
        )

        admin_pass_purchase_error(conn, :active_pass_exists, ~p"/berletek")

      {:error, :invalid_type} ->
        Logger.warning(
          "admin_purchase_error reason=invalid_type admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/berletek")

      _ ->
        Logger.error("admin_purchase_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/berletek")
    end
  end

  def admin_publish_week(conn, %{"admin_publish" => admin_publish_params}) do
    type = Map.get(admin_publish_params, "type")
    week_start = Map.get(admin_publish_params, "week_start")
    week = Map.get(admin_publish_params, "week")
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {:ok, date} <- Date.from_iso8601(week_start),
         {type, _} <- parse_booking_type(type) do
      slots = Bookings.build_default_week_slots(type, date)
      :ok = Bookings.AdminDraftStore.add_slots(current_user_id, type, slots)
      week = normalize_week_param(week, week_offset_from_date(date))

      conn
      |> put_flash(:info, "Az alap időpontok piszkozatként elmentve.")
      |> redirect(to: ~p"/foglalas?type=#{type}&view=week&week=#{week}")
    else
      false ->
        Logger.warning("admin_publish_error reason=unauthorized admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/foglalas")

      _ ->
        Logger.error("admin_publish_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/foglalas")
    end
  end

  def admin_create_slot(conn, %{"admin_slot" => admin_slot_params}) do
    type = Map.get(admin_slot_params, "type")
    date = Map.get(admin_slot_params, "date")
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {type, _} <- parse_booking_type(type),
         {:ok, date} <- Date.from_iso8601(date),
         {:ok, start_time_raw} <-
           parse_admin_slot_time_param(
             admin_slot_params,
             "start_time",
             "start_hour",
             "start_minute"
           ),
         {:ok, end_time_raw} <-
           parse_admin_slot_time_param(admin_slot_params, "end_time", "end_hour", "end_minute"),
         {:ok, start_time} <- parse_time_param(start_time_raw),
         {:ok, end_time} <- parse_time_param(end_time_raw),
         {:ok, slot} <- build_draft_slot(type, date, start_time, end_time) do
      :ok = Bookings.AdminDraftStore.add_slot(current_user_id, type, slot)

      conn
      |> put_flash(:info, "Időpont piszkozatként elmentve.")
      |> redirect(to: ~p"/foglalas?type=#{type}&view=week&week=#{week_offset_from_date(date)}")
    else
      false ->
        Logger.warning(
          "admin_create_slot_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/foglalas")

      {:error, :invalid_time_range} ->
        Logger.warning(
          "admin_create_slot_error reason=invalid_time_range admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/foglalas")

      {:error, %Ecto.Changeset{}} ->
        Logger.warning(
          "admin_create_slot_error reason=changeset admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/foglalas")

      _ ->
        Logger.error("admin_create_slot_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/foglalas")
    end
  end

  def admin_delete_slot(
        conn,
        %{"admin_delete" => %{"slot_id" => slot_id, "type" => type} = params}
      ) do
    current_user_id = get_session(conn, :user_id)
    slot_key = Map.get(params, "slot_key")
    week = Map.get(params, "week", "0")

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {type, _} <- parse_booking_type(type),
         {slot_id, _} <- Integer.parse(slot_id) do
      :ok = Bookings.AdminDraftStore.mark_delete(current_user_id, type, slot_id, slot_key)

      conn
      |> put_flash(:info, "Időpont piszkozat törlésre jelölve.")
      |> redirect(to: ~p"/foglalas?type=#{type}&view=week&week=#{week}")
    else
      false ->
        Logger.warning(
          "admin_delete_slot_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/foglalas")

      _ ->
        Logger.error("admin_delete_slot_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/foglalas?type=#{type}&view=week&week=#{week}")
    end
  end

  def admin_delete_slot(
        conn,
        %{"admin_delete" => %{"draft_key" => draft_key, "type" => type} = params}
      ) do
    current_user_id = get_session(conn, :user_id)
    week = Map.get(params, "week", "0")

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {type, _} <- parse_booking_type(type) do
      :ok = Bookings.AdminDraftStore.remove_draft_slot(current_user_id, type, draft_key)

      conn
      |> put_flash(:info, "Piszkozat időpont törölve.")
      |> redirect(to: ~p"/foglalas?type=#{type}&view=week&week=#{week}")
    else
      false ->
        Logger.warning(
          "admin_delete_slot_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/foglalas")

      _ ->
        Logger.error("admin_delete_slot_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/foglalas?type=#{type}&view=week&week=#{week}")
    end
  end

  def admin_upload_changes(conn, %{"admin_upload" => %{"type" => type, "week" => week}}) do
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {type, _} <- parse_booking_type(type) do
      draft = Bookings.AdminDraftStore.list(current_user_id, type)

      result =
        Bookings.apply_admin_draft_changes(Map.values(draft.adds), draft.deletes)

      case result do
        {:ok, :ok} ->
          _ = GenServer.stop(Bookings.AdminDraftStore, :normal)

          conn
          |> put_flash(:info, "A piszkozat időpontok feltöltve.")
          |> redirect(to: ~p"/admin/foglalas?week=#{week}")

        {:error, :slot_has_bookings} ->
          Logger.warning(
            "admin_upload_error reason=slot_has_bookings admin_user_id=#{current_user_id}"
          )

          generic_error(conn, ~p"/foglalas?type=#{type}&view=week")

        {:error, reason} ->
          Logger.error(
            "admin_upload_error reason=#{inspect(reason)} admin_user_id=#{current_user_id}"
          )

          generic_error(conn, ~p"/foglalas?type=#{type}&view=week")
      end
    else
      false ->
        Logger.warning("admin_upload_error reason=unauthorized admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/foglalas")

      _ ->
        Logger.error("admin_upload_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/foglalas")
    end
  end

  def admin_upload_next_month(
        conn,
        %{"admin_upload" => %{"type" => type, "week" => week}}
      ) do
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {type, _} <- parse_booking_type(type) do
      result = Bookings.publish_default_next_month()

      conn
      |> put_flash(
        :info,
        "A kovetkezo 4 het alap idopontjai feltoltve. Uj idosavok: #{result.inserted_slots}, kihagyott napok: #{result.skipped_days}."
      )
      |> redirect(to: ~p"/foglalas?type=#{type}&view=week&week=#{week}")
    else
      false ->
        Logger.warning(
          "admin_upload_next_month_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/foglalas")

      _ ->
        Logger.error(
          "admin_upload_next_month_error reason=unknown admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/foglalas")
    end
  end

  def admin_cancel_booking(
        conn,
        %{"admin_booking_delete" => %{"type" => type, "booking_id" => booking_id, "week" => week}}
      ) do
    current_user_id = get_session(conn, :user_id)

    with true <- current_user_id != nil,
         {:ok, admin_user} <- fetch_user(current_user_id),
         true <- admin_user.admin,
         {type, _} <- parse_booking_type(type),
         {booking_id, _} <- Integer.parse(booking_id),
         {:ok, booking} <- Bookings.admin_cancel_booking(type, booking_id) do
      if booking.user do
        _ =
          Notifications.deliver_user_booking_cancellation_by_admin_notification(
            booking.user,
            type,
            booking
          )
      end

      conn
      |> put_flash(:info, "A foglalas torolve lett.")
      |> redirect(to: ~p"/admin/foglalas?week=#{week}")
    else
      false ->
        Logger.warning(
          "admin_cancel_booking_error reason=unauthorized admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/admin/foglalas")

      {:error, :not_found} ->
        Logger.warning(
          "admin_cancel_booking_error reason=not_found admin_user_id=#{current_user_id}"
        )

        generic_error(conn, ~p"/admin/foglalas?week=#{week}")

      _ ->
        Logger.error("admin_cancel_booking_error reason=unknown admin_user_id=#{current_user_id}")
        generic_error(conn, ~p"/admin/foglalas?week=#{week}")
    end
  end

  defp current_user_from_session(conn) do
    case get_session(conn, :user_id) do
      nil ->
        {conn, nil}

      user_id ->
        case Accounts.get_user(user_id) do
          nil -> {delete_session(conn, :user_id), nil}
          user -> {conn, user}
        end
    end
  end

  defp normalize_return_to(path) when is_binary(path) do
    decoded_path = URI.decode(path)
    parsed = URI.parse(decoded_path)

    cond do
      parsed.scheme != nil or parsed.host != nil ->
        "/berletek"

      is_binary(parsed.path) and String.starts_with?(parsed.path, "/") ->
        case parsed.fragment do
          nil -> parsed.path
          fragment -> parsed.path <> "#" <> fragment
        end

      true ->
        "/berletek"
    end
  end

  defp normalize_return_to(_), do: "/berletek"

  defp load_aszf_draft_content do
    path = Path.join(:code.priv_dir(:luca_gymapp), "legal/aszf_draft.md")

    case File.read(path) do
      {:ok, content} -> content
      {:error, _reason} -> "Az ÁSZF tervezet jelenleg nem elérhető."
    end
  end

  defp parse_booking_type("cross"), do: {:cross, :cross}
  defp parse_booking_type(_), do: {:personal, :personal}

  defp parse_admin_booking_type("personal"), do: "personal"
  defp parse_admin_booking_type("szemelyi"), do: "personal"
  defp parse_admin_booking_type("szemelyi edzes"), do: "personal"
  defp parse_admin_booking_type("cross"), do: "cross"
  defp parse_admin_booking_type(_), do: nil

  defp admin_booking_selection_param(params, selection_params, key) do
    case Map.get(selection_params, key) do
      nil -> Map.get(params, key)
      value -> value
    end
  end

  defp parse_optional_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_optional_integer(value) when is_integer(value), do: value
  defp parse_optional_integer(_), do: nil

  defp normalized_admin_user_offset(value) when is_binary(value) do
    case Integer.parse(value) do
      {offset, ""} when offset >= 0 -> offset
      _ -> 0
    end
  end

  defp normalized_admin_user_offset(value) when is_integer(value) and value >= 0, do: value
  defp normalized_admin_user_offset(_), do: 0

  defp admin_users_range(_offset, []), do: "0"

  defp admin_users_range(offset, users) do
    "#{offset + 1}-#{offset + length(users)}"
  end

  defp selected_admin_user(nil), do: nil
  defp selected_admin_user(user_id), do: Accounts.get_user(user_id)

  defp selected_pass_id(param_value, passes) when is_list(passes) do
    pass_ids = MapSet.new(Enum.map(passes, & &1.pass_id))

    cond do
      is_binary(param_value) and MapSet.member?(pass_ids, param_value) ->
        param_value

      passes == [] ->
        nil

      true ->
        List.first(passes).pass_id
    end
  end

  defp selected_active_admin_booking_pass(nil, _pass_id), do: nil

  defp selected_active_admin_booking_pass(_user, pass_id)
       when not is_binary(pass_id) or pass_id == "" do
    nil
  end

  defp selected_active_admin_booking_pass(user, pass_id) do
    today = Date.utc_today()

    user.id
    |> SeasonPasses.list_user_passes()
    |> Enum.find(fn pass ->
      pass.pass_id == pass_id and
        Date.compare(pass.expiry_date, today) in [:gt, :eq] and
        pass.occasions > 0 and
        pass.pass_type in ["personal", "paros", "cross"]
    end)
  end

  defp admin_pass_option(pass) do
    label =
      "#{SeasonPasses.display_name(pass.pass_name)} - #{pass.occasions} alkalom - lejarat: #{Booking.format_date(pass.expiry_date)}"

    {label, pass.pass_id}
  end

  defp load_adatkezelesi_tajekoztato_draft_content do
    path = Path.join(:code.priv_dir(:luca_gymapp), "legal/adatkezelesi_tajekoztato_draft.md")

    case File.read(path) do
      {:ok, content} -> content
      {:error, _reason} -> "Az adatkezelési tájékoztató tervezet jelenleg nem érhető el."
    end
  end

  defp week_offset_from_date(%Date{} = date) do
    today = Date.utc_today()
    diff = Date.diff(date, today)
    div(diff, 7)
  end

  defp parse_week_offset(value) do
    case value do
      value when is_binary(value) ->
        case Integer.parse(value) do
          {int, _} -> int
          :error -> 0
        end

      _ ->
        0
    end
  end

  defp normalize_week_param(value, fallback) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> Integer.to_string(int)
      _ -> Integer.to_string(fallback)
    end
  end

  defp normalize_week_param(value, _fallback) when is_integer(value), do: Integer.to_string(value)
  defp normalize_week_param(_value, fallback), do: Integer.to_string(fallback)

  defp normalize_optional_week_param(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> Integer.to_string(int)
      _ -> nil
    end
  end

  defp normalize_optional_week_param(value) when is_integer(value), do: Integer.to_string(value)
  defp normalize_optional_week_param(_), do: nil

  defp normalize_optional_pass_id(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_optional_pass_id(_), do: nil

  defp booking_week_path(type, nil), do: ~p"/foglalas?type=#{type}&view=week"
  defp booking_week_path(type, week), do: ~p"/foglalas?type=#{type}&view=week&week=#{week}"

  defp admin_booking_path_with_selection(week, user_id, type, pass_id) do
    "/admin/foglalas?" <>
      URI.encode_query(%{
        "week" => to_string(week || "0"),
        "user_id" => to_string(user_id || ""),
        "type" => to_string(type || ""),
        "pass_id" => to_string(pass_id || "")
      })
  end

  defp normalize_week_offset(week_offset, true), do: week_offset
  defp normalize_week_offset(week_offset, false), do: max(week_offset, 0)
  defp normalize_week_offset(week_offset, _), do: max(week_offset, 0)

  defp filter_visible_booking_days(days, _today, _week_offset, true), do: days

  defp filter_visible_booking_days(days, today, 0, false) do
    Enum.reject(days, &(Date.compare(&1.date, today) == :lt))
  end

  defp filter_visible_booking_days(days, _today, _week_offset, false), do: days
  defp filter_visible_booking_days(days, _today, _week_offset, _), do: days

  defp parse_time_param(value) when is_binary(value) do
    value =
      case String.length(value) do
        5 -> value <> ":00"
        _ -> value
      end

    Time.from_iso8601(value)
  end

  defp parse_admin_slot_time_param(params, time_key, hour_key, minute_key) when is_map(params) do
    case Map.get(params, time_key) do
      time when is_binary(time) and time != "" ->
        {:ok, time}

      _ ->
        with hour when is_binary(hour) and hour != "" <- Map.get(params, hour_key),
             minute when is_binary(minute) and minute in ["00", "15", "30", "45"] <-
               Map.get(params, minute_key, "00"),
             {hour_int, ""} <- Integer.parse(hour),
             true <- hour_int >= 0 and hour_int <= 23 do
          {:ok, String.pad_leading(Integer.to_string(hour_int), 2, "0") <> ":" <> minute}
        else
          _ -> {:error, :invalid_time_param}
        end
    end
  end

  defp build_admin_calendar(type, %Date{} = week_start, %Date{} = week_end) do
    slots = Bookings.list_calendar_slots_for_week(type, week_start, week_end)
    days = Booking.ordered_days_from_slots(slots, week_start)
    bookings = Bookings.list_bookings_for_week(type, week_start, week_end)
    bookings_by_key = Enum.group_by(bookings, &slot_key_from_booking/1)
    capacity = calendar_capacity(type)

    days =
      Enum.map(days, fn day ->
        hour_slots =
          Enum.map(day.hour_slots, fn slot ->
            slot_bookings = Map.get(bookings_by_key, slot.key, [])
            remaining = max(capacity - length(slot_bookings), 0)

            %{
              slot: slot,
              bookings: Enum.map(slot_bookings, &booking_entry/1),
              remaining: remaining
            }
          end)
          |> Enum.sort_by(fn slot_info ->
            {
              slot_info.bookings == [],
              slot_time_sort_key(slot_info.slot.start_datetime)
            }
          end)

        %{day | hour_slots: hour_slots}
      end)

    %{
      type: type,
      days: days,
      capacity: capacity
    }
  end

  defp calendar_capacity(:personal) do
    Application.get_env(:luca_gymapp, :personal_max_overlap, 1)
  end

  defp calendar_capacity(:cross) do
    Application.get_env(:luca_gymapp, :cross_max_overlap, 8)
  end

  defp calendar_capacity(_), do: 1

  defp slot_time_sort_key(%DateTime{} = value), do: DateTime.to_unix(value, :microsecond)
  defp slot_time_sort_key(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp slot_time_sort_key(value), do: to_string(value)

  defp booking_display_name(booking) do
    cond do
      booking.user && is_binary(booking.user.name) && booking.user.name != "" ->
        booking.user.name

      is_binary(booking.user_name) and booking.user_name != "" ->
        booking.user_name

      booking.user && is_binary(booking.user.email) ->
        booking.user.email

      true ->
        "Ismeretlen"
    end
  end

  defp booking_entry(booking) do
    %{
      id: booking.id,
      display_name: booking_display_name(booking)
    }
  end

  defp slot_key_from_booking(booking) do
    DateTime.to_iso8601(booking.start_time) <> "|" <> DateTime.to_iso8601(booking.end_time)
  end

  defp build_draft_slot(type, %Date{} = date, %Time{} = start_time, %Time{} = end_time) do
    start_dt = DateTime.new!(date, start_time, "Etc/UTC")
    end_dt = DateTime.new!(date, end_time, "Etc/UTC")

    if DateTime.compare(end_dt, start_dt) != :gt do
      {:error, :invalid_time_range}
    else
      slot_type =
        case type do
          :cross -> "cross"
          _ -> "personal"
        end

      {:ok,
       %LucaGymapp.Bookings.CalendarSlot{
         slot_type: slot_type,
         start_time: start_dt,
         end_time: end_dt
       }}
    end
  end

  defp slot_key_from_slot(slot) do
    DateTime.to_iso8601(slot.start_time) <> "|" <> DateTime.to_iso8601(slot.end_time)
  end

  defp generic_error(conn, redirect_path) do
    conn
    |> put_flash(:error, "A művelet nem sikerült. Próbáld újra.")
    |> redirect(to: redirect_path)
  end

  defp booking_error(conn, :booking_closed, redirect_path) do
    conn
    |> put_flash(:error, "Erre az időpontra már nem lehet foglalni, mert elmúlt.")
    |> redirect(to: redirect_path)
  end

  defp booking_error(conn, :too_early_to_book, redirect_path) do
    booking_too_early_error(conn, :personal, redirect_path)
  end

  defp booking_error(conn, :no_valid_pass, redirect_path) do
    conn
    |> put_flash(:error, "Ehhez a foglaláshoz nincs érvényes bérleted.")
    |> redirect(to: redirect_path)
  end

  defp booking_error(conn, _reason, redirect_path), do: generic_error(conn, redirect_path)

  defp booking_too_early_error(conn, :personal, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A személyi edzést legalább #{cancellation_window_label(:personal)} az edzés kezdete előtt kell lefoglalni."
    )
    |> redirect(to: redirect_path)
  end

  defp booking_too_early_error(conn, :cross, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A cross edzést legalább #{cancellation_window_label(:cross)} az edzés kezdete előtt kell lefoglalni."
    )
    |> redirect(to: redirect_path)
  end

  defp cancellation_error(conn, :too_late_to_cancel, :personal, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A személyi edzést legalább #{cancellation_window_label(:personal)} az edzés kezdete előtt lehet lemondani."
    )
    |> redirect(to: redirect_path)
  end

  defp cancellation_error(conn, :too_late_to_cancel, :cross, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A cross edzést legalább #{cancellation_window_label(:cross)} az edzés kezdete előtt lehet lemondani."
    )
    |> redirect(to: redirect_path)
  end

  defp cancellation_error(conn, _reason, _type, redirect_path),
    do: generic_error(conn, redirect_path)

  defp cancellation_window_label(type) do
    seconds = Bookings.cancellation_window_seconds(type)

    cond do
      rem(seconds, 60 * 60) == 0 -> "#{div(seconds, 60 * 60)} órával"
      rem(seconds, 60) == 0 -> "#{div(seconds, 60)} perccel"
      true -> "#{seconds} másodperccel"
    end
  end

  defp pass_purchase_error(conn, :active_pass_exists, redirect_path) do
    conn
    |> put_flash(:error, "Már van aktív bérleted ebben a kategóriában.")
    |> redirect(to: redirect_path)
  end

  defp pass_purchase_error(conn, :once_per_user, redirect_path) do
    conn
    |> put_flash(:error, "Ezt a bérletet csak egyszer lehet megvásárolni.")
    |> redirect(to: redirect_path)
  end

  defp pass_purchase_error(conn, :missing_required_consents, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A vásárláshoz az ÁSZF elfogadása szükséges."
    )
    |> redirect(to: redirect_path)
  end

  defp pass_purchase_error(conn, :missing_billing_profile, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A vásárláshoz töltsd ki a nevedet és a számlázási adatokat a profil oldalon."
    )
    |> redirect(to: redirect_path)
  end

  defp pass_purchase_error(conn, _reason, redirect_path), do: generic_error(conn, redirect_path)

  defp admin_pass_purchase_error(conn, :active_pass_exists, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A kiválasztott felhasználónak már van aktív bérlete ebben a kategóriában."
    )
    |> redirect(to: redirect_path)
  end

  defp admin_pass_purchase_error(conn, :once_per_user, redirect_path) do
    conn
    |> put_flash(
      :error,
      "A kiválasztott felhasználó ezt a bérletet csak egyszer vásárolhatja meg."
    )
    |> redirect(to: redirect_path)
  end

  defp admin_pass_purchase_error(conn, _reason, redirect_path),
    do: generic_error(conn, redirect_path)

  defp log_booking_error(type, user_id, reason) do
    case user_id do
      nil ->
        Logger.warning("booking_error type=#{type} reason=#{reason} user_id=missing")

      id ->
        Logger.warning("booking_error type=#{type} reason=#{reason} user_id=#{id}")
    end
  end
end
