# macOS releases

The GitHub Actions workflow runs `swift test`, builds a universal macOS app, and uploads a DMG and its SHA-256 checksum as the **m916-macos** build artifact. The DMG contains the app and an Applications shortcut. The same DMG is used for manual installs and the Homebrew cask.

## Build a DMG locally

```sh
./scripts/package-dmg.sh
```

The script reuses the universal release bundle in `dist/` when it exists. Otherwise it builds a temporary universal app. The DMG and checksum are written to `dist/release/`. To package a specific version, run `M916_APP_VERSION=1.0.0 ./scripts/build-app.sh` before packaging. Local builds are ad-hoc signed by default. To sign and notarize a local package, run the packaging script with `M916_SIGN_IDENTITY` set to a Developer ID Application identity and `M916_NOTARY_PROFILE` set to an existing `notarytool` keychain profile. `M916_SIGN_KEYCHAIN` is optional for both tools. [Apple’s distribution guide](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

## Publish on GitHub

Push a tag such as `v1.0.0` to trigger the release job. The tag determines the bundle version and the DMG filename. The workflow publishes a release when Developer ID signing and notarization succeed. With all signing secrets absent, it creates a draft with an ad-hoc signed DMG for testing. If only some secrets are present, it reports which are missing. Each tag has its own checksum and cask. Use a new version for changed public packages.

For signed public releases, add the following repository Actions secrets. The certificate export needs to include the private key.

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE_BASE64` | Base64-encoded Developer ID Application `.p12` export |
| `MACOS_CERTIFICATE_PASSWORD` | Password for the `.p12` export |
| `APPLE_ID` | Apple Account used for notarization |
| `APPLE_APP_PASSWORD` | App-specific password for that account |
| `APPLE_TEAM_ID` | Apple Developer Team ID |

The tag build imports the identity into a temporary keychain, signs the app and DMG, submits the DMG to Apple, staples the ticket, and computes the final checksum. [Apple’s Developer ID guide](https://developer.apple.com/developer-id/)

## Publish through Homebrew

Create two public GitHub repositories under the same account. Name the app repository `m916-control` and the tap repository `homebrew-m916`. The tap name makes its Homebrew shorthand `MHD912/m916`. Replace `MHD912` with the actual GitHub account in the README before publishing.

1. Create the empty `m916-control` repository on GitHub without a README, license, or gitignore. Commit the local project, add its URL as `origin`, and push `main`.
2. Create and push a new tag such as `v1.0.0`. In the app repository’s **Actions** tab, wait for the tagged build and release jobs to succeed.
3. In **Releases**, open the draft created by the workflow. Check that it contains the DMG, its `.sha256` file, and `m916-control.rb`, then publish the release. Without Apple signing secrets, the DMG is ad-hoc signed and unnotarized.
4. Create the public `homebrew-m916` repository, initializing it with a README. In that repository, create `Casks/m916-control.rb` and paste the complete contents of the `m916-control.rb` asset from the published release. Commit the file to the default branch. The generated cask contains the app repository URL and the DMG’s SHA-256 checksum.
5. On a Mac with Homebrew, install using `brew install --cask MHD912/m916/m916-control` and launch the app. For an unnotarized build, macOS may require approval in **System Settings → Privacy & Security** after the first launch attempt. Verify device detection as well.

For each later release, push a new version tag, publish its draft if applicable, and replace the tap’s cask with the newly generated release asset. [Homebrew’s tap guide](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap)

With `MHD912` replaced by the tap’s GitHub MHD912, users can then run:

```sh
brew install --cask MHD912/m916/m916-control
```

`brew uninstall --cask m916-control` removes the app. Adding `--zap` also removes local preferences, macros, and the backup folder. Copy any backups you intend to keep before using `--zap`. [Homebrew’s cask guide](https://docs.brew.sh/Cask-Cookbook)
