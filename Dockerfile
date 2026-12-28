# syntax=docker/dockerfile:1
# Build: Elixir 1.19 / OTP 28 on Debian trixie. Run: Debian trixie slim.
ARG ELIXIR_IMAGE=hexpm/elixir:1.19.7-erlang-28.5.0.11-debian-trixie-20261218-slim
ARG RUNTIME_IMAGE=debian:trixie-slim

FROM ${ELIXIR_IMAGE} AS build

# git: heroicons and daisyUI are fetched from GitHub. build-essential: exqlite NIF fallback build.
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential git ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
ENV MIX_ENV=prod

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
RUN mkdir config
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY priv priv
COPY lib lib
COPY assets assets

# Tailwind and esbuild binaries are downloaded here, at build time only.
RUN mix assets.setup
RUN mix compile
RUN mix assets.deploy

COPY config/runtime.exs config/
RUN mix release

FROM ${RUNTIME_IMAGE} AS runtime

# ffmpeg: all audio work. fontconfig: cover art text. curl: health check.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ffmpeg fontconfig curl ca-certificates libstdc++6 openssl libncurses6 locales tini \
 && sed -i '/en_US.UTF-8/s/^# //' /etc/locale.gen && locale-gen \
 && rm -rf /var/lib/apt/lists/*

ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8 \
    MIX_ENV=prod \
    PORT=4747 \
    DATA_DIR=/data \
    PHX_SERVER=true \
    HOME=/tmp \
    RELEASE_TMP=/tmp/release \
    XDG_CACHE_HOME=/tmp/.cache

WORKDIR /app
COPY --from=build /app/_build/prod/rel/promptly ./

# Runs as an unprivileged numeric user with no home dir. Override with `--user` / `user:` if your
# data directory is owned by someone else; /data must be writable by whatever user is used.
USER 99:100

EXPOSE 4747

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD curl -fsS http://localhost:4747/health || exit 1

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/app/bin/promptly", "start"]
