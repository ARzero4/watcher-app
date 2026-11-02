# Builds the legal-torrent helper (torrent/) for x86_64 Linux. TLS is rustls, so it needs
# nothing from the system beyond glibc.
#   docker build -f tool/linux-torrent.Dockerfile --output dist/linux/torrent torrent
FROM rust:1.97-bookworm AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked \
    && cp target/release/watcher-torrent /watcher-torrent \
    && ldd /watcher-torrent

FROM scratch
COPY --from=build /watcher-torrent /
