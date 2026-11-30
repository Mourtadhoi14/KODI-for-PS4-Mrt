#!/usr/bin/env bash
#
# setup-m1-deps.sh — Recreate the ephemeral M1 build environment.
#
# The Kodi PS4 cross-build depends on artifacts that live outside the repo
# (/tmp) and disappear on reboot.  This script recreates them idempotently:
# running it twice is a no-op for already valid artifacts.
#
# Artifacts produced:
#   /tmp/ps4sdk-include-copy        Staging copy of the PS4 SDK headers
#   /tmp/kodi-ps4-host-includes     Host headers missing from the PS4 sysroot
#   /tmp/TexturePacker-build        Native (host) TexturePacker binary
#   /tmp/kodi-ps4-host-tools        Host build tools (flatc, JsonSchemaBuilder)
#   /tmp/kodi-deps-ps4              Target libraries (TinyXML, FreeType, curl, ...)
#   /tmp/nasm-ps4                   NASM assembler built from source
#
# Usage: ./scripts/setup-m1-deps.sh [--force]
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PS4SDK="${PS4SDK:-${OO_PS4_TOOLCHAIN:-$HOME/ps4sdk/OpenOrbis/PS4Toolchain}}"
STAGE_SDK="${PS4_INCLUDE_COPY:-${HOME}/kodi-build-deps/ps4sdk-include-copy}"
STAGE_HOST="${PS4_HOST_INCLUDES:-${HOME}/kodi-build-deps/kodi-ps4-host-includes}"
TP_BUILD="${TEXTUREPACKER_BUILD:-${HOME}/kodi-build-deps/TexturePacker-build}"
DEPS_PS4="${DEPS_PS4:-${HOME}/kodi-deps-ps4}"
NASM_PREFIX="${NASM_PREFIX:-${HOME}/kodi-build-deps/nasm-ps4}"
NASM_VERSION=2.16.03
TINYXML_VERSION=2.6.2_2
FLATBUFFERS_VERSION=23.3.3
FREETYPE_VERSION=2.14.2
CURL_VERSION=8.20.0
ZLIB_VERSION=1.3.2
PCRE2_VERSION=10.47
SQLITE3_VERSION=3390400
FRIBIDI_VERSION=1.0.16
HARFBUZZ_VERSION=14.2.0
LIBASS_VERSION=0.17.5
OPENSSL_VERSION=3.5.7
PUGIXML_VERSION=1.14
XZ_VERSION=5.4.6
LIBDVDNAV_VERSION=7.0.0
LIBDVDREAD_VERSION=7.0.1
HOST_TOOLS="${HOST_TOOLS:-${HOME}/kodi-build-deps/kodi-ps4-host-tools}"

FORCE=0
[[ "${1:-}" == "--force" ]] && FORCE=1

log() { printf '\033[1;36m[setup]\033[0m %s\n' "$*"; }
ok()  { printf '\033[1;32m[ ok ]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[fail]\033[0m %s\n' "$*" >&2; exit 1; }

[[ -d "$PS4SDK/include" ]] || die "PS4 SDK not found at $PS4SDK (set PS4SDK=...)"

# --------------------------------------------------------------------------
# 1. SDK patches owned by this repo
# --------------------------------------------------------------------------
# The PS4 SDK ships libc++ 11, which has no <ranges>.  Install the polyfill
# kept under tools/ps4/include before the headers are staged.
if [[ $FORCE -eq 1 || ! -f "$PS4SDK/include/ranges" ]] || \
   ! cmp -s "$REPO_ROOT/tools/ps4/include/ranges" "$PS4SDK/include/ranges"; then
  log "installing std::ranges polyfill -> $PS4SDK/include/ranges"
  cp "$REPO_ROOT/tools/ps4/include/ranges" "$PS4SDK/include/ranges"
else
  ok "std::ranges polyfill up to date"
fi

if [[ $FORCE -eq 1 || ! -f "$PS4SDK/include/sys/sysctl.h" ]] || \
   ! cmp -s "$REPO_ROOT/tools/ps4/include/sys/sysctl.h" "$PS4SDK/include/sys/sysctl.h"; then
  log "installing sys/sysctl.h stub -> $PS4SDK/include/sys/sysctl.h"
  mkdir -p "$PS4SDK/include/sys"
  cp "$REPO_ROOT/tools/ps4/include/sys/sysctl.h" "$PS4SDK/include/sys/sysctl.h"
else
  ok "sys/sysctl.h stub up to date"
fi

if [[ $FORCE -eq 1 || ! -f "$PS4SDK/include/sys/endian.h" ]] || \
   ! cmp -s "$REPO_ROOT/tools/ps4/include/sys/endian.h" "$PS4SDK/include/sys/endian.h"; then
  log "installing sys/endian.h stub -> $PS4SDK/include/sys/endian.h"
  mkdir -p "$PS4SDK/include/sys"
  cp "$REPO_ROOT/tools/ps4/include/sys/endian.h" "$PS4SDK/include/sys/endian.h"
else
  ok "sys/endian.h stub up to date"
fi

# The SDK stropts.h redeclares ioctl with a signature that clashes with
# sys/ioctl.h, which breaks any translation unit that includes both.
if grep -q "^int ioctl(int, int, ...);" "$PS4SDK/include/stropts.h"; then
  log "removing the duplicate ioctl declaration from $PS4SDK/include/stropts.h"
  sed -i '/^int ioctl(int, int, ...);$/d' "$PS4SDK/include/stropts.h"
else
  ok "stropts.h ioctl declaration already removed"
fi

# libc++ <cmath> does "using ::abs;", but the SDK math.h does not declare
# abs, so any C++ translation unit that includes <cmath> first fails.
if ! grep -q "^int abs(int);" "$PS4SDK/include/math.h"; then
  log "adding the abs declaration to $PS4SDK/include/math.h"
  python3 - "$PS4SDK/include/math.h" <<'PY'
import sys

path = sys.argv[1]
with open(path) as f:
    text = f.read()

marker = "#ifdef __cplusplus\n}\n#endif\n"
idx = text.rfind(marker)
if idx == -1:
    sys.exit("cannot find the end of the C++ block in math.h")
text = text[:idx] + "int abs(int);\n\n" + text[idx:]
with open(path, "w") as f:
    f.write(text)
PY
else
  ok "math.h abs declaration present"
fi


# El link.x del SDK solo recoge *(.tbss), de modo que las secciones
# .tbss.* (una por cada variable thread_local) quedan como secciones
# sueltas.  El loader de PS4 no las procesa bien y el proceso revienta antes
# de ejecutar los constructores.  Se fusionan todas en .tls.
if grep -qF '*(.tbss.*)' "$PS4SDK/link.x"; then
  ok "link.x already merges the .tbss.* sections"
else
  log "merging the .tbss.* sections in $PS4SDK/link.x"
  python3 - "$PS4SDK/link.x" <<'PY2'
import sys

path = sys.argv[1]
with open(path) as f:
    text = f.read()

old = "\t.tls : {\n\t\t*(.tdata);\n\t\t*(.tbss);\n\t}\n"
new = ("\t.tls : {\n\t\t*(.tdata);\n\t\t*(.tdata.*);\n"
       "\t\t*(.tbss);\n\t\t*(.tbss.*);\n\t}\n")
if old not in text:
    sys.exit("cannot find the .tls block in link.x")
with open(path, "w") as f:
    f.write(text.replace(old, new))
PY2
fi

if grep -q "SORT_BY_INIT_PRIORITY" "$PS4SDK/link.x"; then
  ok "link.x already sorts the init array by priority"
else
  log "adding SORT_BY_INIT_PRIORITY to $PS4SDK/link.x"
  python3 - "$PS4SDK/link.x" <<'PY'
import sys

path = sys.argv[1]
with open(path) as f:
    text = f.read()

old = """\t.init_array : {
\t\t*(.init_array);
\t}
"""
new = """\t.init_array : {
\t\tKEEP (*(SORT_BY_INIT_PRIORITY(.init_array.*)))
\t\tKEEP (*(.init_array))
\t}
"""
if old not in text:
    sys.exit("cannot find the .init_array block in link.x")
with open(path, "w") as f:
    f.write(text.replace(old, new))
PY
fi


# The SDK names the members of struct in6_addr differently from FreeBSD,
# which breaks the OpenSSL and libass sources.
if grep -q "__in6_union" "$PS4SDK/include/netinet/in.h"; then
  log "aligning struct in6_addr with the FreeBSD layout"
  python3 - "$PS4SDK/include/netinet/in.h" <<'PY'
import sys

path = sys.argv[1]
with open(path) as f:
    text = f.read()

old = """struct in6_addr {
\tunion {
\t\tuint8_t __s6_addr[16];
\t\tuint16_t __s6_addr16[8];
\t\tuint32_t __s6_addr32[4];
\t} __in6_union;
};
#define s6_addr __in6_union.__s6_addr
#define s6_addr16 __in6_union.__s6_addr16
#define s6_addr32 __in6_union.__s6_addr32"""

new = """struct in6_addr {
\tunion {
\t\tuint8_t __u6_addr8[16];
\t\tuint16_t __u6_addr16[8];
\t\tuint32_t __u6_addr32[4];
\t} __u6_addr;
};
#define s6_addr __u6_addr.__u6_addr8
#define s6_addr16 __u6_addr.__u6_addr16
#define s6_addr32 __u6_addr.__u6_addr32"""

if old not in text:
    sys.exit("unexpected in6_addr definition in in.h")
with open(path, "w") as f:
    f.write(text.replace(old, new))
PY
else
  ok "struct in6_addr already uses the FreeBSD layout"
fi

# --------------------------------------------------------------------------
# 2. Header staging
# --------------------------------------------------------------------------
if [[ $FORCE -eq 1 || ! -d "$STAGE_SDK/GLES2" ]]; then
  log "staging PS4 SDK headers -> $STAGE_SDK"
  rm -rf "$STAGE_SDK"
  cp -a "$PS4SDK/include" "$STAGE_SDK"
else
  ok "PS4 SDK headers staged ($STAGE_SDK)"
fi
# The staged copy is what the toolchain puts on the include path, so keep it
# in sync with the patches applied to the SDK.
cp "$PS4SDK/include/ranges" "$STAGE_SDK/ranges"
cp "$PS4SDK/include/stropts.h" "$STAGE_SDK/stropts.h"
cp "$PS4SDK/include/math.h" "$STAGE_SDK/math.h"
cp "$PS4SDK/include/netinet/in.h" "$STAGE_SDK/netinet/in.h"
mkdir -p "$STAGE_SDK/sys"
cp "$PS4SDK/include/sys/endian.h" "$STAGE_SDK/sys/endian.h"
cp "$PS4SDK/include/math.h" "$STAGE_SDK/math.h"
# The SDK does not ship the compiler intrinsics headers, which some of the
# dependencies (harfbuzz) need.  Only the x86 ones are staged, so the
# compiler provided std* headers keep their precedence.
if [[ ! -f "$STAGE_SDK/emmintrin.h" ]]; then
  log "staging compiler intrinsics headers -> $STAGE_SDK"
  clang_resource="$(clang++ -print-resource-dir)"
  for header in "$clang_resource"/include/*intrin*.h "$clang_resource"/include/mm_malloc.h; do
    [[ -f "$header" ]] && cp "$header" "$STAGE_SDK/"
  done
else
  ok "compiler intrinsics headers staged"
fi
# The SDK only ships GLES2 headers, but the Kodi GLES code needs the GLES3
# enumerations.  The Piglet GL implementation is GLES3 capable, so the host
# headers are staged next to the SDK ones.
if [[ -d /usr/include/GLES3 && ! -d "$STAGE_SDK/GLES3" ]]; then
  log "staging host GLES3 headers -> $STAGE_SDK/GLES3"
  cp -a /usr/include/GLES3 "$STAGE_SDK/GLES3"
fi

# The DVD navigation code only needs the dvdnav headers, the library itself
# is loaded at runtime through the dynamic dll wrapper.
stage_dvd_headers() {
  local name="$1" version="$2" srcdir="$3"
  local work="/tmp/${name}-headers"
  rm -rf "$work"
  mkdir -p "$work"
  curl -L --fail -o "$work/${name}.tar.bz2" \
    "https://mirrors.kodi.tv/build-deps/sources/${name}-${version}.tar.bz2" \
    || die "cannot download $name"
  tar xf "$work/${name}.tar.bz2" -C "$work"
  mkdir -p "$STAGE_SDK/$srcdir"
  cp "$work"/${name}-${version}/src/${srcdir}/*.h "$STAGE_SDK/$srcdir/" 2>/dev/null || true
}

if [[ ! -d "$STAGE_SDK/dvdnav" ]]; then
  log "staging the dvdnav headers -> $STAGE_SDK/dvdnav"
  stage_dvd_headers libdvdnav "$LIBDVDNAV_VERSION" dvdnav
  # version.h is generated by the build, the headers only need the macros.
  sed -e "s/@DVDNAV_MAJOR@/7/" \
      -e "s/@DVDNAV_MINOR@/0/" \
      -e "s/@DVDNAV_SUB@/0/" \
      "/tmp/libdvdnav-headers/libdvdnav-${LIBDVDNAV_VERSION}/src/dvdnav/version.h.in" \
      >"$STAGE_SDK/dvdnav/version.h"
fi

if [[ ! -d "$STAGE_SDK/dvdread" ]]; then
  log "staging the dvdread headers -> $STAGE_SDK/dvdread"
  stage_dvd_headers libdvdread "$LIBDVDREAD_VERSION" dvdread
  if [[ -f "/tmp/libdvdread-headers/libdvdread-${LIBDVDREAD_VERSION}/src/dvdread/version.h.in" ]]; then
    sed -e "s/@DVDREAD_VERSION_MAJOR@/7/" \
        -e "s/@DVDREAD_VERSION_MINOR@/0/" \
        -e "s/@DVDREAD_VERSION_PATCH@/1/" \
        "/tmp/libdvdread-headers/libdvdread-${LIBDVDREAD_VERSION}/src/dvdread/version.h.in" \
        >"$STAGE_SDK/dvdread/version.h"
  fi
fi

if [[ $FORCE -eq 1 || ! -f "$STAGE_HOST/zlib_name_mangling.h" ]]; then
  log "staging host headers -> $STAGE_HOST"
  rm -rf "$STAGE_HOST"
  mkdir -p "$STAGE_HOST"
  cp -a /usr/include/openssl "$STAGE_HOST/" 2>/dev/null || true
  cp -a /usr/include/fontconfig "$STAGE_HOST/" 2>/dev/null || true
  cp /usr/include/zlib.h /usr/include/zconf.h /usr/include/zlib_name_mangling.h \
     "$STAGE_HOST/" 2>/dev/null || true
else
  ok "host headers staged ($STAGE_HOST)"
fi

# --------------------------------------------------------------------------
# 3. TexturePacker (host binary, consumes Kodi texture definitions)
# --------------------------------------------------------------------------
if [[ $FORCE -eq 1 || ! -x "$TP_BUILD/TexturePacker" ]]; then
  log "building TexturePacker (host) -> $TP_BUILD"
  rm -rf "$TP_BUILD"
  cmake -S "$REPO_ROOT/src/kodi/tools/depends/native/TexturePacker/src" \
        -B "$TP_BUILD" \
        -DKODI_SOURCE_DIR="$REPO_ROOT/src/kodi" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
        -DARCH_DEFINES=TARGET_POSIX >"$TP_BUILD.log" 2>&1 \
    || { cat "$TP_BUILD.log"; die "TexturePacker configure/build failed"; }
  cmake --build "$TP_BUILD" -j"$(nproc)" >>"$TP_BUILD.log" 2>&1 \
    || { cat "$TP_BUILD.log"; die "TexturePacker build failed"; }
else
  ok "TexturePacker present ($TP_BUILD/TexturePacker)"
fi

# --------------------------------------------------------------------------
# 3. TinyXML v1 for the PS4 target
# --------------------------------------------------------------------------
if [[ $FORCE -eq 1 || ! -f "$DEPS_PS4/lib/libtinyxml.a" ]]; then
  log "building TinyXML $TINYXML_VERSION for PS4 -> $DEPS_PS4"
  work=/tmp/tinyxml-build-ps4
  rm -rf "$work" "$DEPS_PS4"
  mkdir -p "$work"
  curl -L --fail -o "$work/tinyxml.tar.gz" \
    "https://mirrors.kodi.tv/build-deps/sources/tinyxml-${TINYXML_VERSION}.tar.gz" \
    || die "cannot download TinyXML"
  tar xf "$work/tinyxml.tar.gz" -C "$work"
  pushd "$work/tinyxml-${TINYXML_VERSION}/src" >/dev/null
  clang++ --target=x86_64-pc-freebsd12-elf -fPIC -funwind-tables -nostdinc \
    -isysroot "$PS4SDK" -isystem "$PS4SDK/include" \
    -isystem "$PS4SDK/include/c++/v1" -DTIXML_USE_STL -I../include \
    -c tinyxml.cpp tinyxmlerror.cpp tinyxmlparser.cpp tinystr.cpp \
    || die "TinyXML compile failed"
  ar rcs libtinyxml.a tinyxml.o tinyxmlerror.o tinyxmlparser.o tinystr.o
  mkdir -p "$DEPS_PS4/include" "$DEPS_PS4/lib"
  cp ../include/tinyxml.h ../include/tinystr.h "$DEPS_PS4/include/"
  cp libtinyxml.a "$DEPS_PS4/lib/"
  popd >/dev/null
else
  ok "TinyXML present ($DEPS_PS4/lib/libtinyxml.a)"
fi

# --------------------------------------------------------------------------
# 4. FreeType for the PS4 target
# --------------------------------------------------------------------------
# The SDK ships FreeType 2.5 headers, which are too old for the Kodi guilib
# and shadow the ones built here, so the target gets its own build.
if [[ $FORCE -eq 1 || ! -f "$DEPS_PS4/lib/libfreetype.a" ]]; then
  log "building FreeType $FREETYPE_VERSION for PS4 -> $DEPS_PS4"
  work=/tmp/freetype-ps4-build
  rm -rf "$work"
  mkdir -p "$work"
  curl -L --fail -o "$work/freetype.tar.xz" \
    "https://mirrors.kodi.tv/build-deps/sources/freetype-${FREETYPE_VERSION}.tar.xz" \
    || die "cannot download FreeType"
  tar xf "$work/freetype.tar.xz" -C "$work"
  cmake -S "$work/freetype-${FREETYPE_VERSION}" -B "$work/build" \
    -DCMAKE_TOOLCHAIN_FILE="$REPO_ROOT/cmake/ps4sdk-direct.cmake" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$DEPS_PS4" \
    -DCMAKE_SYSTEM_NAME=Orbis \
    -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
    -DBUILD_SHARED_LIBS=OFF \
    -DFT_DISABLE_ZLIB=ON \
    -DFT_DISABLE_BZIP2=ON \
    -DFT_DISABLE_PNG=ON \
    -DFT_DISABLE_HARFBUZZ=ON \
    -DFT_DISABLE_BROTLI=ON \
    -DFT_REQUIRE_ZLIB=ON \
    >"$work/freetype.log" 2>&1 || { tail -30 "$work/freetype.log"; die "FreeType configure failed"; }
  cmake --build "$work/build" -j"$(nproc)" >>"$work/freetype.log" 2>&1 \
    || { tail -30 "$work/freetype.log"; die "FreeType build failed"; }
  cmake --install "$work/build" >>"$work/freetype.log" 2>&1 \
    || { tail -30 "$work/freetype.log"; die "FreeType install failed"; }
else
  ok "FreeType present ($DEPS_PS4/lib/libfreetype.a)"
fi

# The SDK FreeType headers are older than what Kodi needs and take
# precedence over the ones installed above.
rm -rf "$STAGE_SDK/freetype" "$STAGE_SDK/ft2build.h"

# --------------------------------------------------------------------------
# 5. zlib for the PS4 target
# --------------------------------------------------------------------------
# zlib is built before libcurl: curl needs its headers to compile.
if [[ $FORCE -eq 1 || ! -f "$DEPS_PS4/lib/libz.a" ]]; then
  log "building zlib $ZLIB_VERSION for PS4 -> $DEPS_PS4"
  work=/tmp/zlib-ps4-build
  rm -rf "$work"
  mkdir -p "$work"
  curl -L --fail -o "$work/zlib.tar.xz" \
    "https://mirrors.kodi.tv/build-deps/sources/zlib-${ZLIB_VERSION}.tar.xz" \
    || die "cannot download zlib"
  tar xf "$work/zlib.tar.xz" -C "$work"
  cmake -S "$work/zlib-${ZLIB_VERSION}" -B "$work/build" \
    -DCMAKE_TOOLCHAIN_FILE="$REPO_ROOT/cmake/ps4sdk-direct.cmake" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$DEPS_PS4" \
    -DZLIB_BUILD_TESTING=OFF \
    -DZLIB_BUILD_SHARED=OFF \
    >"$work/zlib.log" 2>&1 || { tail -30 "$work/zlib.log"; die "zlib configure failed"; }
  cmake --build "$work/build" -j"$(nproc)" >>"$work/zlib.log" 2>&1 \
    || { tail -30 "$work/zlib.log"; die "zlib build failed"; }
  cmake --install "$work/build" >>"$work/zlib.log" 2>&1 \
    || { tail -30 "$work/zlib.log"; die "zlib install failed"; }
else
  ok "zlib present ($DEPS_PS4/lib/libz.a)"
fi

# --------------------------------------------------------------------------
# 6. OpenSSL for the PS4 target (curl needs it below)
# --------------------------------------------------------------------------
# Kodi uses the EVP interface for its digests, so the target needs its own
# OpenSSL.  It is built with the generic BSD target, the PS4 libc is
# FreeBSD based.
if [[ $FORCE -eq 1 || ! -f "$DEPS_PS4/lib/libcrypto.a" ]]; then
  log "building OpenSSL $OPENSSL_VERSION for PS4 -> $DEPS_PS4"
  work=/tmp/openssl-ps4-build
  rm -rf "$work"
  mkdir -p "$work"
  curl -L --fail -o "$work/openssl.tar.gz" \
    "https://mirrors.kodi.tv/build-deps/sources/openssl-${OPENSSL_VERSION}.tar.gz" \
    || die "cannot download OpenSSL"
  tar xf "$work/openssl.tar.gz" -C "$work"
  pushd "$work/openssl-${OPENSSL_VERSION}" >/dev/null
  clang_resource="$(clang++ -print-resource-dir)"
  # The PS4 SDK only has the XSI strerror_r, so _GNU_SOURCE must not be
  # defined or OpenSSL picks the wrong variant of it.  _BSD_SOURCE gives
  # access to the BSD extensions (like _setjmp) that it needs.
  CC=clang \
  CFLAGS="--target=x86_64-pc-freebsd12-elf -fPIC -funwind-tables -nostdinc -isysroot $PS4SDK -isystem $PS4SDK/include -isystem $PS4SDK/include/c++/v1 -isystem $STAGE_SDK -isystem $clang_resource/include -D_BSD_SOURCE -D_XOPEN_SOURCE=700 -D_POSIX_C_SOURCE=200809L" \
  LDFLAGS="-nostdlib -fuse-ld=lld -pie -Wl,-m,elf_x86_64 -Wl,--script,$PS4SDK/link.x -Wl,--eh-frame-hdr -L$PS4SDK/lib -lc -lkernel -lc++" \
  perl ./Configure BSD-x86_64 --prefix="$DEPS_PS4" --openssldir="$DEPS_PS4/ssl" \
    no-shared no-tests no-legacy no-dso no-engine no-async \
    >"$work/openssl.log" 2>&1 || { tail -30 "$work/openssl.log"; die "OpenSSL configure failed"; }
  make -j"$(nproc)" build_libs >>"$work/openssl.log" 2>&1 \
    || { tail -40 "$work/openssl.log"; die "OpenSSL build failed"; }
  # Only the libraries are needed, the command line tools do not build on the
  # PS4 (no makecontext, no resolver).
  make install_dev >>"$work/openssl.log" 2>&1 \
    || { tail -30 "$work/openssl.log"; die "OpenSSL install failed"; }
  popd >/dev/null
else
  ok "OpenSSL present ($DEPS_PS4/lib/libcrypto.a)"
fi

# --------------------------------------------------------------------------
# 7. libcurl for the PS4 target
# --------------------------------------------------------------------------
# Kodi links libcurl directly, so the PS4 build needs its own copy.  The
# standard socket backend is used, which the PS4 libc provides on top of
# SceNet.
if [[ $FORCE -eq 1 || ! -f "$DEPS_PS4/lib/libcurl.a" ]] || \
   ! "$DEPS_PS4/bin/curl-config" --features 2>/dev/null | grep -q SSL; then
  log "building libcurl $CURL_VERSION with OpenSSL for PS4 -> $DEPS_PS4"
  work=/tmp/curl-ps4-build
  rm -rf "$work"
  mkdir -p "$work"
  curl -L --fail -o "$work/curl.tar.xz" \
    "https://mirrors.kodi.tv/build-deps/sources/curl-${CURL_VERSION}.tar.xz" \
    || die "cannot download curl"
  tar xf "$work/curl.tar.xz" -C "$work"
  cmake -S "$work/curl-${CURL_VERSION}" -B "$work/build" \
    -DCMAKE_TOOLCHAIN_FILE="$REPO_ROOT/cmake/ps4sdk-direct.cmake" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$DEPS_PS4" \
    -DBUILD_CURL_EXE=OFF \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_STATIC_LIBS=ON \
    -DBUILD_TESTING=OFF \
    -DENABLE_MANUAL=OFF \
    -DENABLE_CURLDEBUG=OFF \
    -DCURL_USE_OPENSSL=ON \
    -DOPENSSL_ROOT_DIR="$DEPS_PS4" \
    -DOPENSSL_INCLUDE_DIR="$DEPS_PS4/include" \
    -DOPENSSL_SSL_LIBRARY="$DEPS_PS4/lib/libssl.a" \
    -DOPENSSL_CRYPTO_LIBRARY="$DEPS_PS4/lib/libcrypto.a" \
    -DENABLE_IPV6=OFF \
    -DENABLE_THREADED_RESOLVER=OFF \
    -DHAVE_EVENTFD=0 \
    -DHAVE_SYS_EVENTFD_H=0 