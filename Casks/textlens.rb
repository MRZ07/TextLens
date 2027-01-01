cask "textlens" do
  version "0.2.3"
  sha256 "4b208dfa040590309fa226f33c9b5b6fcd0bde4afb50e836d3814da29ffbf8fa"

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
