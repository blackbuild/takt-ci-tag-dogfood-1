# Takt tag qualification fixture

The fixture uses the pinned producer's Gradle 9.7.1 wrapper and bundled Groovy 4.0.32.
The producer compiles the candidate with Java 17. Run the fixture with a Java 17 or 21
launcher. For a cached local installation, set `DOGFOOD_GRADLE` to the Gradle 9.7.1
executable and `DOGFOOD_PRODUCER_OFFLINE=1` to resolve producer dependencies from
the local Gradle cache. The consumer always resolves offline through its file-based
Maven repository. The fixture tag `v1.2.0` is synthetic.

## GitHub context witnesses

The ordinary push on `main` exercises the same commit first in a named checkout and
then in an independent detached checkout with only direct tracking refs. The two
pull request workflows target `main` from `codex/ci-context-source` in this repository.
They use the generated merge ref and the source SHA from the same GitHub PR,
respectively. The source and target diverge after a common fixture commit.

Each probe uses the existing annotated `v1.2.0` as its lifecycle anchor. The next
core is `1.3.0`. The primary push is two ordinary first-parent commits after the
anchor, and a PR uses `1.3.0-dev.pr.<number>+<checked-out SHA>`. The scratch fixture
disables its requirement for a new RC tag, so a named control on the same commit
can pass both preflights without further release tags. The control clones the exact
fixture commit and runs with the GitHub signature unset. The actual event probe
keeps GitHub's inputs and uses Takt's default `auto` mode.
