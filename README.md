# Takt tag qualification fixture

The fixture uses the pinned producer's Gradle 9.7.1 wrapper and bundled Groovy 4.0.32.
The producer compiles the candidate with Java 17. Run the fixture with a Java 17 or 21
launcher. For a cached local installation, set `DOGFOOD_GRADLE` to the Gradle 9.7.1
executable and `DOGFOOD_PRODUCER_OFFLINE=1` to resolve producer dependencies from
the local Gradle cache. The consumer always resolves offline through its file-based
Maven repository. The fixture tag `v1.2.0` is synthetic.
