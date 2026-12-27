# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# The connector supervisor (decision 0134): one static musl binary on distroless,
# built natively per architecture like the server image (no QEMU). The same image
# runs the supervisor, each connector's egress gateway and the volume chown helper.

# rust:1.97.1-alpine, pinned by digest alone so the tag cannot disagree with it.
FROM rust@sha256:3c38f3f82c2f3d73da3b38e18d279393a04cb43ddded0e35088a8c3324d40900 AS builder
RUN apk add --no-cache musl-dev
WORKDIR /build

# Manifests and empty sources only, so this stage rebuilds when a dependency changes and not on every source edit.
FROM builder AS deps
COPY Cargo.toml Cargo.lock rust-toolchain.toml ./
COPY .cargo .cargo
COPY vendor vendor
COPY crates/slimm-discord/Cargo.toml crates/slimm-discord/Cargo.toml
COPY crates/slimm-supervisor/Cargo.toml crates/slimm-supervisor/Cargo.toml
# The other manifests too, with stubs, so the workspace matches Cargo.lock; only the supervisor is built.
COPY crates/slimm-server/Cargo.toml crates/slimm-server/Cargo.toml
COPY crates/slimm-portal/Cargo.toml crates/slimm-portal/Cargo.toml
COPY crates/slimm-slack-signin/Cargo.toml crates/slimm-slack-signin/Cargo.toml
COPY crates/slimm-discord-reader/Cargo.toml crates/slimm-discord-reader/Cargo.toml
COPY crates/log-copy/Cargo.toml crates/log-copy/Cargo.toml
COPY crates/log-core/Cargo.toml crates/log-core/Cargo.toml
COPY crates/slimm-fake-discord/Cargo.toml crates/slimm-fake-discord/Cargo.toml
COPY crates/slimm-slack-reader/Cargo.toml crates/slimm-slack-reader/Cargo.toml
COPY crates/slimm-fake-slack/Cargo.toml crates/slimm-fake-slack/Cargo.toml
RUN mkdir -p crates/slimm-supervisor/src crates/slimm-server/src crates/slimm-server/benches \
        crates/slimm-discord/src crates/slimm-discord-reader/src crates/slimm-fake-discord/src crates/log-copy/src crates/log-core/src \
        crates/slimm-slack-reader/src crates/slimm-fake-slack/src crates/slimm-portal/src crates/slimm-slack-signin/src \
    && touch crates/slimm-supervisor/src/lib.rs crates/slimm-server/src/lib.rs \
        crates/slimm-discord/src/lib.rs crates/slimm-discord-reader/src/lib.rs crates/slimm-fake-discord/src/lib.rs \
        crates/log-copy/src/lib.rs crates/log-core/src/lib.rs \
        crates/slimm-slack-reader/src/lib.rs crates/slimm-fake-slack/src/lib.rs crates/slimm-portal/src/lib.rs crates/slimm-slack-signin/src/lib.rs \
    && echo 'fn main() {}' \
        | tee crates/slimm-supervisor/src/main.rs crates/slimm-server/src/main.rs crates/slimm-fake-discord/src/main.rs \
            crates/slimm-fake-slack/src/main.rs crates/slimm-portal/src/main.rs \
        > crates/slimm-server/benches/hot_paths.rs \
    && cargo build --locked --release --bin slimm-supervisor \
    && cargo clean --release --package slimm-supervisor

FROM deps AS release
COPY crates/slimm-supervisor/src crates/slimm-supervisor/src
RUN cargo build --locked --release --bin slimm-supervisor \
    && cp target/release/slimm-supervisor /slimm-supervisor

# gcr.io/distroless/static-debian12:nonroot, pinned by digest alone.
FROM gcr.io/distroless/static-debian12@sha256:1b7b9f0f0e0a1d2155f531db587cc48ec26aaf97ab64364225f5bf18a054e66a
COPY --from=release /slimm-supervisor /usr/local/bin/slimm-supervisor
USER nonroot
ENTRYPOINT ["/usr/local/bin/slimm-supervisor"]
