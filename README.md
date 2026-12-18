# spark-crd-java

Java models generated from the Kubeflow Spark Operator custom resource definitions, for use with the Kubernetes Java client.

## Build

The Maven build generates the models from the Spark Operator release selected by `spark-operator.version`. Generation requires Git, Bash, and Docker with its daemon running; it clones the matching Spark Operator tag and runs the CRD generator container.

Run `mvn clean verify` to generate the sources and build the project.

## GitHub Actions

Every push to any branch runs the shell script tests and `mvn clean verify` on GitHub Actions. To publish a release, open the **Build and release** workflow under the repository's **Actions** tab, choose **Run workflow**, and enable the `release` option. The release job runs only after the build succeeds.

Before enabling the release option, commit a non-`SNAPSHOT` version in `pom.xml` and configure these repository Actions secrets:

- `CENTRAL_USERNAME` and `CENTRAL_PASSWORD`: the username and password from a Sonatype Central Portal user token, used for the Maven `central` server entry.
- `GPG_PRIVATE_KEY`: the ASCII-armored private signing key.
- `GPG_PASSPHRASE`: the signing key's passphrase (leave it empty only if the key is unencrypted).

The release job imports the signing key and runs `mvn -Prelease clean deploy`; ordinary push builds do not receive publishing credentials.

## Publishing a release

Before publishing:

- Verify the `fr.rozanc.k8s` namespace in the Sonatype Central Portal.
- Keep the Central Portal user-token credentials in the `central` server entry in Maven `settings.xml`.
- Install GnuPG, configure the release signing key as its default key, and publish the key to a public key server so Central can verify signatures.
- Set the project version in `pom.xml` to a release version without the `-SNAPSHOT` suffix. The `release` profile rejects snapshot versions.
- Ensure Git, Bash, and Docker are available as required by the source-generation step.

Run a local preflight build first:

```shell
mvn -Prelease clean verify
```

This checks the release version, builds the main, sources, and Javadoc JARs, and signs the artifacts without uploading them. After reviewing the result, publish the release with:

```shell
mvn -Prelease clean deploy
```

The Central Publishing Maven Plugin uploads the signed artifacts using the `central` credentials, publishes automatically after validation, and waits for publication to complete. Maven Central release versions are immutable, so use a new version for each subsequent release.
