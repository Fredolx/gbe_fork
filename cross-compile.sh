#!/usr/bin/env bash

set -euo pipefail

IMAGE="gbe-cross"
PREMAKE="third-party/common/linux/premake/premake5"
OUT_DIR="build/win/vs2026/release"

function help_page () {
  echo "./$(basename "$0") [switches]"
  echo "switches:"
  echo "  --deps: rebuild third-party dependencies from scratch"
  echo "  --j <n>: parallel build jobs (default: all cores)"
  echo "  --help: show this page"
}

function die () {
  echo "error: $*" 1>&2
  exit 1
}

# ---------------------------------------------------------------- container side
function build_in_container () {
  local msvc="/opt/msvc" base_path="$PATH"

  export HOME="/tmp/home"
  export XDG_RUNTIME_DIR="/tmp/xdg"
  export WINEDEBUG="${WINEDEBUG:--all}"
  mkdir -p "$HOME"
  mkdir -p -m 700 "$XDG_RUNTIME_DIR"

  echo "== preparing wine"
  wineboot --init
  wineserver --wait

  # third-party dependencies, a stamp is written only after a complete build
  local bits arch stamp
  for bits in 32 64; do
    [[ $bits = 32 ]] && arch="x86" || arch="x64"
    stamp="build/deps/win/vs2026/.cross-$arch.done"
    if [[ -f "$stamp" ]]; then
      echo "== dependencies ($arch) already built, use --deps to rebuild"
      continue
    fi
    echo "== building dependencies ($arch)"
    PATH="$msvc/bin/$arch:$base_path" "./$PREMAKE" --file=premake5-deps.lua \
      "--$bits-build" --all-ext --all-build \
      --custom-cmake=cmake "--cmake-toolchain=$msvc/cmake/toolchain-$arch.cmake" \
      --custom-extractor=7z "--j=$JOBS" --os=windows vs2026
    touch "$stamp"
  done

  echo "== generating project files"
  "./$PREMAKE" --file=premake5.lua --genproto --os=windows vs2026

  local platform
  for arch in x86 x64; do
    [[ $arch = x86 ]] && platform="Win32" || platform="x64"
    echo "== building release ($arch)"
    ( cd build/project/vs2026/win \
      && PATH="$msvc/bin/$arch:$base_path" "$msvc/bin/$arch/msbuild" /nologo /v:n \
        "/p:CL_MPCount=$JOBS" "/p:Configuration=release,Platform=$platform" gbe.slnx )
  done
}

if [[ "${1:-}" = "--in-container" ]]; then
  build_in_container
  exit 0
fi

# --------------------------------------------------------------------- host side
CLEAN_DEPS=0
JOBS="$(nproc)"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deps) CLEAN_DEPS=1 ;;
    --j)
      [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || die "--j needs a positive number"
      JOBS="$2"
      shift ;;
    --help) help_page; exit 0 ;;
    *) die "invalid arg $1" ;;
  esac
  shift
done

# premake5-deps.lua rejects any job count containing a 0 (10, 20, ...)
while [[ "$JOBS" = *0* ]]; do JOBS=$(( JOBS - 1 )); done

cd "$(dirname "$(readlink -f "$0")")"

command -v podman >/dev/null || die "podman is not installed"
[[ -f "$PREMAKE" && -f third-party/deps/common/zlib/zlib.tar.gz \
  && -f third-party/deps/ingame_overlay/deps/mini_detour/CMakeLists.txt ]] \
  || die "submodules are missing, run: git submodule update --init --recursive --force"
chmod +x "$PREMAKE"

if [[ $CLEAN_DEPS = 1 ]]; then
  rm -rf build/deps/win/vs2026
fi

echo "== building image $IMAGE"
# piped through stdin so the whole repo isn't sent as build context
podman build -t "$IMAGE" - < Dockerfile

# keep-id: output files are owned by the current user
# :Z relabels the repo so the container can access it on SELinux distros
podman run --rm --init --userns=keep-id \
  -e JOBS="$JOBS" -v "$PWD:/src:Z" -w /src \
  "$IMAGE" bash ./cross-compile.sh --in-container

echo "== done, output files:"
find "$OUT_DIR" -type f \( -name '*.dll' -o -name '*.exe' \) | sort
for f in regular/x86/steam_api.dll regular/x64/steam_api64.dll \
         experimental/x86/steam_api.dll experimental/x64/steam_api64.dll; do
  [[ -f "$OUT_DIR/$f" ]] || die "expected output is missing: $OUT_DIR/$f"
done
