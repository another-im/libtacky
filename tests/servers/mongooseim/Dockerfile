# MongooseIM for tests/servers/with_mongooseim.sh, built from the release's
# source: Erlang Solutions publish the releases after 6.6.0 only to their
# login-gated registry (docker.trymongoose.im), and Docker Hub's
# erlangsolutions/mongooseim stops at 6.6.0 plus a :latest of master. The tag
# and its commit are pinned (the clone is checked against MIM_COMMIT), the
# build and runtime bases by digest; move them on purpose.
#
# Build stage: OTP 28 (MongooseIM 6.13.0 needs 27 or later; its CI runs 28.4
# and 29.0), `make rel` as the project documents it (tools/configure, then
# rebar3 as prod release), which fetches its dependencies from hex.pm and
# GitHub at their rebar.lock versions.
FROM docker.io/library/erlang:28@sha256:c4bd0ab8fe5fdb6b9ce73217d22f4e2ba71a26bbef103e1837bdb107511c000d AS build

ARG MIM_VERSION=6.13.0
ARG MIM_COMMIT=7125e3fbd327cf081d16493b5bc96d4d9c2fe413

RUN apt-get update \
    && apt-get install -y --no-install-recommends git make gcc g++ libssl-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

RUN git clone --depth 1 --branch "${MIM_VERSION}" https://github.com/esl/MongooseIM /src \
    && test "$(git -C /src rev-parse HEAD)" = "${MIM_COMMIT}"
WORKDIR /src
RUN make rel \
    && cp -a _build/prod/rel/mongooseim /usr/lib/mongooseim

# Runtime: the release carries its own ERTS; Debian 13 is what it was built
# on (the erlang:28 image's base), for the same OpenSSL and libc.
FROM docker.io/library/debian:trixie-slim@sha256:4876fdea29cac1a33a3195f1eb1952feb1fca7dd6dd00be3e2f1879cf20d34d2

RUN apt-get update \
    && apt-get install -y --no-install-recommends libssl3t64 zlib1g libncurses6 procps \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /usr/lib/mongooseim /usr/lib/mongooseim
# The PostgreSQL schema the rig loads into its database before the server
# starts (with_mongooseim.sh).
COPY --from=build /src/priv/pg.sql /usr/lib/mongooseim/pg.sql
# `mim-register user domain password`: the argument order of ejabberdctl and
# prosodyctl register, so omemo-bot/with_bot.sh registers its bots here the
# same way (mongooseimctl takes named options).
COPY mim-register /usr/local/bin/mim-register

ENV PATH=/usr/lib/mongooseim/bin:$PATH
WORKDIR /usr/lib/mongooseim
CMD ["/usr/lib/mongooseim/bin/mongooseim", "foreground"]
