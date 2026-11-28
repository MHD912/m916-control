#!/bin/bash
set -euo pipefail

if [[ "$#" -ne 2 ]]; then
    echo "Usage: $0 MHD912/REPOSITORY M916-Control-VERSION.dmg" >&2
    exit 2
fi
repository="$1"
image="$2"
[[ "$repository" =~ ^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$ ]] || { echo 'Expected a GitHub repository in MHD912/REPOSITORY form.' >&2; exit 2; }
filename=${image##*/}
[[ "$filename" =~ ^M916-Control-([0-9]+\.[0-9]+\.[0-9]+)\.dmg$ ]] || { echo 'Expected a versioned M916 Control DMG.' >&2; exit 2; }
version=${BASH_REMATCH[1]}
digest=$(shasum -a 256 < "$image")
digest=${digest%% *}

cat <<EOF
cask "m916-control" do
  version "$version"
  sha256 "$digest"

  url "https://github.com/$repository/releases/download/v#{version}/M916-Control-#{version}.dmg"
  name "M916 Control"
  desc "Configuration utility for the Redragon M916-PRO-4K mouse"
  homepage "https://github.com/$repository"

  depends_on macos: :sonoma

  app "M916 Control.app"

  uninstall quit: "local.m916.control"

  zap trash: [
    "~/Library/Application Support/M916 Control",
    "~/Library/Preferences/local.m916.control.plist",
    "~/Library/Saved Application State/local.m916.control.savedState",
  ]
end
EOF
