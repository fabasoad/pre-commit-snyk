#!/usr/bin/env sh

TESTS_DIR=$(dirname $(realpath "$0"))
ROOT_DIR=$(dirname "${TESTS_DIR}")
SRC_DIR="${ROOT_DIR}/src"

# Creates a temporary consumer directory with stub "curl" and "snyk"
# binaries, so that no download and no real Snyk run are needed. The
# snyk stub reports the version encoded in its file name
# (snyk-<version>). The curl stub records every requested URL in
# ${stub_dir}/curl.log and simulates the download.
prepare_stub() {
  stub_dir=$(mktemp -d)
  mkdir -p "${stub_dir}/bin"
  mkdir -p "${stub_dir}/.fabasoad/pre-commit-snyk/bin"
  cat > "${stub_dir}/tool-stub" <<'EOF'
#!/usr/bin/env sh
version=$(basename "$0" | sed "s/^snyk-//")
for arg in "$@"; do
  if [ "${arg}" = "--version" ] || [ "${arg}" = "version" ]; then
    echo "snyk ${version}"
    exit 0
  fi
done
exit 0
EOF
  chmod +x "${stub_dir}/tool-stub"
  cat > "${stub_dir}/bin/curl" <<'EOF'
#!/usr/bin/env sh
url=""
output_path=""
prev_arg=""
for arg in "$@"; do
  if [ "${prev_arg}" = "-o" ]; then
    output_path="${arg}"
  fi
  case "${arg}" in
    http*) url="${arg}" ;;
  esac
  prev_arg="${arg}"
done
echo "${url}" >> "${CURL_LOG}"
case "${url}" in
  */cli/latest/version)
    echo "1.1310.0"
    ;;
  *)
    mkdir -p "$(dirname "${output_path}")"
    cp "${TOOL_STUB}" "${output_path}"
    chmod +x "${output_path}"
    ;;
esac
EOF
  chmod +x "${stub_dir}/bin/curl"
}

# Puts a stub snyk binary into the cache under the version-keyed name
seed_cached_tool() {
  version="${1}"
  tool_path="${stub_dir}/.fabasoad/pre-commit-snyk/bin/snyk-${version}"
  cp "${stub_dir}/tool-stub" "${tool_path}"
  chmod +x "${tool_path}"
}

run_hook() {
  output=$(cd "${stub_dir}" && \
    CURL_LOG="${stub_dir}/curl.log" \
    TOOL_STUB="${stub_dir}/tool-stub" \
    STUB_CACHE_BIN_DIR="${stub_dir}/.fabasoad/pre-commit-snyk/bin" \
    PATH="${stub_dir}/bin:${PATH}" "${SRC_DIR}/main.sh" "$@" \
    2>&1 >/dev/null)
  echo "${output}"
}

assert_contains() {
  test_name="${1}"
  haystack="${2}"
  needle="${3}"

  case "${haystack}" in
    *"${needle}"*)
      echo "[PASS] ${test_name}"
      ;;
    *)
      echo "[FAIL] ${test_name}"
      echo "Expected to contain: ${needle}"
      echo "Actual: ${haystack}"
      exit 1
      ;;
  esac
}

assert_not_contains() {
  test_name="${1}"
  haystack="${2}"
  needle="${3}"

  case "${haystack}" in
    *"${needle}"*)
      echo "[FAIL] ${test_name}"
      echo "Expected not to contain: ${needle}"
      echo "Actual: ${haystack}"
      exit 1
      ;;
    *)
      echo "[PASS] ${test_name}"
      ;;
  esac
}

test_stale_cached_tool_is_not_reused() {
  prepare_stub
  seed_cached_tool "1.1291.1"
  output=$(run_hook "snyk-test" \
    "--hook-args=--snyk-version=1.1291.2 --clean-cache=false")
  assert_contains "test_stale_cached_tool_is_not_reused (path): $*" \
    "${output}" \
    "Snyk path: ${stub_dir}/.fabasoad/pre-commit-snyk/bin/snyk-1.1291.2"
  assert_contains "test_stale_cached_tool_is_not_reused (download): $*" \
    "$(cat "${stub_dir}/curl.log")" \
    "cli/v1.1291.2/"
  rm -rf "${stub_dir}"
}

test_cached_requested_version_is_reused() {
  prepare_stub
  seed_cached_tool "1.1291.2"
  output=$(run_hook "snyk-test" \
    "--hook-args=--snyk-version=1.1291.2 --clean-cache=false")
  assert_contains "test_cached_requested_version_is_reused (path): $*" \
    "${output}" \
    "Snyk path: ${stub_dir}/.fabasoad/pre-commit-snyk/bin/snyk-1.1291.2"
  if [ -f "${stub_dir}/curl.log" ]; then
    echo "[FAIL] test_cached_requested_version_is_reused (no download): $*"
    echo "Expected no downloads, actual: $(cat "${stub_dir}/curl.log")"
    exit 1
  fi
  echo "[PASS] test_cached_requested_version_is_reused (no download): $*"
  rm -rf "${stub_dir}"
}

test_latest_resolves_to_cached_version() {
  prepare_stub
  seed_cached_tool "1.1310.0"
  output=$(run_hook "snyk-test" "--hook-args=--clean-cache=false")
  assert_contains "test_latest_resolves_to_cached_version (path): $*" \
    "${output}" \
    "Snyk path: ${stub_dir}/.fabasoad/pre-commit-snyk/bin/snyk-1.1310.0"
  assert_contains "test_latest_resolves_to_cached_version (resolution): $*" \
    "$(cat "${stub_dir}/curl.log")" \
    "cli/latest/version"
  assert_not_contains "test_latest_resolves_to_cached_version (no download): $*" \
    "$(cat "${stub_dir}/curl.log")" \
    "snyk-"
  rm -rf "${stub_dir}"
}

main() {
  echo "Testing $(basename "$0")..."
  if command -v snyk > /dev/null 2>&1; then
    echo "[SKIP] snyk installed globally"
    return
  fi
  test_stale_cached_tool_is_not_reused
  test_cached_requested_version_is_reused
  test_latest_resolves_to_cached_version
  echo "[PASS] Total 3 tests passed\n"
}

main "$@"
