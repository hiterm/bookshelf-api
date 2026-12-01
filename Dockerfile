# https://docs.docker.com/language/rust/develop/

FROM rust:1.98.0-trixie@sha256:7f7a53a25a0319dd8284e279d529d45759cb384d59b14cc6806132910f45522e AS build-stage

ARG APP_NAME=bookshelf-api

ARG BUILDDIR=/app
WORKDIR ${BUILDDIR}

ARG USE_SCCACHE=0
RUN if [ "$USE_SCCACHE" = 1 ]; then \
      set -e; \
      archive=sccache-v0.20.0-x86_64-unknown-linux-musl.tar.gz; \
      temp_dir="$(mktemp -d)"; \
      cd "$temp_dir"; \
      curl --fail --silent --show-error --location \
        "https://github.com/mozilla/sccache/releases/download/v0.20.0/$archive" -o "$archive"; \
      echo "c3c5db9cd7e3be12b7bab350d8fe8ae7dcfb7269d5432b269e0dffa1a87c6ed2  $archive" | sha256sum --check; \
      tar -xzf "$archive" --strip-components=1 --wildcards '*/sccache'; \
      install -m 0755 sccache /usr/local/bin/sccache; \
      rm -rf "$temp_dir"; \
    fi

ARG SCCACHE_GHA_VERSION

# Build the application.
# Leverage a cache mount to /usr/local/cargo/registry/
# for downloaded dependencies and a cache mount to /app/target/ for
# compiled dependencies which will speed up subsequent builds.
# Leverage a bind mount to the src directory to avoid having to copy the
# source code into the container. Once built, copy the executable to an
# output directory before the cache mounted /app/target is unmounted.
RUN --mount=type=bind,source=src,target=src \
    --mount=type=bind,source=Cargo.toml,target=Cargo.toml \
    --mount=type=bind,source=Cargo.lock,target=Cargo.lock \
    --mount=type=bind,source=e2e,target=e2e \
    --mount=type=cache,target=${BUILDDIR}/target/ \
    --mount=type=cache,target=/usr/local/cargo/registry/ \
    --mount=type=secret,id=actions_results_url,env=ACTIONS_RESULTS_URL \
    --mount=type=secret,id=actions_runtime_token,env=ACTIONS_RUNTIME_TOKEN \
    --mount=type=bind,source=migrations,target=migrations \
    <<EOF
set -e
if [ "$USE_SCCACHE" = 1 ]; then
    : "${ACTIONS_RESULTS_URL:?Missing GitHub Actions cache endpoint}"
    : "${ACTIONS_RUNTIME_TOKEN:?Missing GitHub Actions cache token}"
    : "${SCCACHE_GHA_VERSION:?Missing sccache cache namespace}"
    # GitHub.com uses cache API v2. The runner's flag is absent inside BuildKit.
    export ACTIONS_CACHE_SERVICE_V2=true SCCACHE_GHA_VERSION SCCACHE_GHA_ENABLED=on
    # Avoid blocking server startup on the retry layer's storage probe in v0.20.0.
    export SCCACHE_SKIP_CACHE_CHECK=1 RUSTC_WRAPPER=/usr/local/bin/sccache
    SCCACHE_ERROR_LOG=$(mktemp)
    export SCCACHE_ERROR_LOG SCCACHE_LOG=warn
    trap 'rm -f "$SCCACHE_ERROR_LOG"' EXIT
    sccache --start-server
fi
cargo_started=$(date +%s)
cargo build --locked --release
echo "Cargo build elapsed: $(($(date +%s) - cargo_started)) seconds"
if [ "$USE_SCCACHE" = 1 ]; then
    sccache --stop-server
    # Only publish aggregate error classes. The raw log can contain request URLs.
    awk '
        /RateLimited|429 Too Many Requests/ { rate_limited++ }
        /PermissionDenied|403 Forbidden/ { permission_denied++ }
        END {
            printf "sccache rate-limit log entries: %d\n", rate_limited
            printf "sccache permission-denied log entries: %d\n", permission_denied
        }
    ' "$SCCACHE_ERROR_LOG"
fi
cp ./target/release/$APP_NAME /bin/server
cp ./target/release/check_tls /bin/check_tls
EOF


# Shared base for the production image and the TLS regression-test image.
# Both stages inherit ca-certificates from here, ensuring that the regression
# test (tls-check) exercises the exact same certificate environment as
# production. Removing ca-certificates from this stage breaks both.
FROM debian:trixie-slim@sha256:020c0d20b9880058cbe785a9db107156c3c75c2ac944a6aa7ab59f2add76a7bd AS base

# https://ianwwagner.com/reqwest-0-13-upgrade-and-webpki.html
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# Create a non-privileged user that the app will run under.
# See https://docs.docker.com/build/building/best-practices/#user
ARG UID=10001
RUN useradd -l -M -u "${UID}" -d "/nonexistent" -s "/sbin/nologin" appuser
USER appuser


# Regression test image for the CA certificate fix (PR #187).
# Verifies that reqwest can establish an HTTPS connection using the system
# trust store inherited from the base stage. Placed before the production
# stage so that the production image remains the default build target.
# Usage: docker build --target tls-check -t bookshelf-api:tls-check .
#        docker run --rm bookshelf-api:tls-check
FROM base AS tls-check

COPY --from=build-stage /bin/check_tls /bin/

CMD ["/bin/check_tls"]


# Production image — default build target (must be the last stage).
FROM base

COPY --from=build-stage /bin/server /bin/

CMD ["/bin/server"]
