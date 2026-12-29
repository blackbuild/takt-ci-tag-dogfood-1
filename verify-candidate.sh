#!/usr/bin/env bash
set -euo pipefail

producer=$(cd "$1" && pwd)
fixture=$(pwd)
gradle="$producer/gradlew"
read -r base candidate tree bundle_digest < candidate.manifest
printf 'CANDIDATE_COMMIT=%s CANDIDATE_TREE=%s SOURCE_BUNDLE_SHA256=%s\n' "$candidate" "$tree" "$bundle_digest"
test "$(git -C "$producer" rev-parse HEAD)" = "$base"
printf '%s  %s\n' "$bundle_digest" candidate.bundle | sha256sum --check
git -C "$producer" bundle verify "$fixture/candidate.bundle"
git -C "$producer" branch main "$base"
git -C "$producer" fetch --no-tags "$fixture/candidate.bundle"     refs/heads/codex/pr-feature-target-1:refs/heads/codex/takt-witness-candidate
git -C "$producer" switch codex/takt-witness-candidate
test "$(git -C "$producer" rev-parse HEAD)" = "$candidate"
test "$(git -C "$producer" rev-parse HEAD^{tree})" = "$tree"
test -z "$(git -C "$producer" status --porcelain=v1)"
"$gradle" --version
"$gradle" -p "$producer" --no-daemon --console=plain     -Porg.gradle.java.installations.fromEnv=JAVA_HOME_17_X64,JAVA_HOME_21_X64     :takt-version:check :takt-version:validatePlugins :takt-ide:check :takt-ide:validatePlugins

artifacts="$producer/takt-version/build"
poms="$artifacts/publications"
version=$(sed -n 's/^  <version>\([^<]*\)<\/version>$/\1/p' "$poms/pluginMaven/pom-default.xml")
test -n "$version"
export WITNESS_PLUGIN_VERSION="$version"
export WITNESS_MAVEN="$RUNNER_TEMP/takt-native-witness-maven"
marker=com.blackbuild.takt.version.gradle.plugin
impl_dir="$WITNESS_MAVEN/com/blackbuild/takt/takt-version/$version"
marker_dir="$WITNESS_MAVEN/com/blackbuild/takt/version/$marker/$version"
mkdir -p "$impl_dir" "$marker_dir"
jar="$impl_dir/takt-version-$version.jar"
cp "$artifacts/libs/takt-version-$version.jar" "$jar"
cp "$poms/pluginMaven/pom-default.xml" "$impl_dir/takt-version-$version.pom"
cp "$poms/projectVersionPluginMarkerMaven/pom-default.xml" "$marker_dir/$marker-$version.pom"
printf 'CANDIDATE_COORD=com.blackbuild.takt:takt-version:%s\n' "$version"
sha256sum "$jar"

id=$(jq -er '.number' "$GITHUB_EVENT_PATH")
raw_ref=$(jq -er '.pull_request.base.ref' "$GITHUB_EVENT_PATH")
raw_target=$(jq -er '.pull_request.base.sha' "$GITHUB_EVENT_PATH")
upper_source=$(jq -er '.pull_request.head.sha' "$GITHUB_EVENT_PATH")
trunk=$(jq -er '.pull_request.stack.base.ref' "$GITHUB_EVENT_PATH")
position=$(jq -er '.pull_request.stack.position' "$GITHUB_EVENT_PATH")
size=$(jq -er '.pull_request.stack.size' "$GITHUB_EVENT_PATH")
[[ $GITHUB_REF == "refs/pull/$id/merge" && $GITHUB_BASE_REF == "$trunk" ]]
[[ $GITHUB_SHA == "$(git rev-parse HEAD)" && $(git rev-parse --is-shallow-repository) == false ]]
test "$size" = 4
case "$GITHUB_HEAD_REF:$position" in
    codex/takt-60-stack-witness-20261228/layer-3:3|codex/takt-60-stack-witness-20261228/layer-4:4) ;;
    *) exit 1 ;;
esac
test "$(git rev-parse HEAD^2)" = "$upper_source"
tracking_target=$(git rev-parse "refs/remotes/origin/$raw_ref")
if [[ $(git rev-parse HEAD^1) == "$raw_target" ]]; then
    form=direct
else
    form=cumulative
fi
printf 'EVENT_REF=%s EVENT_BASE_REF=%s EVENT_HEAD_REF=%s EVENT_SHA=%s RAW_TARGET=%s TRACKING_TARGET=%s POSITION=%s SIZE=%s FORM=%s\n' \
    "$GITHUB_REF" "$GITHUB_BASE_REF" "$GITHUB_HEAD_REF" "$GITHUB_SHA" "$raw_target" "$tracking_target" "$position" "$size" "$form"
git show --no-patch --format='CHECKOUT=%H PARENTS=%P TREE=%T' HEAD
mapfile -t checkout_path < <(git rev-list --max-count=5 --first-parent HEAD^1)
git show --no-patch --format='CHAIN_NODE=%H PARENTS=%P TREE=%T' "${checkout_path[@]}"

snapshot() {
    git for-each-ref --format='%(refname) %(objectname) %(symref)'
    git rev-parse HEAD
    git status --porcelain=v1
}
test -z "$(git status --porcelain=v1)"
snapshot > "$RUNNER_TEMP/takt-refs-before"
expected="0.1.0-dev.pr.$id+$GITHUB_SHA"
"$gradle" --offline --no-daemon --console=plain "-Ptakt.version.primaryBranch=$trunk"     --configuration-cache check verifyWitness printVersion | tee "$RUNNER_TEMP/takt-candidate-output"
grep -Fx "ROOT_VERSION=$expected" "$RUNNER_TEMP/takt-candidate-output"
grep -Fx "CHILD_VERSION=$expected" "$RUNNER_TEMP/takt-candidate-output"
grep -Fx "$expected" "$RUNNER_TEMP/takt-candidate-output"
resolved=$(sed -n 's/^RESOLVED_JAR=//p' "$RUNNER_TEMP/takt-candidate-output")
cmp "$jar" "$resolved"
printf 'RESOLVED_JAR_SHA256='
sha256sum "$resolved"
snapshot > "$RUNNER_TEMP/takt-refs-after"
cmp "$RUNNER_TEMP/takt-refs-before" "$RUNNER_TEMP/takt-refs-after"
