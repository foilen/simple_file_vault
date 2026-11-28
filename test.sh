#!/bin/bash
#
# test.sh - Development / Testing end-to-end test for Simple File Vault
#
# Follows the "Development / Testing" section of the README:
#   1. Build:  ./build.sh snapshot          (native executable + docker image)
#   2. Run:    docker run with CONFIG_FILE  (detached, then exercised with curl)
#
# Test configuration:
#   - public paths:            public_*    -> anonymous read AND write
#   - private read-only user:  reader      -> read private_*
#   - private write-only user: writer      -> write private_*
#   - private read/write user: readwrite   -> read + write private_*
#
# Stops on the first failure (set -euo pipefail + explicit checks below).
# Set SKIP_BUILD=1 to reuse an already built simple_file_vault:snapshot image.
# Set PORT=xxxx to use another host port (default 8080).

set -euo pipefail

RUN_PATH="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$RUN_PATH"

PORT="${PORT:-8080}"
BASE_URL="http://localhost:$PORT"
IMAGE="simple_file_vault:snapshot"
CONTAINER="simple_file_vault_test"
WORK_DIR="$(mktemp -d /tmp/simple_file_vault_test.XXXXXX)"

cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  if [ "${TEST_FAILED:-0}" = "1" ]; then
    echo "Test artifacts kept for debugging in: $WORK_DIR"
  else
    rm -rf "$WORK_DIR"
  fi
}
trap cleanup EXIT

fail() {
  TEST_FAILED=1
  echo ""
  echo "=================================================="
  echo "FAIL: $*"
  echo "=================================================="
  exit 1
}

# ---------------------------------------------------------------------------
# 1. Build (Development / Testing build step)
# ---------------------------------------------------------------------------
if [ "${SKIP_BUILD:-0}" = "1" ]; then
  echo ">>> SKIP_BUILD=1: reusing existing image $IMAGE"
else
  echo ">>> Building image (./build.sh snapshot) ..."
  ./build.sh snapshot
fi

# ---------------------------------------------------------------------------
# 2. Test configuration: public paths + 3 private users
# ---------------------------------------------------------------------------
cat << 'EOF' > "$WORK_DIR/test_config.json"
{
  "public": {
    "readNamespaces": ["public_*"],
    "writeNamespaces": ["public_*"]
  },
  "users": {
    "reader": {
      "password": "reader-secret",
      "readNamespaces": ["private_*"]
    },
    "writer": {
      "password": "writer-secret",
      "writeNamespaces": ["private_*"]
    },
    "readwrite": {
      "password": "readwrite-secret",
      "readNamespaces": ["private_*"],
      "writeNamespaces": ["private_*"]
    }
  }
}
EOF
mkdir -p "$WORK_DIR/data"

# ---------------------------------------------------------------------------
# 3. Run (Development / Testing run step, detached so the script can drive it)
# ---------------------------------------------------------------------------
echo ">>> Starting container $CONTAINER on port $PORT ..."
docker run --rm -d \
  --user "$(id -u):$(id -g)" \
  -v "$WORK_DIR:/local" \
  -v "$WORK_DIR/data:/data" \
  --env CONFIG_FILE=/local/test_config.json \
  --env DATA_FOLDER=/data \
  -p "$PORT:8080" \
  --name "$CONTAINER" \
  "$IMAGE" > /dev/null

echo ">>> Waiting for the app on $BASE_URL ..."
code=""
for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$BASE_URL/" || true)
  [ "$code" = "200" ] && break
  sleep 1
done
if [ "$code" != "200" ]; then
  docker logs "$CONTAINER" || true
  fail "App did not become ready on $BASE_URL (last HTTP code: ${code:-none})"
fi
echo ">>> App is up"

# ---------------------------------------------------------------------------
# Test helpers (each stops the script on the first failure)
# ---------------------------------------------------------------------------

# expect_status <expected_http_code> <description> <curl args...>
expect_status() {
  local expected="$1" desc="$2"; shift 2
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' "$@") || fail "$desc (curl request failed)"
  if [ "$code" != "$expected" ]; then
    fail "$desc -- expected HTTP $expected but got $code"
  fi
  echo "PASS: $desc (HTTP $code)"
}

# expect_text <expected_body> <description> <curl args...>  (HTTP 200 + exact body, ignoring whitespace)
expect_text() {
  local expected="$1" desc="$2"; shift 2
  local body code
  body=$(curl -s -w $'\n%{http_code}' "$@") || fail "$desc (curl request failed)"
  code="${body##*$'\n'}"
  body="${body%$'\n'*}"
  if [ "$code" != "200" ]; then
    fail "$desc -- expected HTTP 200 but got $code (body: $body)"
  fi
  if [ "$(echo "$body" | tr -d '[:space:]')" != "$(echo "$expected" | tr -d '[:space:]')" ]; then
    fail "$desc -- expected body '$expected' but got '$body'"
  fi
  echo "PASS: $desc (body: $body)"
}

# expect_body_contains <substring> <description> <curl args...>  (HTTP 200 + body contains substring)
expect_body_contains() {
  local substring="$1" desc="$2"; shift 2
  local body code
  body=$(curl -s -w $'\n%{http_code}' "$@") || fail "$desc (curl request failed)"
  code="${body##*$'\n'}"
  body="${body%$'\n'*}"
  if [ "$code" != "200" ]; then
    fail "$desc -- expected HTTP 200 but got $code (body: $body)"
  fi
  case "$body" in
    *"$substring"*) echo "PASS: $desc" ;;
    *) fail "$desc -- body does not contain '$substring' (body: $body)" ;;
  esac
}

# expect_body_not_contains <substring> <description> <curl args...>  (HTTP 200 + body does NOT contain substring)
expect_body_not_contains() {
  local substring="$1" desc="$2"; shift 2
  local body code
  body=$(curl -s -w $'\n%{http_code}' "$@") || fail "$desc (curl request failed)"
  code="${body##*$'\n'}"
  body="${body%$'\n'*}"
  if [ "$code" != "200" ]; then
    fail "$desc -- expected HTTP 200 but got $code (body: $body)"
  fi
  case "$body" in
    *"$substring"*) fail "$desc -- body should NOT contain '$substring' (body: $body)" ;;
    *) echo "PASS: $desc" ;;
  esac
}

# download <expected_content> <description> <curl args...>  (HTTP 200 + exact bytes)
download() {
  local expected="$1" desc="$2"; shift 2
  local out="$WORK_DIR/download.out"
  local code
  code=$(curl -s -o "$out" -w '%{http_code}' "$@") || fail "$desc (curl request failed)"
  if [ "$code" != "200" ]; then
    fail "$desc -- expected HTTP 200 but got $code"
  fi
  if ! printf '%s' "$expected" | cmp -s - "$out"; then
    fail "$desc -- downloaded content mismatch (expected '$expected', got '$(cat "$out")')"
  fi
  echo "PASS: $desc"
}

# Credentials
R="reader:reader-secret"
W="writer:writer-secret"
RW="readwrite:readwrite-secret"

# Payloads
printf 'Hello Public World' > "$WORK_DIR/public_v1.txt"
printf 'Hello Public v2'    > "$WORK_DIR/public_v2.txt"
printf 'Top Secret Content' > "$WORK_DIR/secret.txt"
printf 'RW content v2'      > "$WORK_DIR/rw_v2.txt"

# ---------------------------------------------------------------------------
# 4. Public paths (anonymous read/write on public_*)
# ---------------------------------------------------------------------------
echo ""
echo "=== Public paths (anonymous access to public_*) ==="

expect_status 200 "anonymous upload to public namespace (version 1)" \
  -X POST "$BASE_URL/public_docs/1/hello.txt" --data-binary @"$WORK_DIR/public_v1.txt"
expect_status 200 "anonymous upload to public namespace (version 2)" \
  -X POST "$BASE_URL/public_docs/2/hello.txt" --data-binary @"$WORK_DIR/public_v2.txt"

download 'Hello Public World' "anonymous read of version 1" \
  "$BASE_URL/public_docs/1/hello.txt"
download 'Hello Public v2' "anonymous read of version 2 (versions are independent)" \
  "$BASE_URL/public_docs/2/hello.txt"

expect_body_contains 'href="1/"' "anonymous lists versions of public namespace" "$BASE_URL/public_docs/"
expect_body_contains 'href="2/"' "anonymous lists version 2" "$BASE_URL/public_docs/"
expect_body_contains 'hello.txt' "anonymous lists files of version 1" "$BASE_URL/public_docs/1/"
expect_body_contains 'public_docs' "anonymous root listing shows public namespace" "$BASE_URL/"
expect_body_not_contains 'private_docs' "anonymous root listing hides private namespace" "$BASE_URL/"

expect_status 200 "anonymous creates tag latest -> 2" \
  -X POST "$BASE_URL/public_docs/tags/latest/2"
expect_text "2" "anonymous resolves tag latest" "$BASE_URL/public_docs/tags/latest"
download 'Hello Public v2' "anonymous reads file through tag latest" \
  "$BASE_URL/public_docs/latest/hello.txt"

# ---------------------------------------------------------------------------
# 5. Private write-only user
# ---------------------------------------------------------------------------
echo ""
echo "=== Private write-only user (writer) ==="

expect_status 200 "writer uploads to private namespace" \
  -u "$W" -X POST "$BASE_URL/private_docs/1/secret.txt" --data-binary @"$WORK_DIR/secret.txt"
expect_status 401 "writer CANNOT read the file it wrote (write-only)" \
  -u "$W" "$BASE_URL/private_docs/1/secret.txt"
expect_status 401 "writer CANNOT list private namespace" \
  -u "$W" "$BASE_URL/private_docs/"
expect_status 401 "writer CANNOT resolve a tag (read operation)" \
  -u "$W" "$BASE_URL/private_docs/tags/latest"
expect_body_not_contains 'private_docs' "writer root listing hides private namespace" \
  -u "$W" "$BASE_URL/"

# ---------------------------------------------------------------------------
# 6. Private read-only user
# ---------------------------------------------------------------------------
echo ""
echo "=== Private read-only user (reader) ==="

download 'Top Secret Content' "reader reads private file" \
  -u "$R" "$BASE_URL/private_docs/1/secret.txt"
expect_body_contains 'href="1/"' "reader lists versions of private namespace" \
  -u "$R" "$BASE_URL/private_docs/"
expect_status 401 "reader CANNOT upload (read-only)" \
  -u "$R" -X POST "$BASE_URL/private_docs/2/nope.txt" --data-binary @"$WORK_DIR/rw_v2.txt"
expect_status 401 "reader CANNOT create a tag (write operation)" \
  -u "$R" -X POST "$BASE_URL/private_docs/tags/latest/1"
expect_status 401 "reader CANNOT write to the public namespace either" \
  -u "$R" -X POST "$BASE_URL/public_docs/3/x.txt" --data-binary @"$WORK_DIR/rw_v2.txt"

# ---------------------------------------------------------------------------
# 7. Private read/write user + tags on private namespace
# ---------------------------------------------------------------------------
echo ""
echo "=== Private read/write user (readwrite) and tags ==="

expect_status 200 "readwrite uploads version 2 to private namespace" \
  -u "$RW" -X POST "$BASE_URL/private_docs/2/rw.txt" --data-binary @"$WORK_DIR/rw_v2.txt"
download 'RW content v2' "readwrite reads back its own upload" \
  -u "$RW" "$BASE_URL/private_docs/2/rw.txt"
expect_body_contains 'href="2/"' "reader sees version 2 in private namespace" \
  -u "$R" "$BASE_URL/private_docs/"

expect_status 200 "readwrite creates tag latest -> 2" \
  -u "$RW" -X POST "$BASE_URL/private_docs/tags/latest/2"
expect_text "2" "reader resolves tag latest" \
  -u "$R" "$BASE_URL/private_docs/tags/latest"
download 'RW content v2' "reader reads file through tag latest" \
  -u "$R" "$BASE_URL/private_docs/latest/rw.txt"

expect_status 200 "writer creates tag stable -> 1 (tagging is a write operation)" \
  -u "$W" -X POST "$BASE_URL/private_docs/tags/stable/1"
expect_text "1" "reader resolves tag stable" \
  -u "$R" "$BASE_URL/private_docs/tags/stable"
download 'Top Secret Content' "reader reads version 1 file through tag stable" \
  -u "$R" "$BASE_URL/private_docs/stable/secret.txt"
expect_status 401 "writer CANNOT read through a tag (write-only)" \
  -u "$W" "$BASE_URL/private_docs/latest/rw.txt"

# ---------------------------------------------------------------------------
# 8. Access denied: anonymous and wrong credentials on private paths
# ---------------------------------------------------------------------------
echo ""
echo "=== Access denied on private paths ==="

expect_status 401 "anonymous CANNOT read a private file" \
  "$BASE_URL/private_docs/1/secret.txt"
expect_status 401 "anonymous CANNOT list a private namespace" \
  "$BASE_URL/private_docs/"
expect_status 401 "anonymous CANNOT upload to a private namespace" \
  -X POST "$BASE_URL/private_docs/1/x.txt" --data-binary @"$WORK_DIR/secret.txt"
expect_status 401 "reader with a WRONG password is rejected" \
  -u "reader:wrong-password" "$BASE_URL/private_docs/1/secret.txt"
expect_status 401 "unknown user is rejected" \
  -u "nobody:whatever" "$BASE_URL/private_docs/1/secret.txt"
expect_status 401 "writer with a WRONG password cannot upload" \
  -u "writer:wrong-password" -X POST "$BASE_URL/private_docs/1/y.txt" --data-binary @"$WORK_DIR/secret.txt"

# ---------------------------------------------------------------------------
# 9. Edge cases: missing resources, invalid input, tag/version conflicts
# ---------------------------------------------------------------------------
echo ""
echo "=== Edge cases ==="

expect_status 404 "reading a missing file returns 404" \
  "$BASE_URL/public_docs/1/missing.txt"
expect_status 404 "resolving a missing tag returns 404" \
  "$BASE_URL/public_docs/tags/nope"
expect_status 404 "tagging a missing version returns 404" \
  -X POST "$BASE_URL/public_docs/tags/bad/999"
expect_status 404 "tagging a missing version in private namespace returns 404 (as readwrite)" \
  -u "$RW" -X POST "$BASE_URL/private_docs/tags/bad/999"
expect_status 400 "uploading with an invalid filename returns 400" \
  -X POST "$BASE_URL/public_docs/1/bad%20name.txt" --data-binary @"$WORK_DIR/secret.txt"
expect_status 400 "uploading to a version that is actually a tag returns 400" \
  -X POST "$BASE_URL/public_docs/latest/x.txt" --data-binary @"$WORK_DIR/secret.txt"

# ---------------------------------------------------------------------------
echo ""
echo "=================================================="
echo "ALL TESTS PASSED"
echo "=================================================="
