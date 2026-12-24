# Stage 1: Compile on Alpine 3.24
FROM alpine:3.24 AS builder

RUN apk add --no-cache \
    build-base \
    cmake \
    curl \
    git \
    linux-headers \
    ninja \
    openssl-dev \
    qt6-qtbase-dev \
    qt6-qtbase-private-dev \
    qt6-qttools-dev \
    zlib-dev

WORKDIR /build

# 1. Download, compile, and install Boost statically into /usr/local
# --with-charconv builds libboost_charconv.a required by Boost.JSON header-only mode in Boost 1.93+
ARG BOOST_VERSION=1.93.0
RUN BOOST_UNDERSCORE="$(echo "$BOOST_VERSION" | tr '.' '_')" \
    && curl -fLO "https://archives.boost.io/release/${BOOST_VERSION}/source/boost_${BOOST_UNDERSCORE}.tar.gz" \
    && tar -xzf "boost_${BOOST_UNDERSCORE}.tar.gz" \
    && cd "boost_${BOOST_UNDERSCORE}" \
    && ./bootstrap.sh \
    && ./b2 -j$(nproc) \
        variant=release \
        link=static \
        threading=multi \
        cxxflags="-std=c++17 -fPIC" \
        --prefix=/usr/local \
        --with-system \
        --with-charconv \
        install \
    && cd .. \
    && rm -rf "boost_${BOOST_UNDERSCORE}"*

# 2. Clone & compile your libtorrent fork statically (WebTorrent enabled by default)
RUN git clone --recurse-submodules https://github.com/Razor221/libtorrent.git \
    && cd libtorrent \
    && cmake -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_STANDARD=17 \
        -DCMAKE_INSTALL_PREFIX=/usr/local \
        -DBUILD_SHARED_LIBS=OFF \
        -DBOOST_ROOT=/usr/local \
    && cmake --build build -j$(nproc) \
    && cmake --install build \
    && cd .. \
    && rm -rf libtorrent

# 3. Clone & compile qBittorrent (auto-resolves latest stable release by default)
# CMAKE_CXX_STANDARD_LIBRARIES appends libboost_charconv.a after libtorrent-rasterbar.a
ARG QBT_VERSION=latest
RUN if [ "$QBT_VERSION" = "latest" ]; then \
        QBT_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/qbittorrent/qBittorrent/releases/latest)" \
        && QBT_TAG="${QBT_URL##*/}"; \
    else \
        QBT_TAG="$QBT_VERSION"; \
    fi \
    && case "$QBT_TAG" in \
        release-[0-9]*) echo "=== Building qBittorrent $QBT_TAG ===" ;; \
        *) echo "ERROR: Unexpected tag '$QBT_TAG'" >&2; exit 1 ;; \
    esac \
    && git clone --depth 1 --branch "$QBT_TAG" --single-branch https://github.com/qbittorrent/qBittorrent.git \
    && cd qBittorrent \
    && cmake -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/usr/local \
        -DBOOST_ROOT=/usr/local \
        -DCMAKE_CXX_STANDARD_LIBRARIES="/usr/local/lib/libboost_charconv.a" \
        -DGUI=OFF \
    && cmake --build build -j$(nproc) \
    && cmake --install build \
    && cd .. \
    && rm -rf qBittorrent


# Stage 2: Inject into LinuxServer's official container
FROM lscr.io/linuxserver/qbittorrent:latest

# Install required Qt6 runtime shared libraries to satisfy dynamic symbols
RUN apk add --no-cache \
    qt6-qtbase \
    qt6-qtbase-sqlite

# Overwrite LinuxServer's stock executable with your compiled binary
COPY --from=builder /usr/local/bin/qbittorrent-nox /app/qbittorrent-nox