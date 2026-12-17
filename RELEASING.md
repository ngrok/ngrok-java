# Releasing ngrok-java

A release publishes every module (`ngrok-java`, `ngrok-java-17`, `ngrok-java-native` with its 9 platform jars, and `ngrok-jetty`) to Maven Central under `com.ngrok`. It also publishes them to GitHub Packages.

`main` accepts changes only through an approved pull request. So the version changes go through pull requests, and a person pushes the release tag.

## Steps

Replace `X.Y.Z` with the release version, and `X.Y.(Z+1)` with the next one.

1. **Set the release version.** On a branch from `main`, remove `-SNAPSHOT` from the version in every `pom.xml`:

   ```sh
   git grep -l 'X.Y.Z-SNAPSHOT' -- '*pom.xml' | xargs sed -i.bak 's/X\.Y\.Z-SNAPSHOT/X.Y.Z/g'
   find . -name 'pom.xml.bak' -delete
   ```

   Open a pull request and merge it.

2. **Tag the merge commit.** The tag name must be `vX.Y.Z`, because Release Perform checks out that tag:

   ```sh
   git fetch origin main
   git tag vX.Y.Z origin/main
   git push origin vX.Y.Z
   ```

   Make sure `origin/main` is the version commit from step 1 before you tag it.

3. **Run Release Perform.** Go to Actions → Release Perform → Run workflow. Run it from `main`, with `releaseVersion` set to `X.Y.Z` and `deploy` checked.

   The `deploy-central` job waits for approval from a member of `@ngrok/agent`, because it runs in the `maven-central` environment. That environment accepts runs from protected branches only, so a run from any other branch fails at `deploy-central`.

4. **Publish from the Central Portal.** The workflow uploads and validates the bundle, but it does not publish it. Sign in at https://central.sonatype.com as `ngrok_publisher`, with the username and password from 1Password. Open Publishing Settings → Deployments, and check that the deployment is `VALIDATED` and lists every module. Then click Publish.

   A version on Maven Central cannot be deleted or replaced. If the deployment looks wrong, drop it in the Portal, fix the problem, and run step 3 again.

5. **Set the next development version.** On a branch from `main`, change `X.Y.Z` to `X.Y.(Z+1)-SNAPSHOT` in every `pom.xml`. Open a pull request and merge it.

## Test the build without publishing

Run Release Perform from any branch with `deploy` unchecked. It builds all 9 native jars and skips both deploy jobs. The tag `vX.Y.Z` must exist, because the build checks it out.

## Credentials

Release Perform reads these secrets from the `maven-central` environment:

| Secret | What it holds |
|---|---|
| `CENTRAL_TOKEN_USERNAME`, `CENTRAL_TOKEN_PASSWORD` | A Central Portal user token for the shared `ngrok_publisher` account (`publisher@ngrok.com`) |
| `CENTRAL_GPG_PRIVATE_KEY`, `CENTRAL_GPG_PASSPHRASE` | The release signing key, fingerprint `23E383B3A0DDF94647448045A3EABAA8D6C09712`, user ID `ngrok Release Signing <publisher@ngrok.com>` |

The originals, and their expiry dates, are in the 1Password vault "ngrok Publisher accounts".

If the token expires, sign in to the Portal as `ngrok_publisher`, create a new user token, and replace both token secrets.

If the signing key expires, extend it. Do not make a new key. Import the private key from 1Password into a temporary `GNUPGHOME`, then:

```sh
gpg --quick-set-expire 23E383B3A0DDF94647448045A3EABAA8D6C09712 2y
gpg --keyserver hkps://keyserver.ubuntu.com --send-keys 23E383B3A0DDF94647448045A3EABAA8D6C09712
gpg --armor --export-secret-keys 23E383B3A0DDF94647448045A3EABAA8D6C09712
```

Save the exported key in 1Password and in `CENTRAL_GPG_PRIVATE_KEY`.
