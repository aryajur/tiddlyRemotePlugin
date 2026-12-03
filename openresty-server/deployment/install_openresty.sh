#!/bin/bash
# OpenResty installation for the TiddlyWiki remote storage server.
# House install_openresty.sh (MuhoortService / MuhoortLLM), trimmed to what this server
# needs: OpenResty built from source into /usr/local/openresty (no system service, so it
# never starts anything by itself and never takes port 80), plus the Lua libraries.
#
# Called by deploy_server.sh. On its own (as your normal user, NOT root; sudo is asked):
#     deployment/install_openresty.sh            build + install OpenResty, then the libraries
#     deployment/install_openresty.sh --libs     only the Lua libraries (OpenResty already there)
#
# SHARED SERVER: if /usr/local/openresty already exists (another house service uses it),
# deploy_server.sh does not rebuild it - it only adds the missing libraries (opm adds
# files, it never removes or changes another service's libraries).

OPENRESTY_VERSION="1.27.1.2"
OPENRESTY_URL="https://openresty.org/download/openresty-${OPENRESTY_VERSION}.tar.gz"
WORK_DIR="$HOME/openresty-build"
MAKE_JOBS="2"
OPENRESTY_PATHS="/usr/local/openresty/bin:/usr/local/openresty/nginx/sbin"

# Lua libraries the server uses (opm package -> the module name to test)
LIBS=("fffonion/lua-resty-openssl:resty.openssl" "leafo/pgmoon:pgmoon" "3scale/lua-resty-env:resty.env")

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
DEPLOY_LOG_FILE="${DEPLOY_LOG_FILE:-}"
_log() { echo -e "$1$2${NC}"; [ -n "$DEPLOY_LOG_FILE" ] && echo "$(date '+%Y-%m-%d %H:%M:%S') [OPENRESTY] $2" >> "$DEPLOY_LOG_FILE"; return 0; }
log_info()    { _log "$BLUE"   "[INFO] $1"; }
log_success() { _log "$GREEN"  "[SUCCESS] $1"; }
log_warn()    { _log "$YELLOW" "[WARN] $1"; }
log_error()   { _log "$RED"    "[ERROR] $1"; }

if [ "$EUID" -eq 0 ]; then
    log_error "Do not run this script as root. Run it as your normal user; sudo is asked when needed."
    exit 1
fi

install_libs() {
    export PATH="$OPENRESTY_PATHS:$PATH"
    for entry in "${LIBS[@]}"; do
        local pkg="${entry%%:*}" mod="${entry##*:}"
        if resty -e "require('$mod')" >/dev/null 2>&1; then
            log_success "Lua library present: $pkg"
        else
            log_info "Installing Lua library: $pkg"
            if ! sudo env PATH="$OPENRESTY_PATHS:$PATH" opm get "$pkg"; then
                log_error "opm get $pkg failed"
                return 1
            fi
            if ! resty -e "require('$mod')" >/dev/null 2>&1; then
                log_error "$pkg was installed but '$mod' still cannot be loaded"
                return 1
            fi
            log_success "Lua library installed: $pkg"
        fi
    done
    return 0
}

if [ "$1" = "--libs" ]; then
    install_libs || exit 1
    exit 0
fi

#############################################################################
# Build and install OpenResty
#############################################################################
log_info "Installing OpenResty $OPENRESTY_VERSION (build from source, about 5-10 minutes)"

log_info "Installing build dependencies (apt)..."
sudo apt-get update
if ! sudo apt-get install -y libpcre3-dev libssl-dev perl make build-essential curl zlib1g-dev wget; then
    log_error "Failed to install the build dependencies"
    exit 1
fi

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR" && cd "$WORK_DIR" || exit 1
log_info "Downloading $OPENRESTY_URL"
if ! wget -q "$OPENRESTY_URL"; then
    log_error "Download failed (is the server allowed to reach openresty.org?)"
    exit 1
fi
tar -xzf "openresty-${OPENRESTY_VERSION}.tar.gz" && cd "openresty-${OPENRESTY_VERSION}/" || exit 1

# Same options as the house build (the postgres module is not needed: pgmoon is used)
log_info "Configuring..."
if ! ./configure -j${MAKE_JOBS} \
        --with-pcre-jit \
        --with-ipv6 \
        --with-http_realip_module \
        --with-http_ssl_module \
        --with-http_v2_module \
        --with-stream \
        --with-stream_ssl_module > "$WORK_DIR/configure.log" 2>&1; then
    log_error "configure failed - see $WORK_DIR/configure.log"
    exit 1
fi
log_info "Building..."
if ! make -j${MAKE_JOBS} > "$WORK_DIR/make.log" 2>&1; then
    log_error "make failed - see $WORK_DIR/make.log"
    exit 1
fi
log_info "Installing into /usr/local/openresty (sudo)..."
if ! sudo make install > "$WORK_DIR/install.log" 2>&1; then
    log_error "make install failed - see $WORK_DIR/install.log"
    exit 1
fi
log_success "OpenResty installed: $(/usr/local/openresty/bin/openresty -v 2>&1)"

# PATH for interactive shells (the server scripts set their own PATH)
if [ -f "$HOME/.bashrc" ] && ! grep -q "/usr/local/openresty" "$HOME/.bashrc"; then
    echo "export PATH=\"$OPENRESTY_PATHS:\$PATH\"" >> "$HOME/.bashrc"
    log_success "OpenResty added to PATH in ~/.bashrc"
fi

cd "$HOME" && rm -rf "$WORK_DIR"

install_libs || exit 1
log_success "OpenResty ready"
