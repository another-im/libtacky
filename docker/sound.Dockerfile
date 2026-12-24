# The sound server image: real sound servers for tacky-media's calls to lose
# and get back (tacky-media/tests/sound_server.sh, `make test-sound-server`),
# each started by the test in a runtime directory of its own, with null sinks
# and no sound card. The build image has none, nor libpulse. A test-only
# image: nothing is built here, and it runs what docker/linux.Dockerfile's
# image built (the same Debian).
#
#   pulseaudio                             the original
#   pipewire, wireplumber, pipewire-pulse  what most desktops run now
#   valgrind                               for a run by hand (WRAP=valgrind)
#
# Driven by docker/run.sh's `sound` profile (libtacky-build:sound).
FROM docker.io/library/debian:trixie-slim@sha256:d7e12182ce18b85b93007c1dedf31f2d29e01ccf3182cc4017c709b6259bc132

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        make pulseaudio pulseaudio-utils pipewire pipewire-pulse wireplumber valgrind \
    && rm -rf /var/lib/apt/lists/*
