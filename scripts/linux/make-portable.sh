#!/usr/bin/env bash
# Builds a portable iPhone Mirror folder and tarball that carries its own Qt,
# FFmpeg and libplacebo, so it runs on distributions with other versions.
#
# Libraries that are tied to the host system stay out of the bundle: the C
# library, the C++ runtime, GPU drivers and their loaders, X11/Wayland,
# fonts, D-Bus, udev, PipeWire, ALSA and libusb.
#
# Usage: scripts/linux/make-portable.sh [output-dir]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${1:-$ROOT/build/portable}"
BUILD="$OUT/build"
NAME="iphonemirror-linux-$(uname -m)"
DIR="$OUT/$NAME"

command -v patchelf >/dev/null || { echo "patchelf is required" >&2; exit 1; }
QMAKE="$(command -v qmake6 || command -v qmake)"
QT_LIBS="$("$QMAKE" -query QT_INSTALL_LIBS)"
QT_PLUGINS="$("$QMAKE" -query QT_INSTALL_PLUGINS)"
QT_QML="$("$QMAKE" -query QT_INSTALL_QML)"

cmake -S "$ROOT" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr -DIPHONEMIRROR_BUILD_TESTS=OFF
cmake --build "$BUILD"
rm -rf "$DIR" "$OUT/stage"
DESTDIR="$OUT/stage" cmake --install "$BUILD"
mkdir -p "$DIR"
cp -r "$OUT/stage/usr/." "$DIR/"
rm -rf "$OUT/stage"

# Qt plugins and QML modules the app loads at run time.
mkdir -p "$DIR/plugins" "$DIR/qml"
for p in platforms xcbglintegrations imageformats platforminputcontexts iconengines \
         wayland-shell-integration wayland-graphics-integration-client wayland-decoration-client; do
    [ -d "$QT_PLUGINS/$p" ] && cp -r "$QT_PLUGINS/$p" "$DIR/plugins/"
done
rm -f "$DIR"/plugins/platforms/lib{qvnc,qlinuxfb,qeglfs,qminimalegl,qvkkhrdisplay}.so
cp -r "$QT_QML/QtQml" "$QT_QML/QtQuick" "$DIR/qml/"
cp "$QT_QML"/*.qmltypes "$DIR/qml/" 2>/dev/null || true
# Test-only and designer QML modules are not needed.
rm -rf "$DIR"/qml/QtQuick/{Controls/designer,LocalStorage,Particles,Scene2D,Scene3D,VirtualKeyboard,Pdf,Timeline,Dialogs} \
       "$DIR"/qml/QtQuick/Controls/{Imagine,Material,Universal,iOS,macOS,Windows}
find "$DIR/qml" -name '*designer*' -prune -exec rm -rf {} +

cat > "$DIR/bin/qt.conf" <<'EOF'
[Paths]
Prefix = ..
Plugins = plugins
QmlImports = qml
Qml2Imports = qml
EOF

# Libraries that must come from the host.
skip='^(ld-linux|libc|libm|libdl|libpthread|librt|libutil|libresolv|libnsl|libanl|libstdc\+\+|libgcc_s|libGL|libGLX|libEGL|libGLdispatch|libOpenGL|libgbm|libdrm|libvulkan|libva|libvdpau|libOpenCL|libnvidia|libX|libxcb\.|libxcb-(dri|glx|present|sync|xfixes|randr|shm|render|shape)|libxkbcommon|libwayland|libfontconfig|libfreetype|libharfbuzz|libexpat|libz\.|libdbus|libsystemd|libudev|libpipewire|libasound|libpulse|libusb|libuuid|libblkid|libmount|libselinux|libcap|libgpg-error|libgcrypt|libglib|libgobject|libgio|libgmodule|libgthread|libffi|libpcre)'

copy_deps() {
    local f="$1" dep path base
    ldd "$f" 2>/dev/null | awk '/=> \//{print $3}' | while read -r path; do
        base="$(basename "$path")"
        [[ "$base" =~ $skip ]] && continue
        [ -e "$DIR/lib/$base" ] && continue
        cp -L "$path" "$DIR/lib/$base"
        copy_deps "$DIR/lib/$base"
    done
}

mkdir -p "$DIR/lib"
for f in "$DIR/bin/iphonemirror" "$DIR"/lib/*.so* $(find "$DIR/plugins" "$DIR/qml" -name '*.so'); do
    copy_deps "$f"
done
# Second pass for libraries copied in the first one.
for f in "$DIR"/lib/*.so*; do copy_deps "$f"; done

# Point every binary at the bundled lib folder.
patchelf --set-rpath '$ORIGIN/../lib' "$DIR/bin/iphonemirror"
for f in "$DIR"/lib/*.so*; do patchelf --set-rpath '$ORIGIN' "$f"; done
while IFS= read -r f; do
    rel="$(realpath --relative-to="$(dirname "$f")" "$DIR/lib")"
    patchelf --set-rpath "\$ORIGIN/$rel" "$f"
done < <(find "$DIR/plugins" "$DIR/qml" -name '*.so')
strip --strip-unneeded "$DIR"/lib/*.so* 2>/dev/null || true

mkdir -p "$DIR/share/iphonemirror/udev"
cp "$ROOT/tools/linux/70-iphonemirror.rules" "$DIR/share/iphonemirror/udev/"
cp "$ROOT/docs/LINUX_APP.md" "$DIR/"
cat > "$DIR/iphonemirror" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/bin/iphonemirror" "$@"
EOF
chmod +x "$DIR/iphonemirror"
cat > "$DIR/README.txt" <<'EOF'
iPhone Mirror for Linux (portable build)

This folder carries its own Qt, FFmpeg and libplacebo. The host still needs:
a Vulkan driver (Mesa or the vendor driver) and the Vulkan loader, X11 or
Wayland, fontconfig, PipeWire, libudev, libusb-1.0 and usbmuxd.

Start:
  ./iphonemirror

For a USB device, install the udev rule once:
  sudo install -m 0644 share/iphonemirror/udev/70-iphonemirror.rules /etc/udev/rules.d/
  sudo udevadm control --reload-rules

Wired capture needs a usbmuxd newer than 1.1.1 (git master). Touch control
and Wi-Fi mirroring need the setup in LINUX_APP.md.
Log: ~/.local/state/iPhoneMirror/core.log
EOF

tar -C "$OUT" -czf "$OUT/$NAME.tar.gz" "$NAME"
echo "$OUT/$NAME.tar.gz"
