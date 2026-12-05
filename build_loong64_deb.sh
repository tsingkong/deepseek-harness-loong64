#!/usr/bin/env bash
# Package an already built LoongArch64 CLI and its installed production dependencies.
set -Eeuo pipefail

if [[ "${1:-}" == --help ]]; then
  printf '%s\n' \
    'Usage: ./build_deb.sh (after pnpm run build; no dependency downloads)' \
    'Environment: DSH_NODE_BIN, DSH_NODE_LICENSE, DSH_DEB_OUTPUT_DIR, DEB_REVISION.'
  exit 0
fi
[[ $# == 0 ]] || { printf 'build_deb.sh: unexpected arguments; use --help\n' >&2; exit 1; }

fail() {
  printf 'build_deb.sh: %s\n' "$*" >&2
  exit 1
}

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$repo_root"
packaging_dir="$repo_root/DEBIAN"
packaging_scripts="$packaging_dir/scripts"

for command_name in dpkg dpkg-deb dpkg-shlibdeps install cp du awk mktemp realpath ldd readelf; do
  command -v "$command_name" >/dev/null 2>&1 || fail "required command not found: $command_name"
done

[[ -f apps/cli/lib/bin.js ]] || fail 'missing apps/cli/lib/bin.js; run pnpm run build first'
[[ -f THIRD_PARTY_NOTICES.md ]] || fail 'missing THIRD_PARTY_NOTICES.md; run pnpm run gen-third-party-notices first'

architecture="$(dpkg --print-architecture)"
[[ "$architecture" == loong64 ]] || fail "expected a loong64 build host, got $architecture"

node_bin="${DSH_NODE_BIN:-$(command -v node || true)}"
[[ -n "$node_bin" && -x "$node_bin" ]] || fail 'Node.js executable not found; set DSH_NODE_BIN'
node_bin="$(realpath -- "$node_bin")"
node_arch="$("$node_bin" -p 'process.arch')"
[[ "$node_arch" == loong64 ]] || fail "expected a loong64 Node.js runtime, got $node_arch from $node_bin"
node_version="$("$node_bin" --version)"
package_manager_version="$("$node_bin" -p 'JSON.parse(require("node:fs").readFileSync("package.json", "utf8")).packageManager.slice(5).split("+")[0]')"

cli_version="$("$node_bin" -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync("apps/cli/package.json", "utf8")).version)')"
deb_revision="${DEB_REVISION:-1}"
[[ "$deb_revision" =~ ^[0-9]+$ ]] || fail 'DEB_REVISION must contain decimal digits only'
deb_version="${cli_version/-/\~}-${deb_revision}"
dpkg --validate-version "$deb_version" || fail "invalid Debian version derived from $cli_version"

stage_parent="${TMPDIR:-/tmp}"
[[ "$stage_parent" == /* && -d "$stage_parent" && -w "$stage_parent" ]] \
  || fail "TMPDIR must be an existing writable absolute directory: $stage_parent"
stage_parent="$(cd -- "$stage_parent" && pwd -P)"
stage_root="$(mktemp -d "${stage_parent%/}/deepseek-harness-deb.XXXXXXXX")"
temp_deb=''
output_dir=''

cleanup() {
  local status=$?
  trap - ERR
  if [[ "$status" != 0 && "${DSH_DEB_KEEP_STAGE:-0}" == 1 ]]; then
    printf 'build_deb.sh: kept diagnostic staging directory: %s\n' "$stage_root" >&2
  elif [[ -n "$stage_root" ]]; then
    case "$stage_root" in
      "${stage_parent%/}"/deepseek-harness-deb.*) rm -rf -- "$stage_root" ;;
      *) printf 'build_deb.sh: refusing to remove unexpected staging path: %s\n' "$stage_root" >&2 ;;
    esac
  fi
  if [[ -n "$temp_deb" && -n "$output_dir" ]]; then
    case "$temp_deb" in
      "$output_dir"/.deepseek-harness-*.tmp.*) rm -f -- "$temp_deb" ;;
      *) printf 'build_deb.sh: refusing to remove unexpected temporary package: %s\n' "$temp_deb" >&2 ;;
    esac
  fi
  return "$status"
}
trap cleanup EXIT
trap 'printf "build_deb.sh: command failed (exit %s): %s\n" "$?" "$BASH_COMMAND" >&2' ERR

package_root="$stage_root/package"
app_parent="$package_root/opt/deepseek-harness"
app_dir="$app_parent/app"
runtime_dir="$package_root/opt/deepseek-harness/node/bin"
runtime_lib="$package_root/opt/deepseek-harness/node/lib"
docs_dir="$package_root/usr/share/doc/deepseek-harness"

printf 'Staging installed CLI dependencies (offline)...\n'
mkdir -p "$app_dir" "$runtime_dir" "$runtime_lib" "$app_parent/bin" "$package_root/usr/bin" "$docs_dir" "$package_root/DEBIAN"
"$node_bin" "$packaging_scripts/stage-dependencies.mjs" "$repo_root" "$app_dir"

dsh_entry="$app_dir/node_modules/@deepseek-ai/dsh/lib/bin.js"
[[ -f "$dsh_entry" ]] || fail "CLI entry missing from deployed dependency tree: $dsh_entry"

printf 'Staging installed documentation...\n'
"$node_bin" --import tsx/esm "$packaging_scripts/stage-docs.mjs" "$app_dir"

install -m 0755 "$node_bin" "$runtime_dir/node"
ldd "$node_bin" > "$stage_root/node-libraries"
if awk '/not found/ {found=1} END {exit !found}' "$stage_root/node-libraries"; then fail 'the selected Node.js runtime has unresolved shared libraries'; fi
while IFS= read -r library; do
  [[ -n "$library" ]] || continue
  install -m 0644 "$library" "$runtime_lib/$(basename -- "$library")"
done < <(awk '$1 ~ /^libnode\.so/ && $2 == "=>" {print $3}' "$stage_root/node-libraries")
runtime_library_path="$runtime_lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
install -m 0644 LICENSE "$docs_dir/copyright"
install -m 0644 THIRD_PARTY_NOTICES.md "$docs_dir/THIRD_PARTY_NOTICES.md"
install -m 0644 apps/cli/README.md "$docs_dir/README.md"
install -m 0644 "$app_dir/node_modules/pnpm/LICENSE" "$docs_dir/pnpm-LICENSE"

node_license="${DSH_NODE_LICENSE:-}"
if [[ -z "$node_license" ]]; then
  for candidate in \
    "$(dirname -- "$node_bin")/../LICENSE" \
    /usr/share/doc/nodejs/copyright \
    /usr/share/doc/nodejs/LICENSE; do
    if [[ -f "$candidate" ]]; then
      node_license="$candidate"
      break
    fi
  done
fi
if [[ -n "$node_license" && -f "$node_license" ]]; then
  install -m 0644 "$node_license" "$docs_dir/node-LICENSE"
else
  printf 'build_deb.sh: Node.js license file not found; set DSH_NODE_LICENSE to include it\n' >&2
fi

install -m 0755 "$packaging_dir/bin/dsh" "$package_root/usr/bin/dsh"
install -m 0755 "$packaging_dir/bin/pnpm" "$app_parent/bin/pnpm"
install -m 0755 "$packaging_dir/bin/node" "$app_parent/bin/node"

printf 'Checking staged CLI and native dependencies...\n'
mkdir -p "$stage_root/smoke"
(
  cd "$stage_root/smoke"
  unset NODE_OPTIONS NODE_PATH DSH_INSTALL_DIR DSH_PROFILE_DIR
  export DSH_HOME="$stage_root/smoke/home" DSH_AGENTS_HOME="$stage_root/smoke/agents" DSH_TELEMETRY_DISABLED=1
  export LD_LIBRARY_PATH="$runtime_library_path"
  [[ "$("$runtime_dir/node" "$dsh_entry" --version)" == "$cli_version" ]] || fail 'staged CLI version does not match the checkout'
  "$runtime_dir/node" "$dsh_entry" --help > "$stage_root/smoke/help.txt"
  "$runtime_dir/node" "$dsh_entry" --profile headless --dump-default-config > "$stage_root/smoke/config.yml"
  schema_status=0
  "$runtime_dir/node" "$dsh_entry" --profile headless --dump-config-schema > "$stage_root/smoke/schema.json" || schema_status=$?
  [[ "$schema_status" == 0 || "$schema_status" == 1 ]] || fail 'headless schema collection failed'
  # Unprojectable transform callbacks produce warnings and exit 1 even when every plugin imports.
  "$runtime_dir/node" "$packaging_scripts/verify-schema.mjs" "$stage_root/smoke/schema.json"
  [[ "$("$app_parent/bin/pnpm" --version)" == "$package_manager_version" ]] || fail 'staged pnpm does not match the workspace pin'
  [[ "$(env PATH="$app_parent/bin" "$app_parent/bin/pnpm" --dir "$app_dir" exec node --version)" == "$node_version" ]] || fail 'pnpm cannot find the bundled Node.js runtime without a system Node.js'
  "$runtime_dir/node" "$packaging_scripts/smoke-native.mjs" "$app_dir" "$stage_root/smoke"
)

# Compute library requirements from the actual Node and addon bytes, not a fixed glibc floor.
mkdir -p "$stage_root/debian"
install -m 0644 "$packaging_dir/shlibdeps/control" "$stage_root/debian/control"
for library in "$runtime_lib"/libnode.so.*; do
  [[ -f "$library" ]] || continue
  soname="$(basename -- "$library")"
  "$node_bin" "$packaging_scripts/render-template.mjs" "$packaging_dir/shlibdeps/shlibs.local" - \
    "LIBNODE_ABI=${soname#libnode.so.}" >> "$stage_root/debian/shlibs.local"
done
elf_arguments=("-e$runtime_dir/node")
while IFS= read -r -d '' library; do elf_arguments+=("-e$library"); done < <("$node_bin" "$packaging_scripts/list-elf.mjs" "$app_dir" "$runtime_lib")
(
  cd "$stage_root"
  dpkg-shlibdeps -O -xdeepseek-harness "-l$runtime_lib" "${elf_arguments[@]}" > "$stage_root/shlibdeps"
)
shlibdeps="$(awk '/^shlibs:Depends=/ {sub(/^shlibs:Depends=/, ""); print}' "$stage_root/shlibdeps")"
[[ -n "$shlibdeps" ]] || fail 'could not calculate shared library dependencies'
installed_size="$(du -sk "$package_root" | awk '{print $1}')"
"$node_bin" "$packaging_scripts/render-template.mjs" "$packaging_dir/control" "$package_root/DEBIAN/control" \
  "DEB_VERSION=$deb_version" "INSTALLED_SIZE=$installed_size" "SHLIBDEPS=$shlibdeps"

output_dir="${DSH_DEB_OUTPUT_DIR:-$repo_root/dist/deb}"
if [[ "$output_dir" != /* ]]; then output_dir="$repo_root/$output_dir"; fi
mkdir -p -- "$output_dir"
output_dir="$(cd -- "$output_dir" && pwd -P)"
deb_filename="deepseek-harness_${deb_version}_loong64.deb"
deb_output="$output_dir/$deb_filename"
[[ ! -d "$deb_output" && ! -L "$deb_output" ]] || fail "output must be a regular file path: $deb_output"
temp_deb="$output_dir/.deepseek-harness-${deb_version}.tmp.$$"
[[ ! -e "$temp_deb" && ! -L "$temp_deb" ]] || fail "temporary output already exists: $temp_deb"

printf 'Building Debian package...\n'
dpkg-deb --build --root-owner-group -Zxz -z3 --threads-max=2 "$package_root" "$temp_deb"
mv -f -- "$temp_deb" "$deb_output"
temp_deb=''

[[ "$(dpkg-deb -f "$deb_output" Package)" == deepseek-harness ]] || fail 'built package has the wrong package name'
[[ "$(dpkg-deb -f "$deb_output" Architecture)" == loong64 ]] || fail 'built package has the wrong architecture'
[[ "$(dpkg-deb -f "$deb_output" Version)" == "$deb_version" ]] || fail 'built package has the wrong version'

printf 'Built %s\n' "$deb_output"
printf 'Bundled Node.js %s (%s); pnpm and native modules copied from the installed tree.\n' "$node_version" "$node_arch"
