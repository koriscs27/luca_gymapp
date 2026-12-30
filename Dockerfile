ARG BUILDER_IMAGE="hexpm/elixir:1.19.5-erlang-28.3.1-debian-bookworm-20260202-slim"
ARG RUNNER_IMAGE="debian:bookworm-20260406-slim"

FROM ${BUILDER_IMAGE} AS builder

ARG MIX_ENV=prod
ENV MIX_ENV=${MIX_ENV}

WORKDIR /app

RUN apt-get update -y && apt-get install -y \
  build-essential \
  ca-certificates \
  git \
  curl \
  && update-ca-certificates \
  && apt-get clean && rm -f /var/lib/apt/lists/*_*

RUN mkdir -p _build \
  && curl --fail --location --retry 5 \
    https://github.com/tailwindlabs/tailwindcss/releases/download/v4.1.12/tailwindcss-linux-x64 \
    --output _build/tailwind-linux-x64 \
  && chmod +x _build/tailwind-linux-x64

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
COPY config config
RUN mix deps.get --only ${MIX_ENV}
RUN mix deps.compile

COPY priv priv
COPY assets assets
COPY lib lib

RUN mix compile
RUN mix assets.deploy
RUN mix release

FROM ${RUNNER_IMAGE} AS runner

RUN apt-get update -y && apt-get install -y \
  libstdc++6 \
  openssl \
  libncurses5 \
  && apt-get clean && rm -f /var/lib/apt/lists/*_*

WORKDIR /app

ENV MIX_ENV=prod
ENV LANG=C.UTF-8
ENV ECTO_IPV6=true
ENV ERL_AFLAGS="-proto_dist inet6_tcp"

COPY --from=builder /app/_build/prod/rel/luca_gymapp ./

CMD ["/app/bin/luca_gymapp", "start"]
