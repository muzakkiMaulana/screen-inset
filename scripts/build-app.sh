#!/bin/sh
set -eu

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
bundle_dir=${1:-"$project_dir/dist/ScreenInset.app"}
case "$bundle_dir" in
    /*.app) ;;
    *) printf '%s\n' 'Berikan path absolut berakhiran .app.' >&2; exit 2 ;;
esac

cd "$project_dir"
: "${CARGO:=cargo}"
: "${CARGO_TARGET_DIR:=$project_dir/target}"
export CARGO_TARGET_DIR
"$CARGO" build --release --locked
mkdir -p "$bundle_dir/Contents/MacOS"
install -m 755 "$CARGO_TARGET_DIR/release/screen-inset" "$bundle_dir/Contents/MacOS/screen-inset"
install -m 644 native/Info.plist "$bundle_dir/Contents/Info.plist"

identity=${SCREEN_INSET_SIGN_IDENTITY:--}
if [ "$identity" = "-" ]; then
    codesign --force --sign - "$bundle_dir"
else
    codesign --force --options runtime --timestamp --sign "$identity" "$bundle_dir"
fi
codesign --verify --strict "$bundle_dir"
printf '%s\n' "$bundle_dir"
