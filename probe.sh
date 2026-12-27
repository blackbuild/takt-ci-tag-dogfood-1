#!/usr/bin/env bash
set -euo pipefail

producer=$(cd "$1" && pwd)
producer_sha=baf8f0eb2f07c20984c23c543103d3d5ab536f86
artifact_version=0.1.1-rc.999999
expected=1.2.0
diagnostic='GitHub tag pushes do not supply a release branch context'
evidence=.gradle/dogfood-evidence
mkdir -p "$evidence"

head=$(git rev-parse HEAD)
shallow=$(git rev-parse --is-shallow-repository)
tag_type=$(git cat-file -t "$GITHUB_REF")
tag_object=$(git rev-parse "$GITHUB_REF")
peeled=$(git rev-parse "$GITHUB_REF^{commit}")
named_ref=$(git symbolic-ref --quiet HEAD || true)
printf '%s\n' "event=$GITHUB_EVENT_NAME" "ref=$GITHUB_REF" "ref_name=$GITHUB_REF_NAME" \
    "github_sha=$GITHUB_SHA" "tag_type=$tag_type" "tag_object=$tag_object" "peeled_commit=$peeled" \
    "checkout_sha=$head" "shallow=$shallow" "named_ref=${named_ref:-detached}" \
    "run_url=${GITHUB_SERVER_URL-}/${GITHUB_REPOSITORY-}/actions/runs/${GITHUB_RUN_ID-}"
jq -c '{ref, before, after, created, deleted, forced, head_commit: .head_commit.id}' "$GITHUB_EVENT_PATH"

[[ $GITHUB_ACTIONS == true && $GITHUB_EVENT_NAME == push ]]
[[ $GITHUB_REF == "refs/tags/v$expected" && $GITHUB_REF_NAME == "v$expected" ]]
jq -e --arg ref "$GITHUB_REF" \
    '.ref == $ref and .created == true and .deleted == false and .forced == false' \
    "$GITHUB_EVENT_PATH" > /dev/null
[[ $shallow == false && -z $named_ref && $tag_type == tag ]]
[[ $head == "$peeled" && $head == "$GITHUB_SHA" && $tag_object != "$peeled" ]]
test -z "$(git status --porcelain=v1)"
test -z "$(git -C "$producer" status --porcelain=v1)"
actual_producer=$(git -C "$producer" rev-parse HEAD)
printf 'producer_sha=%s\n' "$actual_producer"
[[ $actual_producer == "$producer_sha" ]]

snapshot() {
    git for-each-ref --format='%(refname) %(objectname) %(symref)'
    git rev-parse HEAD
    git symbolic-ref --quiet HEAD || true
    git status --porcelain=v1
}
dirty_control=
snapshot > "$evidence/git-before.txt"
finish() {
    status=$?
    if [[ -n $dirty_control ]]; then
        rm -- "$dirty_control"
    fi
    snapshot > "$evidence/git-after.txt"
    if cmp "$evidence/git-before.txt" "$evidence/git-after.txt"; then
        echo 'Git refs, HEAD and worktree status unchanged'
    else
        status=1
    fi
    exit "$status"
}
trap finish EXIT

gradle="${DOGFOOD_GRADLE:-$producer/gradlew}"
"$gradle" --version
producer_flags=(--no-daemon --console=plain)
if [[ ${DOGFOOD_PRODUCER_OFFLINE:-0} == 1 ]]; then
    producer_flags+=(--offline)
fi
"$gradle" -p "$producer" "${producer_flags[@]}" \
    "-Ptakt.releaseVersion=$artifact_version" \
    :takt-version:jar :takt-version:generatePomFileForPluginMavenPublication \
    :takt-version:generatePomFileForProjectVersionPluginMarkerMavenPublication

artifacts="$producer/takt-version/build"
repository=.gradle/candidate-maven
marker=com.blackbuild.takt.version.gradle.plugin
impl_dir="$repository/com/blackbuild/takt/takt-version/$artifact_version"
marker_dir="$repository/com/blackbuild/takt/version/$marker/$artifact_version"
mkdir -p "$impl_dir" "$marker_dir"
cp "$artifacts/libs/takt-version-$artifact_version.jar" "$impl_dir/"
cp "$artifacts/publications/pluginMaven/pom-default.xml" "$impl_dir/takt-version-$artifact_version.pom"
cp "$artifacts/publications/projectVersionPluginMarkerMaven/pom-default.xml" \
    "$marker_dir/$marker-$artifact_version.pom"
printf 'plugin_marker=com.blackbuild.takt.version:%s:%s\n' "$marker" "$artifact_version"
printf 'implementation=com.blackbuild.takt:takt-version:%s\n' "$artifact_version"
shasum -a 256 "$impl_dir/"* "$marker_dir/"*

consumer() {
    "$gradle" --offline --no-daemon --console=plain "$@"
}
version_probe() {
    version=$1
    cache_message=$2
    log="$evidence/$3.log"
    consumer showProjectVersions printVersion --configuration-cache | tee "$log"
    grep -Fx "$cache_message" "$log"
    grep -Fx "root=$version" "$log"
    grep -Fx "child=$version" "$log"
    grep -Fx "$version" "$log"
}
assert_rejected() {
    log="$evidence/$1.log"
    shift
    if consumer "$@" > "$log" 2>&1; then
        cat "$log"
        echo 'Release preflight unexpectedly succeeded' >&2
        exit 1
    fi
    cat "$log"
    grep -F "$diagnostic" "$log"
}

version_probe "$expected" 'Configuration cache entry stored.' cache-store
version_probe "$expected" 'Reusing configuration cache.' cache-reuse
assert_rejected can-release canRelease
assert_rejected build-final help "-PfinalCommit=$head" -PfinalLine=main "-PfinalVersion=$expected"
test ! -e .dogfood-cache-control
dirty_control=.dogfood-cache-control
echo 'Controlled untracked file for the cache probe' > "$dirty_control"
version_probe "$expected-dev.uncommitted+$head" 'Configuration cache entry stored.' cache-invalidation
