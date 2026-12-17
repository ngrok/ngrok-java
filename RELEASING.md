# Releasing ngrok-java

A release publishes every module (`ngrok-java`, `ngrok-java-17`, `ngrok-java-native` with its 9 platform jars, and `ngrok-jetty`) to Maven Central under `com.ngrok`. It also publishes them to GitHub Packages.

`main` accepts changes only through an approved pull request. So the version changes go through pull requests, and a person pushes the release tag.

## Steps

Replace `X.Y.Z` with the release version, and `X.Y.(Z+1)` with the next one.

1. **Set the release version.** On a branch from `main`, change the version in every `pom.xml`, and set the SCM tag in the root `pom.xml` to the release tag. Set `old` to the version that the poms have now. That is normally `X.Y.Z-SNAPSHOT`:

   ```sh
   old=X.Y.Z-SNAPSHOT
   new=X.Y.Z
   git grep -l "<version>$old</version>" -- '*pom.xml' | xargs sed -i.bak "s|<version>$old</version>|<version>$new</version>|"
   sed -i.bak "s|<tag>.*</tag>|<tag>v$new</tag>|" pom.xml
   find . -name 'pom.xml.bak' -delete
   git grep -n "$old" -- '*pom.xml'
   ```

   The last command must print nothing. Open a pull request and merge it.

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

   A version on Maven Central cannot be deleted or replaced. If the deployment looks wrong, drop it in the Portal before you do anything else. What comes next depends on the cause:

   - **The cause is outside the code**, for example a secret or a Portal setting. Fix it and run step 3 again with the same version. Release Perform builds the same tagged commit again.
   - **The cause needs a code change.** Do not move the `vX.Y.Z` tag. Merge the fix, then release it as `X.Y.(Z+1)` from step 1. In step 1, set `old=X.Y.Z`, because the poms still have the failed version, and `new=X.Y.(Z+1)`. Release Perform always builds the commit that the tag points to, so a run of step 3 with the old version builds the old code.

   The `deploy-github` job does not wait for approval, so GitHub Packages can already hold `X.Y.Z` when you drop the Central deployment. GitHub Packages does not accept the same version twice, so a second run of step 3 with the same version fails at `deploy-github`. Delete that version from the package's page on GitHub first, or ignore the failure if only `deploy-central` needs to succeed.

5. **Set the next development version.** On a branch from `main`, run the commands from step 1 with `old=X.Y.Z` and `new=X.Y.(Z+1)-SNAPSHOT`. Then set the SCM tag back to `HEAD`:

   ```sh
   sed -i.bak "s|<tag>.*</tag>|<tag>HEAD</tag>|" pom.xml && rm pom.xml.bak
   ```

   Open a pull request and merge it.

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
