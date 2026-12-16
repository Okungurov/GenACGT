# The cask, the way in (Casks/genacgt.rb in the tap okungurov/homebrew-genacgt; 9 December 2026: one command puts
# GenACGT in Applications, and its postflight takes off the quarantine mark, so it opens at once). The formula
# (genacgt-formula.rb) stays for those who installed it.
# For each release: build (./build.sh), zip GenACGT.app with `ditto -c -k --norsrc --noextattr --keepParent` (no ._ files), put the zip on the GitHub
# release, and set version and sha256 (`shasum -a 256 GenACGT-<version>.zip`); the version is Info.plist.in's.
cask "genacgt" do
  version "26.4.1"
  sha256 "83d7c89b92c72f2459e21419be88eb9f6c01a48fa97960884d8469b364926c37"

  url "https://github.com/Okungurov/GenACGT/releases/download/#{version}/GenACGT-#{version}.zip"
  name "GenACGT"
  desc "Reads a whole-genome kit and answers from it, on this Mac"
  homepage "https://github.com/Okungurov/GenACGT"

  depends_on macos: :tahoe
  depends_on arch: :arm64

  app "GenACGT.app"

  # GenACGT is signed ad hoc, not with an Apple Developer ID: with the quarantine mark Homebrew puts on what a cask
  # downloads, macOS would refuse it until Open Anyway, at every upgrade. The person asked for it by this command, so the
  # mark goes (9 December 2026: one command puts GenACGT in Applications and it opens at once).
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/GenACGT.app"]
  end

  caveats <<~EOS
    GenACGT is in Applications. It updates itself through Homebrew while nothing runs.
    Before `brew uninstall --cask genacgt`, use GenACGT > Uninstall GenACGT… to remove its data.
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
