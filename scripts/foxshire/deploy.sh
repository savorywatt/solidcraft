#!/usr/bin/env bash
# Build the Foxshire image ON komodo-node from the Gitea ref, then redeploy the Komodo stack.
# Same detached-build pattern as simple-cad's scripts/ci/deploy-app.sh: one short Komodo call starts the
# build with setsid/nohup, short polls read its log until BUILD_EXIT, so no long-held HTTP request can kill it.
# Komodo is reached over the tailnet, never the Cloudflare edge.
#
# Env: KOMODO_URL KOMODO_API_KEY KOMODO_API_SECRET BUILD_SERVER STACK GIT_HOST OWNER REPO GIT_USER GIT_TOKEN SHA
#      BUILD_WAIT_S (default 5400: a cold release build)  DEPLOY (default 1; 0 = build only)
set -euo pipefail
: "${KOMODO_URL:?}" "${KOMODO_API_KEY:?}" "${KOMODO_API_SECRET:?}" "${BUILD_SERVER:?}" "${STACK:?}"
: "${GIT_HOST:?}" "${OWNER:?}" "${REPO:?}" "${GIT_USER:?}" "${GIT_TOKEN:?}" "${SHA:?}"
BUILD_WAIT_S=${BUILD_WAIT_S:-5400}
POLL_S=${POLL_S:-20}
SHORT=${SHA:0:12}

kapi() {
  curl -s --max-time 60 -X POST "$KOMODO_URL$1" \
    -H "Content-Type: application/json" \
    -H "X-Api-Key: $KOMODO_API_KEY" -H "X-Api-Secret: $KOMODO_API_SECRET" \
    -H "User-Agent: Mozilla/5.0" -H "Origin: $KOMODO_URL" \
    -d "$2"
}
TARGET="{\"type\":\"Server\",\"params\":{\"server\":\"$BUILD_SERVER\"}}"
run_remote() { kapi /terminal/execute "{\"target\":$TARGET,\"terminal\":\"$TERM_NAME\",\"command\":\"$1\"}"; }

TERM_NAME=""
for i in 1 2 3 4 5; do
  RESP=$(kapi /write "{\"type\":\"CreateTerminal\",\"params\":{\"target\":$TARGET}}" || true)
  TERM_NAME=$(printf '%s' "$RESP" | python3 -c "import json,sys; print(json.load(sys.stdin).get('name',''))" 2>/dev/null || true)
  [ -n "$TERM_NAME" ] && break
  echo "CreateTerminal attempt $i returned no name"; sleep 5
done
[ -n "$TERM_NAME" ] || { echo "::error::could not create a terminal on $BUILD_SERVER"; exit 1; }
trap 'kapi /write "{\"type\":\"DeleteTerminal\",\"params\":{\"target\":$TARGET,\"terminal\":\"$TERM_NAME\"}}" >/dev/null 2>&1 || true' EXIT

# The script that runs on the build host. Unquoted heredoc: values expand HERE, every \$ runs THERE. It deletes
# itself first (credentials on disk for milliseconds) and filters the git host out of its log (the URL has the token).
GITURL="http://$GIT_USER:$GIT_TOKEN@$GIT_HOST/$OWNER/$REPO.git#$SHA"
TAG="${GITHUB_RUN_ID:-local}-$(date +%s)"
LOG="/tmp/foxshire-build-$TAG.log"
BUILD=$(cat <<SCRIPT
rm -f "\$0"
echo APP_WAS:\$(docker inspect -f '{{.Image}}' solidcraft 2>/dev/null | cut -c8-19)
echo "STEP build \$(date -u +%T)"
DOCKER_BUILDKIT=1 docker build --network host -f packaging/foxshire/Dockerfile \
  --build-arg SOLIDCRAFT_BUILD_COMMIT=$SHA -t solidcraft:latest -t solidcraft:$SHORT '$GITURL' 2>&1 | grep --line-buffered -vF '$GIT_HOST'
rc=\${PIPESTATUS[0]}
[ "\$rc" = 0 ] && echo APP_LIVE:\$(docker inspect -f '{{.Id}}' solidcraft:latest | cut -c8-19)
# Keep the cargo cache (~15 GB) but stop it growing without bound; keep the newest 3 solidcraft tags for rollback.
docker builder prune -f --keep-storage 30GB >/dev/null 2>&1 || true
docker images solidcraft --format '{{.Tag}} {{.CreatedAt}}' | grep -v '^latest ' | sort -k2 -r | tail -n +4 | cut -d' ' -f1 | xargs -r -I{} docker rmi solidcraft:{} >/dev/null 2>&1 || true
echo "STEP done \$(date -u +%T)"
echo BUILD_EXIT:\$rc
SCRIPT
)
B64=$(printf '%s' "$BUILD" | base64 -w0)
LAUNCH=$(run_remote "echo $B64 | base64 -d > /tmp/foxshire-build-$TAG.sh && setsid nohup bash /tmp/foxshire-build-$TAG.sh > $LOG 2>&1 < /dev/null & echo LAUNCHED:\$(date +%s)" || true)
grep -qE 'LAUNCHED:[0-9]{9,}' <<<"$LAUNCH" || { echo "::error::could not start the build on $BUILD_SERVER"; exit 1; }
echo "build of $SHORT started on $BUILD_SERVER ($LOG)"

WAITED=0; MISSES=0; OUT=""
while :; do
  sleep "$POLL_S"; WAITED=$((WAITED + POLL_S))
  if OUT=$(run_remote "tail -n 60 $LOG") && grep -q "__KOMODO_EXIT_CODE" <<<"$OUT"; then
    MISSES=0
    grep -qE 'BUILD_EXIT:[0-9]+' <<<"$OUT" && break
    echo "building… ${WAITED}s: $(grep -vE '^__KOMODO|tail -n 60' <<<"$OUT" | grep -v '^\s*$' | tail -1 | cut -c1-140)"
  else
    # A busy build host (swapping) can stop answering for many minutes while the detached build carries on
    # (run 190860: the build finished OK after the poller had given up). Only BUILD_WAIT_S ends the wait.
    MISSES=$((MISSES + 1)); echo "poll ${WAITED}s could not read the build log (miss $MISSES); the detached build keeps running"
  fi
  [ "$WAITED" -ge "$BUILD_WAIT_S" ] && { echo "::error::build still running after ${BUILD_WAIT_S}s ($LOG)"; exit 1; }
done
grep -vE '^__KOMODO|tail -n 60' <<<"$OUT" | tail -n 30
run_remote "rm -f $LOG" >/dev/null || true

grep -qE 'BUILD_EXIT:0' <<<"$OUT" || { echo "::error::docker build failed"; exit 1; }
LIVE=$(grep -oE 'APP_LIVE:[0-9a-f]{12}' <<<"$OUT" | tail -1 | cut -d: -f2)
[ -n "$LIVE" ] || { echo "::error::build reported success but no image digest"; exit 1; }
echo "image built: $LIVE"
[ "${DEPLOY:-1}" = "1" ] || { echo "DEPLOY=0: built only"; exit 0; }

DEPLOY_RES=$(kapi /execute "{\"type\":\"DeployStack\",\"params\":{\"stack\":\"$STACK\"}}")
grep -q '"success":true\|"_id"' <<<"$DEPLOY_RES" || { echo "::error::DeployStack failed: $DEPLOY_RES"; exit 1; }
echo "stack $STACK redeploy requested"
