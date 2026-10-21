# The OTR interop image: independent OTR implementations the secret chats
# are tested against (tests/otr-interop/, `make test-otr-interop`), beside
# tclsh 9 to run our own engine with the extensions docker/linux.Dockerfile's
# image built into _build/ext/ (the same Debian, so they load here). A
# test-only image: nothing built here ships.
#
#   libotr 4.1.1        C, the reference implementation (Debian's
#                       libotr5-dev); tests/otr-interop/libotr_peer.c
#   python3-otr 2.1.0   pure Python, AG Projects' (Blink, SylkServer), over
#                       gmpy2 and cryptography: OTR v2 and v3 with SMP;
#                       from its release tarball with its python3-application
#                       3.0.12 (neither is in Debian), pinned by SHA-256
#   python-potr 1.0.2   pure Python (Debian's python3-potr, Gajim's old OTR
#                       plugin's library): it speaks OTR v2 only, so it is
#                       the check that a v2-only peer and our v3-only engine
#                       refuse each other cleanly, not an interop partner
#
# Driven by docker/run.sh's `otr` profile (libtacky-build:otr).
FROM docker.io/library/debian:trixie-slim@sha256:d7e12182ce18b85b93007c1dedf31f2d29e01ccf3182cc4017c709b6259bc132

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential pkg-config make curl ca-certificates \
        tcl9.0 tcllib \
        libotr5-dev python3 python3-potr \
        python3-gmpy2 python3-cryptography python3-zope.interface \
    && rm -rf /var/lib/apt/lists/*

ARG PYOTR_SHA256=50c5e5438ac324940759f8eed15e294acb6a678fd6cdead0810878194a4e2450
ARG PYAPP_SHA256=27166b295272ceb1cfbf1efc5b62cad3b12ce581969a04dd29ff367f76ab26f4
RUN mkdir -p /opt/otr-py \
    && curl -fsSL -o /tmp/otr.tgz https://github.com/AGProjects/python3-otr/archive/refs/tags/release-2.1.0.tar.gz \
    && curl -fsSL -o /tmp/app.tgz https://github.com/AGProjects/python3-application/archive/refs/tags/release-3.0.12.tar.gz \
    && printf '%s  %s\n%s  %s\n' "$PYOTR_SHA256" /tmp/otr.tgz "$PYAPP_SHA256" /tmp/app.tgz | sha256sum -c - \
    && tar -xzf /tmp/otr.tgz -C /tmp && tar -xzf /tmp/app.tgz -C /tmp \
    && cp -r /tmp/python3-otr-release-2.1.0/otr /tmp/python3-application-release-3.0.12/application /opt/otr-py/ \
    && rm -rf /tmp/*.tgz /tmp/python3-* \
    && chmod -R a+rX /opt/otr-py
ENV PYTHONPATH=/opt/otr-py
