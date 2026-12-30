# Homebrew formula for a personal tap.
#
# Repository layout:
#   github.com/markosiiak/homebrew-cutter/Formula/cutter.rb
#
# After creating a tag, replace the tag and the revision
# (full commit sha) below. Install with:
#   brew tap markosiiak/cutter
#   brew install markosiiak/cutter/cutter
class Cutter < Formula
  desc "Remove silence from videos using ffmpeg"
  homepage "https://github.com/markosiiak/cutter"
  url "https://github.com/markosiiak/cutter.git",
      tag:      "v0.1.0",
      revision: "REPLACE_WITH_COMMIT_SHA"
  license "MIT"
  head "https://github.com/markosiiak/cutter.git", branch: "main"

  depends_on "ffmpeg"
  depends_on "rust" => :build

  def install
    system "cargo", "install", *std_cargo_args
  end

  test do
    assert_match "cutter", shell_output("#{bin}/cutter --version")
  end
end
