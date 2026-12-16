# The formula, the way in (Formula/genacgt.rb in the tap okungurov/homebrew-genacgt). A formula, not a cask: Homebrew
# marks what a cask downloads as quarantined, so macOS refuses an app signed ad hoc until Open Anyway; what a formula
# installs carries no such mark and opens at once. For each release: the same zip and sha256 as the cask's, and
# version as in Info.plist.in. docs/M1_TEST.md section 4 tries it from a local tap before anything is published.
class Genacgt < Formula
  desc "Reads a whole-genome kit and answers from it, on this Mac"
  homepage "https://github.com/Okungurov/GenACGT"
  url "https://github.com/Okungurov/GenACGT/releases/download/26.4.1/GenACGT-26.4.1.zip", using: :nounzip
  version "26.4.1"
  sha256 "83d7c89b92c72f2459e21419be88eb9f6c01a48fa97960884d8469b364926c37"
  license "GPL-3.0-only"

  depends_on arch: :arm64
  depends_on :macos

  # The app is signed as a whole: Homebrew must not strip, relink, or rewrite anything inside it.
  skip_clean "GenACGT.app"

  def install
    # ditto, as the zip was made: it keeps the bundle's symlinks, modes, and signature. (Homebrew's own unzip would step
    # into the one folder the zip holds, GenACGT.app itself.)
    system "/usr/bin/ditto", "-x", "-k", cached_download, prefix
  end

  def caveats
    <<~EOS
      Open it: open #{opt_prefix}/GenACGT.app
      The first time it opens, GenACGT puts itself in Applications (Launchpad, Spotlight), and later it updates
      itself through Homebrew while nothing runs.
      Before `brew uninstall genacgt`, use GenACGT > Uninstall GenACGT… to remove the data it keeps.
    EOS
  end

  test do
    assert_predicate prefix/"GenACGT.app/Contents/MacOS/GenACGT", :executable?
    system "/usr/bin/codesign", "--verify", "--deep", "--strict", prefix/"GenACGT.app"
  end
end
