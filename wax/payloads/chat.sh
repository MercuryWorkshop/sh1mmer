#!/bin/bash

set -u

fail() {
	echo "$*" >&2
	exit 1
}

[[ $# -eq 0 ]] || fail "Usage: bash chat.sh"

runtime=llamafile-0.10.6-thin
runtime_sha=756bf97febae557084e8ced9bde7a1cb0c7f6ce778530d582afa219406237a50

model=LFM2.5-2.6B-Q4_K_M.gguf
model_bytes=1674455040

app_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
cdir=${CHAT_cdir:-}
if [[ -z $cdir ]]; then
	cache=/mnt/sh1mmer/mounted_payloads/chat-cache
	if [[ -d $app_dir/chat-cache ]]; then
		cdir="$app_dir/chat-cache"
	elif [[ -d $cache ]]; then
		cdir=$cache
	else
		fail
	fi
fi

umask 077
cdir=$(cd -- "$cdir" && pwd -P) || fail "can't open cache at $cdir."
case "$(df -PT -- "$cdir" | awk 'NR == 2 { print $2 }')" in
	tmpfs|ramfs|"") fail "chat needs storage at $cdir." ;;
esac

check_hash() {
	local actual
	actual=$(sha256sum < "$1") && [[ ${actual%% *} == "$2" ]]
}

model_path="$cdir/$model"

[[ -f $model_path ]] && [[ $(stat -c %s -- "$model_path") == "$model_bytes" ]] &&
	[[ $(head -c 4 -- "$model_path") == GGUF ]] ||
	fail "invalid LFM2.5-2.6B weights in $cdir"

available_kib=$(awk '/^MemAvailable:/ { print $2; exit }' /proc/meminfo)
if [[ -n $available_kib ]] && (( available_kib < 2100 * 1024 )); then
	echo "the model needs about 2100mb free. only $((available_kib / 1024))mb is available."
	read -rp "continue anyway? [y/N]: " confirm || exit 0
	[[ $confirm == [yY] ]] || exit 0
fi

xzpath="$cdir/$runtime.xz"
[[ -f $xzpath ]] || xzpath="$app_dir/$runtime.xz"
runtime="$cdir/$runtime"
runtime_dir=""
if [[ -f $xzpath ]]; then
	if command -v xz >/dev/null; then
		decompress=(xz -dc)
	elif command -v busybox >/dev/null; then
		decompress=(busybox xz -dc)
	else
		fail "xz decompression is required to unpack $xzpath."
	fi
	runtime_dir=$(mktemp -d "${TMPDIR:-/tmp}/local-chat.XXXXXXXX") || fail "can't create a temp runtime dir."
	runtime="$runtime_dir/$runtime"
	trap 'rm -f -- "$runtime"; rmdir -- "$runtime_dir"' EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	"${decompress[@]}" < "$xzpath" > "$runtime"
	chmod u+x -- "$runtime"
fi

[[ -x $runtime ]] && check_hash "$runtime" "$runtime_sha" ||
	fail "invalid llamafile runtime. check $xzpath and $cdir/$runtime."

echo "Type /exit to leave."
set -- --chat --simple-io --nologo --gpu disable --jinja -m "$model_path" \
	-c 2048 -b 128 -ub 128 -n 768 --cache-ram 0 --ctx-checkpoints 0 \
	--temp 0.1 --top-k 50 --repeat-penalty 1.1
if [[ -z $runtime_dir ]]; then
	exec "$runtime" "$@"
fi
"$runtime" "$@"
