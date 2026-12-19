cask "textlens" do
  version "0.2.2"
  sha256 "34c2bc62602cf4eb9fdee023057a1bfcf206145435cff998893e3185b32fad57"

  url "https://github.com/MRZ07/TextLens/releases/download/v#{version}/TextLens-#{version}.zip"
  name "TextLens"
  desc "Copy on-screen text with local OCR"
  homepage "https://github.com/MRZ07/TextLens"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "TextLens.app"

  uninstall quit: "com.textlens.app"

  zap trash: [
    "~/Library/Application Support/TextLens",
    "~/Library/Preferences/com.textlens.app.plist",
    "~/Library/Saved Application State/com.textlens.app.savedState",
  ]
end
