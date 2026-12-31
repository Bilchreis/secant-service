# Find eligible builder and runner images on Docker Hub. We use Ubuntu/Debian
# instead of Alpine to avoid DNS resolution issues in production.
#
# https://hub.docker.com/r/hexpm/elixir/tags?page=1&name=ubuntu
# https://hub.docker.com/_/ubuntu?tab=tags
#
# This file is based on these images:
#
#   - https://hub.docker.com/r/hexpm/elixir/tags - for the build image
#   - https://hub.docker.com/_/debian?tab=tags&page=1&name=bullseye-20241202-slim - for the release image
#   - https://pkgs.org/ - resource for finding needed packages
#   - Ex: hexpm/elixir:1.17.3-erlang-27.1.2-debian-bullseye-20241202-slim
#
ARG ELIXIR_VERSION=1.20.1
ARG OTP_VERSION=29.0.1
# The builder's Debian date has to be one hexpm/elixir publishes for these
# versions. The runner below is a separate, newer bookworm image.
ARG DEBIAN_VERSION=bookworm-20260610



ARG BUILDER_IMAGE="hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"

# mix.exs without what the dependencies don't depend on: the version (all that
# a release changes), and the settings of the docs and the usage rules. So
# changing those keeps the cached deps layers below instead of recompiling
# every dependency.
FROM ${BUILDER_IMAGE} AS deps_manifest
COPY mix.exs /
RUN sed -i 's/^\( *@version \)".*"$/\1"0.0.0"/' /mix.exs \
    && sed -i -e '/^  defp docs do$/,/^  end$/c\  defp docs, do: []' \
        -e '/^  defp usage_rules do$/,/^  end$/c\  defp usage_rules, do: []' /mix.exs \
    && grep -q '@version "0.0.0"' /mix.exs \
    && grep -q 'defp docs, do: \[\]' /mix.exs \
    && grep -q 'defp usage_rules, do: \[\]' /mix.exs

FROM ${BUILDER_IMAGE} AS builder

# install build dependencies
RUN apt-get update -y && apt-get install -y build-essential git nodejs npm \
    && apt-get clean && rm -f /var/lib/apt/lists/*_*

# prepare build dir
WORKDIR /app

# install hex + rebar
RUN mix local.hex --force && \
    mix local.rebar --force

# set build ENV
ENV MIX_ENV="prod"

# install mix dependencies
COPY --from=deps_manifest /mix.exs ./
COPY mix.lock ./
RUN mix deps.get --only $MIX_ENV
RUN mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile

RUN mix assets.setup

# The npm packages, exactly as locked. Before the sources, which change more often.
COPY assets/package.json assets/package-lock.json assets/
RUN npm ci --prefix assets

# The real mix.exs, with the version the release is built with.
COPY mix.exs ./
COPY priv priv

COPY lib lib

# Compile the release
RUN mix compile

COPY assets assets

# compile assets
RUN mix assets.deploy

# Changes to config/runtime.exs don't require recompiling the code
COPY config/runtime.exs config/

COPY rel rel
RUN mix release

# start a new build stage so that the final image will only contain
# the compiled release and other runtime necessities
#
# Any bookworm image runs the release, so the runner tracks the newest one for
# its security fixes. The tag is written out so Dependabot can bump it.
# Debian publishes security fixes between image tags, so the runner also
# upgrades its packages; otherwise Trivy flags them until the next tag.
FROM debian:bookworm-20261218-slim AS final
# The date of the upgrade: a new one is what makes the build cache redo it.
ARG UPGRADED_ON=unknown
RUN echo "Packages as of ${UPGRADED_ON}" && apt-get update -y && \
  apt-get upgrade -y && \
  apt-get install -y libstdc++6 openssl libncurses5 locales ca-certificates \
  && apt-get clean && rm -f /var/lib/apt/lists/*_*

# Set the locale
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"
RUN chown nobody /app

# set runner ENV
ENV MIX_ENV="prod"

# `bin/secant_service rpc` and `remote` connect to the running service through
# Erlang's distribution. Its default is to listen on every interface; both are
# run in the container, so the loopback interface is enough.
# An ELIXIR_ERL_OPTIONS in .env replaces the last line, so it has to repeat it.
ENV RELEASE_NODE=secant_service@localhost
ENV ERL_EPMD_ADDRESS=127.0.0.1
ENV ELIXIR_ERL_OPTIONS="-kernel inet_dist_use_interface {127,0,0,1}"

# Only copy the final release from the build stage
COPY --from=builder --chown=nobody:root /app/_build/${MIX_ENV}/rel/secant_service ./

USER nobody

# The self-signed certificate (see rel/overlays/bin/server). As a volume it is
# kept when the container is replaced by one of a newer image, also if the
# compose file doesn't name the volume. Created before it is declared, as the
# volume takes over the owner and the mode.
RUN mkdir -m 700 /app/tls
VOLUME /app/tls

# If using an environment that doesn't automatically reap zombie processes, it is
# advised to add an init process such as tini via `apt-get install`
# above and adding an entrypoint. See https://github.com/krallin/tini for details
# ENTRYPOINT ["/tini", "--"]

# exec, so the server replaces sh as PID 1 and gets the SIGTERM from
# `docker stop`. Under sh it was killed after the 10 s grace period instead.
CMD ["sh", "-c", "/app/bin/migrate && exec /app/bin/server"]