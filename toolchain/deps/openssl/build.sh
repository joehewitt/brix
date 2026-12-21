set -euo pipefail

INSTALLED=/usr/local
STAGED="$PWD/staged"
TOOLS="$PWD/tools"

cd "$SOURCES/openssl"
if [ -n "${TARGET_SYSROOT:-}" ]; then
    mkdir -p "$TOOLS"
    printf '#!/bin/sh\nexec clang -target %s --sysroot=%s --gcc-install-dir=%s "$@"\n' \
        "'$TARGET_TRIPLE'" "'$TARGET_SYSROOT'" "'$TARGET_GCC_INSTALL_DIR'" > "$TOOLS/$TARGET_TRIPLE-cc"
    chmod +x "$TOOLS/$TARGET_TRIPLE-cc"
    export PATH="$TOOLS:$PATH" CC="$TARGET_TRIPLE-cc" AR="$TARGET_ARCHIVER" RANLIB="${TARGET_ARCHIVER%/*}/llvm-ranlib"
    ./Configure linux-aarch64 no-module no-shared no-tests --prefix="$INSTALLED" --libdir=lib --openssldir=/etc/ssl
    make -j"$JOBS" build_libs
    make install_dev DESTDIR="$STAGED"
elif [ -n "${SDKROOT:-}" ] && [ -n "${TARGET_TRIPLE:-}" ]; then
    mkdir -p "$TOOLS"
    cat > "$TOOLS/$TARGET_TRIPLE-cc" <<EOF
#!/bin/sh
n=\$#
while [ "\$n" -gt 0 ]; do
    arg=\$1
    shift
    n=\$((n - 1))
    case "\$arg" in
        -mios-version-min=*|-miphoneos-version-min=*|-miphonesimulator-version-min=*) ;;
        *) set -- "\$@" "\$arg" ;;
    esac
done
exec clang -target '$TARGET_TRIPLE' -isysroot '$SDKROOT' "\$@"
EOF
    chmod +x "$TOOLS/$TARGET_TRIPLE-cc"
    export PATH="$TOOLS:$PATH" CC="$TARGET_TRIPLE-cc"
    case "$TARGET_TRIPLE" in
        *-ios*-simulator)
            target=iossimulator-arm64-xcrun
            ;;
        *-ios*)
            target=ios64-xcrun
            ;;
        *)
            target=darwin64-arm64-cc
            ;;
    esac
    ./Configure "$target" CC="$TARGET_TRIPLE-cc" no-module no-shared no-tests --prefix="$INSTALLED" --libdir=lib --openssldir=/etc/ssl
    make -j"$JOBS" build_libs
    make install_dev DESTDIR="$STAGED"
else
    ./Configure darwin64-arm64-cc no-module no-shared no-tests --prefix="$INSTALLED" --libdir=lib --openssldir=/etc/ssl
    make -j"$JOBS"
    make install_sw DESTDIR="$STAGED"
fi
cp -R "$STAGED$INSTALLED/." "$PREFIX"
cp LICENSE.txt "$PREFIX/LICENSE.txt"
