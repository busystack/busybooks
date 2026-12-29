"""Stage the iPad WebKit probes in a fresh export of this Flutter checkout."""

import argparse
import shutil
import subprocess
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("compatibility", "reader", "observations"))
    parser.add_argument("destination", type=Path, help="new directory outside the checkout")
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[2]
    dest = args.destination.resolve()
    if dest == source or source in dest.parents:
        parser.error("Choose a new directory outside the checkout")
    dest.mkdir()
    # Tracked inputs only. Never export signing overrides, work products or profiles.
    paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=source)
    for name in paths.decode().split("\0"):
        if name:
            target = dest / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source / name, target, follow_symlinks=False)

    project = dest
    tools = project / "tools/ipados"
    assets = project / "assets/reader"
    if args.mode == "compatibility":
        delegate = project / "ios/Runner/AppDelegate.swift"
        anchor = "GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)"
        registration = (
            '\n    engineBridge.pluginRegistry.registrar(forPlugin: "Compatibility")!'
            '.register(CompatibilityFactory(), withId: "compatibility")'
        )
        text = delegate.read_text()
        if text.count(anchor) != 1:
            raise ValueError("Unexpected implicit engine registration")
        delegate.write_text(text.replace(anchor, anchor + registration) +
                            "\n" + (tools / "Compatibility.swift").read_text())
        for name in ("compatibility.js", "capabilities.html"):
            shutil.copy2(tools / name, assets / name)
        shutil.copy2(tools / "compatibility.dart", project / "lib/main.dart")
        return

    if args.mode == "observations":
        with (assets / "bootstrap.js").open("a") as out:
            out.write("\n" + (tools / "observations.js").read_text())

    fixtures = dest / "fixtures"
    (fixtures / "formats").mkdir(parents=True)
    for name in (
        "reflowable.epub", "fixed-layout.epub", "text.pdf", "image-only.pdf",
        "long.epub", "long.pdf", "mixed-pages.pdf", "damaged.pdf", "protected.epub",
        "formats/epub2.epub", "formats/epub2-dtbook.epub", "formats/representative.kepub.epub",
        "formats/fiction-utf8.fb2", "formats/fiction-utf16.fb2", "formats/fiction-cp1251.fb2",
        "formats/fiction.fbz", "formats/fiction.fb2.zip", "formats/comic-deflated.cbz",
        "formats/comic-stored.cbz", "formats/comic-long.cbz", "formats/comic-corrupt.cbz",
        "formats/comic-rar4-stored.cbr",
    ):
        shutil.copy2(project / "test/fixtures" / name, fixtures / name)


if __name__ == "__main__":
    main()
