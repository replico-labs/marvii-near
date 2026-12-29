#!/usr/bin/env bash
# Reproducible build of one of our NEAR contracts, as `cargo near build
# reproducible-wasm` does it: a clean export of one git commit, built in the
# Docker image pinned (by digest) in the crate's Cargo.toml, with the NEP-330
# build info that cargo-near embeds in the contract's metadata. Anyone with
# Docker gets the same bytes from the same commit, and can check the code hash
# on-chain (`devtool wallet-code`, `near view <account> contract_source_metadata`).
#
#   near/scripts/repro-build.sh near/wallet [commit]      (default: HEAD)
#
# REPRO_VARIANT=<name> builds `[...reproducible_build.variant.<name>]`
# (near/intents' wallet: webauthn-p256 is the passkey wallet).
#
# Prefer `cargo near build reproducible-wasm` itself where the container has
# network access. This script exists because ours has network only through
# a proxy: set REPRO_PROXY=1 to pass HTTPS_PROXY and its CA bundle into the
# container (REPRO_CA, default /root/.ccr/ca-bundle.crt). That changes how
# crates are fetched, not what is built.
#
# The source snapshot named in the metadata is REPRO_REPO (default
# https://github.com/replico-labs/marvii-near) at the commit: build from the
# commit that is in that repository, or the metadata will point at nothing.
set -euo pipefail
crate="${1:?crate path, e.g. near/wallet}"
rev="$(git rev-parse "${2:-HEAD}")"
repo="${REPRO_REPO:-https://github.com/replico-labs/marvii-near}"
root="$(git rev-parse --show-toplevel)"
# REPRO_SETTINGS=<Cargo.toml> takes the build settings from another manifest
# (for a crate whose upstream publishes none: say which, wherever you record
# the hash).
toml="${REPRO_SETTINGS:-$root/$crate/Cargo.toml}"
# The image, its digest, the build command and the variables passed in, all
# from the crate's [package.metadata.near.reproducible_build].
meta() { python3 -I -c 'import sys,tomllib,json,shlex
m=tomllib.load(open(sys.argv[1],"rb"))["package"]["metadata"]["near"]["reproducible_build"]
if sys.argv[3]: m=m["variant"][sys.argv[3]]
k=sys.argv[2]
v=m.get(k,[] if k!="image" and k!="image_digest" else "")
print(shlex.join(v) if k=="container_build_command" else (" ".join(v) if isinstance(v,list) else v))' "$toml" "$1" "${REPRO_VARIANT:-}"; }
image="$(meta image)"
digest="$(meta image_digest)"
command="$(meta container_build_command)"
passed="$(meta passed_env)"
[ -n "$image" ] && [ -n "$digest" ] && [ -n "$command" ] || { echo "no reproducible_build image or command in $toml" >&2; exit 1; }
[ -f "$root/$crate/Cargo.lock" ] || [ -f "$root/Cargo.lock" ] || { echo "$crate/Cargo.lock (or the workspace's) must be committed (--locked)" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git -C "$root" archive "$rev" | tar -x -C "$work"
git -C "$root" diff --quiet "$rev" -- "$crate" || echo "note: $crate has uncommitted changes; they are NOT in this build" >&2

env_args=(
  --env "NEP330_BUILD_INFO_BUILD_ENVIRONMENT=$image@$digest"
  --env "NEP330_BUILD_INFO_SOURCE_CODE_SNAPSHOT=git+$repo?rev=$rev"
  --env "NEP330_BUILD_INFO_CONTRACT_PATH=$crate"
  --env "NEP330_LINK=$repo/tree/$rev"
)
for v in $passed; do
  [ -n "${!v:-}" ] && env_args+=(--env "$v=${!v}")
done
net_args=()
if [ "${REPRO_PROXY:-}" = 1 ]; then
  ca="${REPRO_CA:-/root/.ccr/ca-bundle.crt}"
  net_args=(--network host --volume "$ca:/etc/repro-ca.crt:ro"
    --env "HTTPS_PROXY=$HTTPS_PROXY" --env "https_proxy=$HTTPS_PROXY"
    --env CARGO_HTTP_CAINFO=/etc/repro-ca.crt --env SSL_CERT_FILE=/etc/repro-ca.crt
    --env GIT_SSL_CAINFO=/etc/repro-ca.crt)
fi
docker run -u 0:0 --rm --volume "$work:/home/near/code" --workdir "/home/near/code/$crate" \
  "${env_args[@]}" "${net_args[@]}" "$image@$digest" \
  /bin/bash -c "$command" >&2

wasm="$(find "$work" -path '*/target/near/*' -name '*.wasm' | head -1)"
[ -n "$wasm" ] || { echo "no wasm was built" >&2; exit 1; }
out="$root/$crate/target/repro"
mkdir -p "$out"
cp "$wasm" "$out/"
sha="$(sha256sum "$wasm" | cut -d' ' -f1)"
b58="$(python3 -I -c 'import sys
a="123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";n=int(sys.argv[1],16);s=""
while n: n,r=divmod(n,58); s=a[r]+s
print(s)' "$sha")"
echo "$crate @ $rev"
echo "  wasm   $out/$(basename "$wasm")"
echo "  sha256 $sha"
echo "  base58 $b58"
