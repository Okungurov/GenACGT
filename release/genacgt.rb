# The cask, the second way in (Casks/genacgt.rb in the tap okungurov/homebrew-genacgt). The formula (genacgt-formula.rb)
# is the README's: what a cask downloads is quarantined and needs Open Anyway (caveats below).
# For each release: build (./build.sh), zip GenACGT.app with `ditto -c -k --norsrc --noextattr --keepParent` (no ._ files), put the zip on the GitHub
# release, and set version and sha256 (`shasum -a 256 GenACGT-<version>.zip`); the version is Info.plist.in's.
cask "genacgt" do
  version "26.3"
  sha256 "bdc808d69760a011a88316d4294e7b8bbaa34632c7c121a12b1a6fd7b494fcce"

  url "https://github.com/Okungurov/GenACGT/releases/download/#{version}/GenACGT-#{version}.zip"
  name "GenACGT"
  desc "Reads a whole-genome kit and answers from it, on this Mac"
  homepage "https://github.com/Okungurov/GenACGT"

  depends_on macos: ">= :tahoe"
  depends_on arch: :arm64

  app "GenACGT.app"

  caveats <<~EOS
    GenACGT is signed ad hoc, not with an Apple Developer ID, so macOS refuses it the first time it opens.
    Open it once, choose Done, then System Settings > Privacy & Security > Open Anyway beside GenACGT.
    Or: xattr -dr com.apple.quarantine #{appdir}/GenACGT.app
    Each upgrade asks once more. Before `brew uninstall`, use GenACGT > Uninstall GenACGT… to remove its data.
  EOS

  # The same places as GenACGT's own Uninstall (Kit AppFootprint).
  # Uninstall from inside the app is the full one: it also forgets the privacy permissions and leaves the kits' files alone.
  zap trash: [
    "~/Library/Application Support/GenACGT",
    "~/Library/Caches/com.apple.python/Users/*/Library/Application Support/GenACGT",
    "~/Library/Caches/com.genacgt.app",
    "~/Library/Cookies/com.genacgt.app.binarycookies",
    "~/Library/HTTPStorages/com.genacgt.app",
    "~/Library/HTTPStorages/com.genacgt.app.binarycookies",
    "~/Library/Preferences/com.genacgt.app.plist",
    "~/Library/Saved Application State/com.genacgt.app.savedState",
    "~/Library/WebKit/com.genacgt.app",
  ]
end
