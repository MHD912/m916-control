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

Create a public GitHub repository named `homebrew-m916` under the account that will maintain the tap. After a GitHub release is public, copy its generated `m916-control.rb` asset to `Casks/m916-control.rb` in the tap repository and commit it. Update that file from the release asset for each new version. The cask already includes the release URL and final DMG checksum. [Homebrew’s tap guide](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap)

With `OWNER` replaced by the tap’s GitHub owner, users can then run:

```sh
brew install --cask OWNER/m916/m916-control
```

`brew uninstall --cask m916-control` removes the app. Adding `--zap` also removes local preferences, macros, and the backup folder. Copy any backups you intend to keep before using `--zap`. [Homebrew’s cask guide](https://docs.brew.sh/Cask-Cookbook)
