import Config

trimmed_env = fn key ->
  case System.get_env(key) do
    nil ->
      nil

    value ->
      value = String.trim(value)
      if value == "", do: nil, else: value
  end
end

bool_env = fn key, default ->
  case trimmed_env.(key) do
    nil -> default
    value -> String.downcase(value) in ["1", "true", "yes", "on"]
  end
end

coupon_codes =
  case trimmed_env.("COUPON_CODES") do
    nil ->
      []

    json ->
      case Jason.decode(json) do
        {:ok, codes} when is_list(codes) ->
          Enum.flat_map(codes, fn
            %{"name" => name, "discount" => discount}
            when is_binary(name) and is_number(discount) and discount > 0 and discount < 1 ->
              [%{name: name, discount: discount}]

            _ ->
              []
          end)

        _ ->
          raise "COUPON_CODES must be a JSON list of objects with name and discount fields"
      end
  end

config :luca_gymapp, :coupon_codes, coupon_codes

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/luca_gymapp start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :luca_gymapp, LucaGymappWeb.Endpoint, server: true
end

config :luca_gymapp, LucaGymappWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

config :ueberauth, Ueberauth.Strategy.Google.OAuth,
  client_id: System.get_env("GOOGLE_CLIENT_ID"),
  client_secret: System.get_env("GOOGLE_CLIENT_SECRET")

config :luca_gymapp, :turnstile,
  site_key: System.get_env("TURNSTILE_SITE_KEY"),
  secret_key: System.get_env("TURNSTILE_SECRET_KEY")

config :luca_gymapp, :google_calendar,
  oauth_mode: trimmed_env.("GOOGLE_CALENDAR_OAUTH_MODE") || "test",
  default_calendar_id: trimmed_env.("GOOGLE_CALENDAR_DEFAULT_ID") || "primary",
  client_id: trimmed_env.("GOOGLE_CALENDAR_CLIENT_ID"),
  client_secret: trimmed_env.("GOOGLE_CALENDAR_CLIENT_SECRET"),
  redirect_uri: trimmed_env.("GOOGLE_CALENDAR_REDIRECT_URI")

config :luca_gymapp, :support_email, trimmed_env.("SUPPORT_EMAIL")
config :luca_gymapp, :barion_pixel_id, trimmed_env.("BARION_PIXEL_ID")
config :luca_gymapp, :billing_enabled, bool_env.("BILLING_ENABLED", false)

barion_pos_key = trimmed_env.("BARION_POS_KEY")

config :luca_gymapp, :barion,
  base_url: trimmed_env.("BARION_BASE_URL"),
  api_base_url: trimmed_env.("BARION_API_BASE_URL"),
  pos_key: barion_pos_key,
  payee_email: trimmed_env.("BARION_PAYEE_EMAIL")

config :luca_gymapp, :szamlazz,
  agent_key: trimmed_env.("SZAMLAZZ_AGENT_KEY"),
  test_mode: bool_env.("SZAMLAZZ_TEST_MODE", false)

if config_env() in [:dev, :prod] do
  mailgun_base_url = trimmed_env.("MAILGUN_BASE_URL") || "https://api.mailgun.net/v3"
  mailgun_from = trimmed_env.("MAILGUN_FROM") || "no-reply@localhost"

  config :luca_gymapp, :coach_email, trimmed_env.("COACH_EMAIL")

  config :luca_gymapp, :mailgun,
    api_key: trimmed_env.("MAILGUN_API_KEY"),
    domain: trimmed_env.("MAILGUN_DOMAIN"),
    base_url: mailgun_base_url,
    from: mailgun_from

  config :luca_gymapp, LucaGymapp.Mailer,
    adapter: Swoosh.Adapters.Mailgun,
    api_key: trimmed_env.("MAILGUN_API_KEY"),
    domain: trimmed_env.("MAILGUN_DOMAIN"),
    base_url: mailgun_base_url,
    default_from: mailgun_from
end

if config_env() == :prod do
  # OAuth2 defaults to Erlang's :httpc adapter, which relies on OS CA
  # certificates. Use Mint with Castore's bundled CA store so Google OAuth
  # works in production containers without a system certificate bundle.
  config :oauth2,
    adapter: {Tesla.Adapter.Mint, transport_opts: [cacertfile: CAStore.file_path()]}

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :luca_gymapp, LucaGymapp.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    parameters: [client_encoding: "UTF8"],
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :luca_gymapp, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :luca_gymapp, LucaGymappWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  config :swoosh, :api_client, Swoosh.ApiClient.Req

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :luca_gymapp, LucaGymappWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :luca_gymapp, LucaGymappWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :luca_gymapp, LucaGymapp.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end
