#!/usr/bin/env bash
set -euo pipefail

mode=$1
producer=$(cd "$2" && pwd)
detached_fixture=$3
producer_sha=baf8f0eb2f07c20984c23c543103d3d5ab536f86
artifact_version=0.1.1-rc.999999
core=1.3.0
base_tag=refs/tags/v1.2.0
gradle="${DOGFOOD_GRADLE:-$producer/gradlew}"
maven=.gradle/candidate-maven

if [[ $mode == pr-source ]]; then
    export TAKT_GITHUB_PR_HEAD_SHA=$PR_SOURCE_SHA
else
    test -z "${TAKT_GITHUB_PR_HEAD_SHA+x}"
fi

actual_producer=$(git -C "$producer" rev-parse HEAD)
printf 'producer_sha=%s\n' "$actual_producer"
[[ $actual_producer == "$producer_sha" ]]
test -z "$(git -C "$producer" status --porcelain=v1)"
"$gradle" --version
producer_flags=(--no-daemon --console=plain)
if [[ ${DOGFOOD_PRODUCER_OFFLINE:-0} == 1 ]]; then
    producer_flags+=(--offline)
fi
"$gradle" -p "$producer" "${producer_flags[@]}" "-Ptakt.releaseVersion=$artifact_version" \
    :takt-version:jar :takt-version:generatePomFileForPluginMavenPublication \
    :takt-version:generatePomFileForProjectVersionPluginMarkerMavenPublication

artifacts="$producer/takt-version/build"
marker=com.blackbuild.takt.version.gradle.plugin
impl_dir="$maven/com/blackbuild/takt/takt-version/$artifact_version"
marker_dir="$maven/com/blackbuild/takt/version/$marker/$artifact_version"
mkdir -p "$impl_dir" "$marker_dir"
cp "$artifacts/libs/takt-version-$artifact_version.jar" "$impl_dir/"
cp "$artifacts/publications/pluginMaven/pom-default.xml" "$impl_dir/takt-version-$artifact_version.pom"
cp "$artifacts/publications/projectVersionPluginMarkerMaven/pom-default.xml" "$marker_dir/$marker-$artifact_version.pom"
printf 'plugin_marker=com.blackbuild.takt.version:%s:%s\n' "$marker" "$artifact_version"
printf 'implementation=com.blackbuild.takt:takt-version:%s\n' "$artifact_version"
shasum -a 256 "$impl_dir/"* "$marker_dir/"*

on_first_parent() {
    git rev-list --first-parent "$1" | grep -Fx "$2" >/dev/null
}

snapshot() {
    git for-each-ref --format='%(refname) %(objectname) %(symref)'
    git rev-parse HEAD
    git symbolic-ref --quiet HEAD || true
    git status --porcelain=v1
}

version_probe() {
    local expected=$1 cache_message=$2 log=$3
    shift 3
    "$gradle" --offline --no-daemon --console=plain "$@" showProjectVersions printVersion \
        --configuration-cache | tee "$log"
    grep -Fxq "$cache_message" "$log"
    grep -Fxq "root=$expected" "$log"
    grep -Fxq "child=$expected" "$log"
    grep -Fxq "$expected" "$log"
}

assert_pr_rejected() {
    local log=$1
    shift
    if "$gradle" --offline --no-daemon --console=plain "$@" > "$log" 2>&1; then
        cat "$log"
        echo 'PR release preflight unexpectedly succeeded' >&2
        exit 1
    fi
    cat "$log"
    grep -Fq 'Pull request builds are development-only' "$log"
    ! grep -Fxq "$core" "$log"
}

release_control() {
    local head=$1 proof=$2
    shift 2
    local control
    control=$(mktemp -d "$PWD/$proof/control.XXXXXX")
    git clone --quiet --no-checkout . "$control"
    git -C "$control" switch --quiet -c main "$head"
    mkdir -p "$control/.gradle"
    cp -R "$maven" "$control/.gradle/"
    printf 'release_control_head=%s\n' "$(git -C "$control" rev-parse HEAD)"
    printf 'release_control_ref=%s\n' "$(git -C "$control" symbolic-ref HEAD)"
    test -z "$(git -C "$control" status --porcelain=v1)"
    env -u GITHUB_ACTIONS "$gradle" -p "$control" --offline --no-daemon --console=plain \
        --quiet canRelease | tee "$proof/control-can-release.log"
    grep -Fxq "$core" "$proof/control-can-release.log"
    env -u GITHUB_ACTIONS "$gradle" -p "$control" --offline --no-daemon --console=plain \
        --quiet "$@" showProjectVersions printVersion | tee "$proof/control-build-final.log"
    grep -Fxq "root=$core" "$proof/control-build-final.log"
    grep -Fxq "child=$core" "$proof/control-build-final.log"
    grep -Fxq "$core" "$proof/control-build-final.log"
    test -z "$(git -C "$control" status --porcelain=v1)"
    printf 'release_control_passed=%s\n' "$core"
}

probe() (
    local checkout=$1 physical_expected=$2
    cd "$checkout"
    local head physical target expected proof dirty_control
    head=$(git rev-parse HEAD)
    physical=$(git symbolic-ref --quiet HEAD || true)
    target=$(git rev-parse --verify refs/remotes/origin/main)
    printf '%s\n' "context=$mode" "checkout_sha=$head" "named_ref=${physical:-detached}" \
        "tracking_ref=refs/remotes/origin/main" "tracking_sha=$target"
    git for-each-ref --format='%(refname) %(objectname) %(symref)' refs/heads refs/remotes
    [[ $GITHUB_ACTIONS == true && $(git rev-parse --is-shallow-repository) == false ]]
    [[ $physical == "$physical_expected" && $(git cat-file -t "$base_tag") == tag ]]
    test -z "$(git symbolic-ref --quiet refs/remotes/origin/main || true)"
    if [[ -z $physical ]]; then
        test -z "$(git for-each-ref refs/heads)"
    fi
    printf 'history_shallow=false\nanchor_object=%s\nanchor_commit=%s\n' \
        "$(git rev-parse "$base_tag")" "$(git rev-parse "$base_tag^{commit}")"
    test -z "$(git status --porcelain=v1)"

    if [[ $mode == push ]]; then
        [[ $GITHUB_EVENT_NAME == push && $GITHUB_REF == refs/heads/main && $GITHUB_REF_NAME == main ]]
        [[ $GITHUB_SHA == "$head" && $target == "$head" ]]
        jq -e --arg ref "$GITHUB_REF" --arg commit "$GITHUB_SHA" \
            '.ref == $ref and .after == $commit and .deleted == false and .forced == false' \
            "$GITHUB_EVENT_PATH" >/dev/null
        on_first_parent "$head" "$(git rev-parse "$base_tag^{commit}")"
        expected="$core-dev.2+$head"
    else
        local pr_number event_target event_source merge_parents fork
        pr_number=$(jq -er '.number' "$GITHUB_EVENT_PATH")
        event_target=$(jq -er '.pull_request.base.sha' "$GITHUB_EVENT_PATH")
        event_source=$(jq -er '.pull_request.head.sha' "$GITHUB_EVENT_PATH")
        [[ $GITHUB_EVENT_NAME == pull_request && $GITHUB_REF == "refs/pull/$pr_number/merge" ]]
        [[ $GITHUB_BASE_REF == main && $GITHUB_HEAD_REF == codex/ci-context-source && $target == "$event_target" ]]
        jq -e '.pull_request.base.ref == "main" and .pull_request.head.ref == "codex/ci-context-source"' \
            "$GITHUB_EVENT_PATH" >/dev/null
        printf '%s\n' "pr_number=$pr_number" "target_ref=$GITHUB_BASE_REF" "event_target=$event_target" \
            "source_ref=$GITHUB_HEAD_REF" "event_source=$event_source" "event_merge=$GITHUB_SHA"
        if [[ $mode == pr-merge ]]; then
            [[ $head == "$GITHUB_SHA" ]]
            merge_parents=$(git show -s --format=%P HEAD)
            [[ $merge_parents == "$event_target $event_source" ]]
            printf 'merge_parents=%s\n' "$merge_parents"
        else
            [[ $mode == pr-source && $head == "$event_source" && $TAKT_GITHUB_PR_HEAD_SHA == "$event_source" ]]
            [[ $GITHUB_SHA != "$head" ]]
            fork=$(git merge-base --all "$target" HEAD)
            [[ $fork =~ ^[0-9a-f]{40}$ && $fork != "$target" && $fork != "$head" ]]
            on_first_parent "$target" "$fork"
            on_first_parent HEAD "$fork"
            printf 'source_opt_in=%s\nfork_sha=%s\n' "$TAKT_GITHUB_PR_HEAD_SHA" "$fork"
            printf 'target_first_parent_path=%s\nsource_first_parent_path=%s\n' \
                "$(git rev-list --first-parent "$target" | paste -sd ',' -)" \
                "$(git rev-list --first-parent HEAD | paste -sd ',' -)"
        fi
        expected="$core-dev.pr.$pr_number+$head"
    fi

    proof=.gradle/context-evidence
    mkdir -p "$proof"
    dirty_control=
    snapshot > "$proof/before"
    # shellcheck disable=SC2329
    finish_probe() {
        local status=$?
        if [[ -n $dirty_control ]]; then
            rm -- "$dirty_control"
        fi
        snapshot > "$proof/after"
        if cmp "$proof/before" "$proof/after"; then
            echo 'Git refs, HEAD and worktree status unchanged'
        else
            status=1
        fi
        exit "$status"
    }
    trap finish_probe EXIT

    printf 'expected_version=%s\n' "$expected"
    version_probe "$expected" 'Configuration cache entry stored.' "$proof/cache-store.log"
    version_probe "$expected" 'Reusing configuration cache.' "$proof/cache-reuse.log"
    if [[ $mode != push ]]; then
        local final_inputs=("-PfinalCommit=$head" -PfinalLine=main "-PfinalVersion=$core")
        assert_pr_rejected "$proof/pr-can-release.log" canRelease
        assert_pr_rejected "$proof/pr-build-final.log" "${final_inputs[@]}" help
        release_control "$head" "$proof" "${final_inputs[@]}"
    fi
    test ! -e .dogfood-cache-control
    dirty_control=.dogfood-cache-control
    echo 'Controlled cache input' > "$dirty_control"
    version_probe "${expected%+*}.uncommitted+$head" \
        'Configuration cache entry stored.' "$proof/cache-invalidation.log"
    grep -Fq "configuration cache cannot be reused because output of the external process 'git' has changed." \
        "$proof/cache-invalidation.log"
)

if [[ $mode == push ]]; then
    mkdir -p "$detached_fixture/.gradle"
    cp -R "$maven" "$detached_fixture/.gradle/"
    probe . refs/heads/main
    probe "$detached_fixture" ''
else
    probe . ''
fi
