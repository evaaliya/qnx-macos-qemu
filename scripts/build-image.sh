#!/usr/bin/env bash
# Build a QNX SDP 8.0 aarch64le QEMU image inside the qnx-build container.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$ROOT/scripts/lib.sh"

TARGET_DIR="${TARGET_DIR:-$QNX_TARGET_DIR}"
QNX_TARGET_DIR="$TARGET_DIR"

"$ROOT/scripts/check-prereqs.sh"
"$ROOT/scripts/ensure-ssh-key.sh"
qnx_require_container

if qnx_qemu_running; then
  qnx_die "QEMU is running and has the image open. Run ./scripts/down.sh, then build again."
fi

mkdir -p "$TARGET_DIR"
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"
QNX_TARGET_DIR="$TARGET_DIR"

rel="$(qnx_home_rel "$TARGET_DIR")" || qnx_die "TARGET_DIR must be inside $HOME so the container can see it. Got: $TARGET_DIR"
qnx_reject_odd_path "$rel"

# The public key that mkqnximage bakes into the guest. It must be the pair of
# QNX_SSH_KEY, the key the other scripts log in with.
pub_rel="$(qnx_home_rel "${QNX_SSH_KEY}.pub")" || qnx_die "QNX_SSH_KEY must be inside $HOME so the container can see ${QNX_SSH_KEY}.pub. Got: $QNX_SSH_KEY"
qnx_reject_odd_path "$pub_rel"

# Optional security policy settings for mkqnximage (opt_secpol, opt_policy).
# QNX_SECPOL empty or "no": the mkqnximage command is the same as without it.
# QNX_POLICY: a text policy file inside $HOME, passed as --policy.
secpol="${QNX_SECPOL:-}"
case "$secpol" in
  ""|no) secpol="" ;;
  develop|open|secure) ;;
  *) qnx_die "QNX_SECPOL must be empty, no, develop, open or secure. Got: $secpol" ;;
esac
policy_rel=""
if [[ -n "${QNX_POLICY:-}" ]]; then
  [[ -f "$QNX_POLICY" ]] || qnx_die "QNX_POLICY is not a file: $QNX_POLICY"
  policy_abs="$(cd "$(dirname "$QNX_POLICY")" && pwd)/$(basename "$QNX_POLICY")"
  policy_rel="$(qnx_home_rel "$policy_abs")" || qnx_die "QNX_POLICY must be inside $HOME so the container can see it. Got: $policy_abs"
  qnx_reject_odd_path "$policy_rel"
fi

mkdir -p "$TARGET_DIR/local/snippets"
cp -f "$ROOT/qemu-aarch64le/local/snippets/"*.custom "$TARGET_DIR/local/snippets/"
cp -f "$ROOT/qemu-aarch64le/run.sh" "$TARGET_DIR/run.sh"
chmod +x "$TARGET_DIR/run.sh"

qnx_info "Building in container $QNX_BUILD_CONTAINER at \$HOME/$rel"
qnx_info "Host directory: $TARGET_DIR"

# Do not cd to the Mac path (/Users/...). The container mount is $HOME -> /home/$USER.
docker exec -i "$QNX_BUILD_CONTAINER" bash -s -- "$rel" "$QNX_ARCH" "$QNX_HOSTNAME" "$secpol" "$policy_rel" "$pub_rel" <<'EOS'
set -eo pipefail
rel="$1"
arch="$2"
hostname="$3"
secpol="$4"
policy_rel="$5"
pub_rel="$6"
extra=()
# mkqnximage sets LC_COLLATE=C because it joins option files in glob order,
# but the qnx800 image sets LC_ALL=en_US.UTF-8, which overrides it. Run it
# under LC_ALL=C so the files join in the order mkqnximage expects. With
# --secpol the wrong order mounts /data before the disk driver starts.
# See docs/PITFALLS.md, pitfall 12.
locale_env=(env LC_ALL=C)
if [[ -n "$secpol" ]]; then
  extra+=("--secpol=$secpol")
fi
if [[ -n "$policy_rel" ]]; then
  extra+=("--policy=$HOME/$policy_rel")
fi
source /usr/local/qnx/env/bin/activate
source "$HOME/qnx800/qnxsdp-env.sh"
cd "$HOME/$rel"
echo "Container build directory: $(pwd)"
pubkey="$HOME/$pub_rel"
if [[ ! -f "$pubkey" ]]; then
  echo "error: $pubkey is not visible in the container. Create it on the Mac before building." >&2
  exit 1
fi
echo "Using SSH public key $pubkey"
echo "${locale_env[*]:+${locale_env[*]} }mkqnximage --type=qemu --arch=$arch --hostname=$hostname --clean --build --noprompt --ssh-ident=$pubkey${extra[*]:+ ${extra[*]}}"
"${locale_env[@]}" mkqnximage \
  --type=qemu \
  --arch="$arch" \
  --hostname="$hostname" \
  --clean \
  --build \
  --noprompt \
  --ssh-ident="$pubkey" \
  "${extra[@]}"
ls -la output/ifs.bin output/disk-qemu.vmdk output/disk-qemu
EOS

echo
echo "Build finished."
echo "Start the guest from the Mac (not from Docker):"
echo "  ./scripts/up.sh"
echo "or:"
echo "  cd $TARGET_DIR && ./run.sh"
echo "Then:"
echo "  ssh -p $QNX_SSH_PORT -i $QNX_SSH_KEY $QNX_SSH_USER@localhost"
