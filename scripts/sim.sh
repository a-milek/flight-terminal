#!/usr/bin/env bash
# Run the terminal on native_sim, in this terminal, inside the same Docker
# image as build.sh (the simulator is a 32-bit Linux program). The simulated
# external flash is a file, so each file is a separate database, and a new
# one starts empty, like a fresh DK.
#
#   ./scripts/sim.sh demo                ../dbs/flights/demo.bin
#   ./scripts/sim.sh                     the database named "default"
#   ./scripts/sim.sh path/x.bin          any file
#   ./scripts/sim.sh demo --erase        empty that database first
#   ./scripts/sim.sh --ram               a throwaway database, kept in RAM only
#   ./scripts/sim.sh --list              the databases in ../dbs/flights
#   ./scripts/sim.sh --build             rebuild the simulator
#   ./scripts/sim.sh demo -- -stop_at=10 pass options to the simulator
#
# The simulator is built on first use, in build/sim. Quit with Q (sign off)
# or Ctrl+C.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WS=$(dirname "$REPO")
NAME=$(basename "$REPO")
DBS=$WS/dbs/flights
SDK_VER=1.0.1
# The image the simulator is built with, as in build.sh.
IMAGE=ghcr.io/zephyrproject-rtos/ci-base@sha256:68e800e4f577612e861bc9321d0d358bd9ef6d0ec6f9308f6332df5955865524
# Zephyr needs a newer pyelftools than the image has; it is installed once into
# the workspace, as in build.sh.
ELFTOOLS_VER=0.33

usage() {
	sed -n '2,/^set -e/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
	exit 1
}

DB=default
BUILD=false
FLASH_ARGS=()
while [ $# -gt 0 ]; do
	arg=$1
	shift
	case "$arg" in
	--) break ;;
	--erase) FLASH_ARGS+=(-flash_erase) ;;
	--ram) DB= FLASH_ARGS+=(-flash_in_ram) ;;
	--build) BUILD=true ;;
	--list)
		NAMES=$(ls "$DBS" 2>/dev/null | sed -n 's/\.bin$//p' | tr '\n' ' ' || true)
		echo "${NAMES:-(none)}"
		exit 0 ;;
	-h | --help) usage ;;
	-*) echo "sim.sh: unknown option $arg" >&2; exit 1 ;;
	*) DB=$arg ;;
	esac
done

command -v docker >/dev/null || { echo "sim.sh: Docker is required" >&2; exit 1; }

BUILD_DIR=build/sim
EXE=$BUILD_DIR/zephyr/zephyr.exe

if $BUILD || [ ! -f "$WS/$EXE" ]; then
	echo "Building the simulator in $WS/$BUILD_DIR..."
	docker run --rm --network host -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$WS":/ws -w /ws \
		"$IMAGE" bash -euo pipefail -c "[ -d /ws/.pydeps/pyelftools-$ELFTOOLS_VER.dist-info ] ||
		pip install -q --disable-pip-version-check --upgrade --target /ws/.pydeps pyelftools==$ELFTOOLS_VER
		PYTHONPATH=/ws/.pydeps ZEPHYR_SDK_INSTALL_DIR=/ws/.zephyr-sdk/zephyr-sdk-$SDK_VER \
		west build -p always -b native_sim -d $BUILD_DIR $NAME/app" |
		grep -E 'warning:|error:|FAILED|Linking C executable' || true
	[ -f "$WS/$EXE" ] || { echo "sim.sh: the build failed" >&2; exit 1; }
fi

# A plain name lives in ../dbs/flights; anything with a slash or .bin is a path.
# The file's directory is mounted at /db, so it can be anywhere on the host.
MOUNTS=(-v "$WS":/ws)
if [ -n "$DB" ]; then
	case "$DB" in
	*/* | *.bin) FILE=$(realpath -m "$DB") ;;
	*) FILE=$DBS/$DB.bin ;;
	esac
	mkdir -p "$(dirname "$FILE")"
	MOUNTS+=(-v "$(dirname "$FILE")":/db)
	FLASH_ARGS+=("-flash=/db/$(basename "$FILE")")
	echo "Database: $FILE"
fi

# The simulator reads the UART from stdin but leaves the terminal in line
# mode; switch it to one key at a time without echo, as picocom does.
#
# With 32-bit libraries on the host (Debian: dpkg --add-architecture i386,
# then apt install libc6:i386) it runs directly; otherwise in Docker.
if [ -e /lib/ld-linux.so.2 ]; then
	[ -n "$DB" ] && FLASH_ARGS=("${FLASH_ARGS[@]/#-flash=\/db\//-flash=$(dirname "$FILE")/}")
	saved=$(stty -g)
	trap 'stty "$saved"' EXIT
	stty -icanon -echo -icrnl min 1
	"$WS/$EXE" "${FLASH_ARGS[@]}" "$@"
	exit
fi
exec docker run --rm -it -u "$(id -u):$(id -g)" "${MOUNTS[@]}" -w /ws "$IMAGE" \
	sh -c 'stty -icanon -echo -icrnl min 1; exec "$@"' sh "$EXE" "${FLASH_ARGS[@]}" "$@"
