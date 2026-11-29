# typed: strict
# frozen_string_literal: true

cask "helmtray" do
  version "0.1.0"
  sha256 "b3101d44a1893f5b92753300af7465bab64750cc88f95205b4ac1033520235b2"

  url "https://github.com/krishnaGauss/Helmtray/releases/download/v#{version}/Helmtray-#{version}.dmg"
  name "Helmtray"
  desc "Menu bar app for Claude Code approvals, local servers, MCPs and worktrees"
  homepage "https://github.com/krishnaGauss/Helmtray"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"

  app "Helmtray.app"

  # Helmtray is ad-hoc signed, not notarized: drop the download quarantine so it opens normally.
  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/Helmtray.app"],
        writable_paths: ["Helmtray.app"],
        writable_base:  :appdir
  end

  uninstall quit: "com.helmtray.app"

  zap trash: [
    "~/Library/Application Support/Helmtray",
    "~/Library/Preferences/com.helmtray.app.plist",
  ]
end
