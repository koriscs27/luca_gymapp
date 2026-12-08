defmodule LucaGymapp.PaymentsTest do
  use LucaGymapp.DataCase, async: false

  alias LucaGymapp.Accounts
  alias LucaGymapp.Payments
  alias LucaGymapp.Payments.Payment
  alias LucaGymapp.Payments.SzamlazzClient
  alias LucaGymapp.Repo
  alias LucaGymapp.SeasonPasses
  alias LucaGymapp.SeasonPasses.SeasonPass

  test "coupon discount is sent to Barion, persisted, and used for the Szamlazz invoice" do
    previous_needed = Application.get_env(:luca_gymapp, :payment_needed)
    previous_barion = Application.get_env(:luca_gymapp, :barion)
    previous_szamlazz = Application.get_env(:luca_gymapp, :szamlazz)
    previous_coupon_codes = Application.get_env(:luca_gymapp, :coupon_codes)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :payment_needed, previous_needed)
      Application.put_env(:luca_gymapp, :barion, previous_barion)
      Application.put_env(:luca_gymapp, :szamlazz, previous_szamlazz)
      Application.put_env(:luca_gymapp, :coupon_codes, previous_coupon_codes)
    end)

    Application.put_env(:luca_gymapp, :payment_needed, true)
    Application.put_env(:luca_gymapp, :coupon_codes, [%{name: "HALFOFF", discount: 0.5}])
    {:ok, listener} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, {_address, port}} = :inet.sockname(listener)
    parent = self()

    start_supervised!({Task, fn -> serve_barion_request(listener, parent) end})

    Application.put_env(:luca_gymapp, :barion,
      api_base_url: "http://localhost:#{port}",
      pos_key: "test-key",
      payee_email: "merchant@example.com"
    )

    {:ok, invoice_listener} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, {_address, invoice_port}} = :inet.sockname(invoice_listener)

    start_supervised!(
      {Task, fn -> serve_szamlazz_request(invoice_listener, parent) end},
      id: :szamlazz_test_server
    )

    Application.put_env(:luca_gymapp, :szamlazz,
      base_url: "http://localhost:#{invoice_port}/szamla/",
      agent_key: "test-agent-key"
    )

    user = create_user()
    discounted_amount = SeasonPasses.discounted_price(60_000, "halfoff")

    assert {:ok, %{gateway_url: "https://barion.test/pay"}} =
             Payments.start_season_pass_payment(
               user,
               "10_alkalmas_berlet",
               "https://app.test/return",
               "https://app.test/callback",
               amount_huf: discounted_amount
             )

    assert_receive {:barion_payload,
                    %{
                      "Total" => ^discounted_amount,
                      "Items" => [
                        %{
                          "UnitPrice" => ^discounted_amount,
                          "ItemTotal" => ^discounted_amount
                        }
                      ]
                    }}

    payment = Repo.get_by!(Payment, payment_id: "coupon-payment")
    assert payment.amount_huf == discounted_amount

    assert {:ok, %{invoice_number: "INV-TEST-1"}} =
             SzamlazzClient.send_invoice(payment, user, item_name: "Season pass")

    assert_receive {:szamlazz_request_body, body}
    assert body =~ ~s(name="action-xmlagentxmlfile"; filename="invoice.xml")
    assert body =~ "<nettoEgysegar>30000</nettoEgysegar>"
    assert body =~ "<bruttoErtek>30000</bruttoErtek>"
    refute body =~ "<bruttoErtek>60000</bruttoErtek>"
  end

  defp serve_szamlazz_request(listener, parent) do
    {:ok, socket} = :gen_tcp.accept(listener)
    request = receive_http_request(socket, "")
    [_headers, body] = String.split(request, "\r\n\r\n", parts: 2)
    send(parent, {:szamlazz_request_body, body})

    :ok =
      :gen_tcp.send(
        socket,
        "HTTP/1.1 200 OK\r\nszlahu_szamlaszam: INV-TEST-1\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
      )

    :ok = :gen_tcp.close(socket)
    :ok = :gen_tcp.close(listener)
  end

  defp serve_barion_request(listener, parent) do
    {:ok, socket} = :gen_tcp.accept(listener)
    request = receive_http_request(socket, "")
    [headers, body] = String.split(request, "\r\n\r\n", parts: 2)
    payload = Jason.decode!(body)
    transaction = payload |> Map.fetch!("Transactions") |> hd()
    send(parent, {:barion_payload, transaction})

    response =
      Jason.encode!(%{"PaymentId" => "coupon-payment", "GatewayUrl" => "https://barion.test/pay"})

    :ok =
      :gen_tcp.send(
        socket,
        "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: #{byte_size(response)}\r\nconnection: close\r\n\r\n#{response}"
      )

    :ok = :gen_tcp.close(socket)
    :ok = :gen_tcp.close(listener)
    headers
  end

  defp receive_http_request(socket, buffer) do
    case :gen_tcp.recv(socket, 0) do
      {:ok, data} ->
        request = buffer <> data

        case String.split(request, "\r\n\r\n", parts: 2) do
          [headers, body] ->
            content_length =
              headers
              |> String.split("\r\n")
              |> Enum.find_value(0, fn line ->
                case String.split(line, ":", parts: 2) do
                  [name, value] ->
                    if String.downcase(name) == "content-length" do
                      value |> String.trim() |> String.to_integer()
                    end

                  _ ->
                    nil
                end
              end)

            if byte_size(body) >= content_length do
              request
            else
              receive_http_request(socket, request)
            end

          _ ->
            receive_http_request(socket, request)
        end

      {:error, reason} ->
        raise "failed to receive Barion test request: #{inspect(reason)}"
    end
  end

  defmodule FakeBillingClient do
    @behaviour LucaGymapp.Payments.BillingClient

    @impl true
    def send_invoice(payment, _user, _opts) do
      if pid = Application.get_env(:luca_gymapp, :billing_test_notify_pid) do
        send(pid, {:fake_invoice_sent, payment.payment_id})
      end

      Application.get_env(
        :luca_gymapp,
        :billing_client_result,
        {:ok, %{invoice_number: "TESZT-1"}}
      )
    end

    def invoice_item_name(_payment), do: "Szemelyi edzes berlet - 1 alkalom"
  end

  test "cash grant creates paid payment and links pass metadata" do
    user = create_user()

    assert {:ok, %Payment{} = payment} =
             Payments.grant_cash_season_pass(user, "10_alkalmas_berlet")

    assert payment.payment_method == "cash"
    assert payment.status == "paid"
    assert is_binary(payment.payment_id)
    assert payment.season_pass_id

    pass = Repo.get!(SeasonPass, payment.season_pass_id)
    assert pass.payment_method == "cash"
    assert pass.payment_id == payment.payment_id
  end

  test "status refresh is disabled for non-barion payment methods" do
    user = create_user()

    assert {:ok, %Payment{} = payment} =
             Payments.grant_cash_season_pass(user, "10_alkalmas_berlet")

    assert {:error, :refresh_not_supported} =
             Payments.sync_payment_status_for_user(user.id, payment.payment_id)
  end

  test "cash grant sends invoice best effort and marks invoice ok on success" do
    with_billing_enabled(fn ->
      Application.put_env(
        :luca_gymapp,
        :billing_client_result,
        {:ok, %{invoice_number: "INV-2026-1"}}
      )

      user = create_billing_ready_user()

      assert {:ok, %Payment{} = payment} =
               Payments.grant_cash_season_pass(user, "10_alkalmas_berlet")

      payment_id = payment.payment_id
      assert_receive {:fake_invoice_sent, ^payment_id}
      payment = wait_for_invoice_update(payment.payment_id, ["ok"])
      assert payment.season_pass_id
      assert payment.invoice_status == "ok"
      assert payment.invoice_number == "INV-2026-1"
      assert %DateTime{} = payment.invoice_sent_at
    end)
  end

  test "cash grant keeps pass but marks no_response when billing has no answer" do
    with_billing_enabled(fn ->
      Application.put_env(
        :luca_gymapp,
        :billing_client_result,
        {:error, {:no_response, :timeout}}
      )

      user = create_billing_ready_user()

      assert {:ok, %Payment{} = payment} =
               Payments.grant_cash_season_pass(user, "10_alkalmas_berlet")

      payment_id = payment.payment_id
      assert_receive {:fake_invoice_sent, ^payment_id}
      payment = wait_for_invoice_update(payment.payment_id, ["no_response"])
      assert payment.season_pass_id
      assert payment.invoice_status == "no_response"
      assert is_binary(payment.invoice_error)
    end)
  end

  test "invoice resend is blocked when invoice was already sent successfully" do
    user = create_billing_ready_user()

    payment =
      create_payment(user.id, %{
        payment_id: "paid-ok-" <> Ecto.UUID.generate(),
        invoice_status: "ok",
        invoice_number: "INV-OK-1"
      })

    assert {:error, :invoice_already_sent} =
             Payments.resend_invoice_for_user(user.id, payment.payment_id)
  end

  test "invoice resend allowed for error and becomes ok with successful retry" do
    with_billing_enabled(fn ->
      Application.put_env(
        :luca_gymapp,
        :billing_client_result,
        {:ok, %{invoice_number: "INV-RETRY-1"}}
      )

      user = create_billing_ready_user()

      payment =
        create_payment(user.id, %{
          payment_id: "paid-error-" <> Ecto.UUID.generate(),
          invoice_status: "error",
          invoice_error: "previous error"
        })

      assert {:ok, :queued} =
               Payments.resend_invoice_for_user(user.id, payment.payment_id)

      payment_id = payment.payment_id
      assert_receive {:fake_invoice_sent, ^payment_id}
      retried = wait_for_invoice_update(payment.payment_id, ["ok"])
      assert retried.invoice_status == "ok"
      assert retried.invoice_number == "INV-RETRY-1"
    end)
  end

  test "invoice resend calls Szamlazz and parses its mocked response" do
    with_billing_enabled(fn ->
      {:ok, listener} =
        :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

      {:ok, {_address, port}} = :inet.sockname(listener)
      parent = self()

      start_supervised!(
        {Task, fn -> serve_szamlazz_request(listener, parent) end},
        id: :szamlazz_resend_test_server
      )

      Application.put_env(:luca_gymapp, :billing_client, SzamlazzClient)

      Application.put_env(:luca_gymapp, :szamlazz,
        base_url: "http://localhost:#{port}/szamla/",
        agent_key: "test-agent-key"
      )

      user = create_billing_ready_user()

      payment =
        create_payment(user.id, %{
          payment_id: "paid-error-" <> Ecto.UUID.generate(),
          amount_huf: 30_000,
          invoice_status: "error",
          invoice_error: "previous error"
        })

      assert {:ok, :queued} = Payments.resend_invoice_for_user(user.id, payment.payment_id)

      assert_receive {:szamlazz_request_body, body}
      assert body =~ ~s(name="action-xmlagentxmlfile"; filename="invoice.xml")
      assert body =~ "<nettoEgysegar>30000</nettoEgysegar>"

      retried = wait_for_invoice_update(payment.payment_id, ["ok"])
      assert retried.invoice_number == "INV-TEST-1"
      assert retried.invoice_error == nil
    end)
  end

  test "invoice resend allowed for not_sent and becomes ok with successful retry" do
    with_billing_enabled(fn ->
      Application.put_env(
        :luca_gymapp,
        :billing_client_result,
        {:ok, %{invoice_number: "INV-RETRY-2"}}
      )

      user = create_billing_ready_user()

      payment =
        create_payment(user.id, %{
          payment_id: "paid-not-sent-" <> Ecto.UUID.generate(),
          invoice_status: "not_sent"
        })

      assert {:ok, :queued} =
               Payments.resend_invoice_for_user(user.id, payment.payment_id)

      payment_id = payment.payment_id
      assert_receive {:fake_invoice_sent, ^payment_id}
      retried = wait_for_invoice_update(payment.payment_id, ["ok"])
      assert retried.invoice_status == "ok"
      assert retried.invoice_number == "INV-RETRY-2"
    end)
  end

  defp create_user do
    email = "test-user-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.create_user(%{email: email, name: "Payment Test User"})
    user
  end

  defp create_billing_ready_user do
    email = "billing-user-#{System.unique_integer([:positive])}@example.com"

    {:ok, user} =
      Accounts.create_user(%{
        email: email,
        name: "Billing Test User",
        billing_country: "HU",
        billing_zip: "1111",
        billing_city: "Budapest",
        billing_address: "Fo utca 1."
      })

    user
  end

  defp create_payment(user_id, attrs) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    %Payment{}
    |> Payment.changeset(
      Map.merge(
        %{
          user_id: user_id,
          payment_method: "cash",
          pass_name: "10_alkalmas_berlet",
          amount_huf: 10_000,
          currency: "HUF",
          payment_request_id: Ecto.UUID.generate(),
          payment_id: "cash-" <> Ecto.UUID.generate(),
          status: "paid",
          barion_status: "Succeeded",
          paid_at: now,
          provider_response: %{"source" => "test"},
          invoice_status: "not_sent"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp with_billing_enabled(fun) do
    previous_enabled = Application.get_env(:luca_gymapp, :billing_enabled)
    previous_client = Application.get_env(:luca_gymapp, :billing_client)
    previous_szamlazz = Application.get_env(:luca_gymapp, :szamlazz)
    previous_result = Application.get_env(:luca_gymapp, :billing_client_result)
    previous_notify_pid = Application.get_env(:luca_gymapp, :billing_test_notify_pid)

    on_exit(fn ->
      Application.put_env(:luca_gymapp, :billing_enabled, previous_enabled)
      Application.put_env(:luca_gymapp, :billing_client, previous_client)
      Application.put_env(:luca_gymapp, :szamlazz, previous_szamlazz)
      Application.put_env(:luca_gymapp, :billing_client_result, previous_result)
      Application.put_env(:luca_gymapp, :billing_test_notify_pid, previous_notify_pid)
    end)

    Application.put_env(:luca_gymapp, :billing_enabled, true)
    Application.put_env(:luca_gymapp, :billing_client, FakeBillingClient)
    Application.put_env(:luca_gymapp, :szamlazz, agent_key: "agent-test-key")
    Application.put_env(:luca_gymapp, :billing_client_result, {:ok, %{invoice_number: "TESZT-1"}})
    Application.put_env(:luca_gymapp, :billing_test_notify_pid, self())
    fun.()
  end

  defp wait_for_invoice_update(payment_id, expected_statuses, attempts \\ 30)

  defp wait_for_invoice_update(_payment_id, _expected_statuses, 0) do
    flunk("timed out waiting for async invoice update")
  end

  defp wait_for_invoice_update(payment_id, expected_statuses, attempts) do
    payment = Repo.get_by!(Payment, payment_id: payment_id)

    if payment.invoice_status in expected_statuses do
      payment
    else
      receive do
      after
        20 -> wait_for_invoice_update(payment_id, expected_statuses, attempts - 1)
      end
    end
  end
end
