# Foxshire image: `solidcraft-cli serve` (host CAD session + thin browser viewer + host agent).
# Native build only — the CLI does not depend on the egui app, so no wasm and no ui-egui here.
# Built on komodo-node by .gitea/workflows/foxshire-deploy.yml from the git ref; cache mounts keep
# cargo's registry and target between builds on that host.
ARG RUST_VERSION=1.99.1

FROM rust:${RUST_VERSION}-slim-bookworm AS build
ARG SOLIDCRAFT_BUILD_COMMIT=unknown
ARG CARGO_BUILD_JOBS=3
# komodo-node is shared (Gitea, Authentik, Komodo periphery). Thin LTO plus line tables pushed it into full swap
# (run 190860: 4 GB swap exhausted, periphery stopped answering). The server binary doesn't need them.
ENV SOLIDCRAFT_BUILD_COMMIT=${SOLIDCRAFT_BUILD_COMMIT} CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS} \
    CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_DEBUG=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
RUN apt-get update \
 && apt-get install -y --no-install-recommends pkg-config ca-certificates \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY . .
RUN --mount=type=cache,id=solidcraft-cargo-registry,target=/usr/local/cargo/registry \
    --mount=type=cache,id=solidcraft-target,target=/src/target \
    cargo build --release --locked -p solidcraft-cli \
 && cp target/release/solidcraft-cli /usr/local/bin/solidcraft-cli

FROM debian:bookworm-slim
# curl: the serve agent calls OpenAI-compatible APIs through curl. mesa/vulkan: optional --render-gpu snapshots.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl libvulkan1 mesa-vulkan-drivers \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --uid 10001 cad \
 && mkdir -p /designs && chown cad:cad /designs
COPY --from=build /usr/local/bin/solidcraft-cli /usr/local/bin/solidcraft-cli
COPY LICENSE-MIT LICENSE-APACHE NOTICE THIRD-PARTY-LICENSES.txt /usr/share/doc/solidcraft/
USER cad
WORKDIR /designs
VOLUME /designs
ENV SC_LISTEN=127.0.0.1:8787
HEALTHCHECK --interval=30s --timeout=5s CMD curl -fsS http://${SC_LISTEN}/api/v1/health || exit 1
# Loopback + --no-token: only the host's Caddy (network_mode host) reaches it, and Caddy gates with Authentik.
ENTRYPOINT ["/bin/sh", "-c", "exec solidcraft-cli serve --listen \"$SC_LISTEN\" --no-token --dir /designs ${SC_API_URL:+--api-url \"$SC_API_URL\" --api-model \"$SC_API_MODEL\" --api-key-env \"$SC_API_KEY_ENV\"} ${SC_ALLOW_ORIGIN:+--allow-origin \"$SC_ALLOW_ORIGIN\"} --approval auto \"$@\"", "--"]
