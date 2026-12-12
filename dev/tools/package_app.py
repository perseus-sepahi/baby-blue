#!/usr/bin/env python3
"""Build the app around a pinned, prebuilt Splash runtime, sign it, and wrap it in a DMG.

Modified by the Baby Blue fork of Inco AI's Splash (Apache-2.0): the app's name, bundle ID,
copyright and update feed are the fork's (APP_NAME, BUNDLE_ID), Sparkle is off until the fork
has its own release key, and the runtime is copied from Inco's pinned release
(PINNED_RUNTIME) instead of being built from source."""

import argparse
import hashlib
import json
import tarfile
import urllib.request
import zipfile
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from dev.tools import package  # noqa: E402

# The app's name: the bundle's, its executable's, the disk image's volume. It
# matches Brand.name in app/Sources/Splash/Brand.swift. The bundle ID keeps the
# app's first name, Lagoon: a Mac keeps the app's settings, its Keychain items'
# access and the microphone permission by it, and updates find the app by it.
APP_NAME = "Baby Blue"
BUNDLE_ID = "io.github.perseus-sepahi.lagoon"
# The disk image's file, the same in every release, so that the website's link
# to the latest release's (…/releases/latest/download/Baby-Blue.dmg) never changes.
IMAGE_NAME = "Baby-Blue.dmg"
# The fork's repository, where its releases will be published.
FORK_REPOSITORY = "perseus-sepahi/baby-blue"
# Where the app is released: each release carries the app's disk image and the
# appcast that offers it (docs/package.md, Updates).
RELEASES = f"https://github.com/{FORK_REPOSITORY}/releases"
# The appcast the app checks for updates (Baby Blue): appcast.xml on the fork's
# `updates` branch, which each release replaces (dev/tools/release_baby_blue.sh),
# not the latest release's, which GitHub's latest link leaves out while
# releases are pre-releases. Lagoon 0.8.4–0.9.0, shipped before the rename,
# check the repository's first address, perseus-sepahi/lagoon, which GitHub
# sends on to this one.
APPCAST_URL = f"https://raw.githubusercontent.com/{FORK_REPOSITORY}/updates/appcast.xml"
# The release key's public half, as Sparkle's generate_keys prints it
# (docs/package.md, Updates): the app takes an update whose disk image the
# private half signed or, to replace a lost key, one signed with the app's
# Developer ID. Without it, the app checks for no update.
# The fork's own release key's public half (generate_keys --account
# lagoon-updates, 2026-12-09, the Keychain item keeping the app's first name);
# its private half is in the release maker's
# Keychain. The app takes an update only if that half signed it, so neither
# Inco's releases nor anyone else's can replace it.
SPARKLE_PUBLIC_KEY = "sG86Tb/YKzLeWnSMVsewYGQgXF3yEyh7kgAygLiJqOs="
# The Splash runtime the app bundles: Inco's release archive of it, which is
# downloaded once into dist/cache and checked against its SHA-256, or an
# already extracted copy of the same release given with --runtime.
PINNED_RUNTIME = {
    "version": "1.7.8",
    "url": "https://github.com/incoai/splash/releases/download/1.7.8/"
    "splash-1.7.8-arm64-macos26.tar.gz",
    "sha256": "6d92a0fdf7b4347e19290519750496b11f365ee4033ed5fdb457a72dc63fa1c2",
}
# The code Sparkle.framework holds besides its library, which installs an
# update: the installer and the app that shows its progress.
SPARKLE_HELPERS = ("Versions/B/Autoupdate", "Versions/B/Updater.app")
# The first four bytes of a Mach-O file: a 64- or 32-bit image in either byte
# order, or a universal one. The runtime's interpreter and engine have no
# extension, so its Mach-O files are found by content, not by name.
MACH_O_MAGICS = frozenset(
    bytes.fromhex(magic)
    for magic in (
        "cffaedfe",
        "cefaedfe",
        "feedfacf",
        "feedface",
        "cafebabe",
        "cafebabf",
    )
)
# OpenCode, the agent the app runs (Baby Blue): the release's archive, downloaded
# once into dist/cache and checked against its SHA-256, or the binary given
# with --opencode. It goes in Contents/Resources/opencode.
PINNED_OPENCODE = {
    "version": "2.5.0",
    "url": "https://github.com/anomalyco/opencode/releases/download/v2.5.0/"
    "opencode-darwin-arm64.zip",
    "sha256": "992307bd3be830513e7b4825865e2b73b26f246231aec5fe13f21f09297744e8",
}
# What OpenCode, a Bun program, needs under the hardened runtime: JavaScript
# compiles to code at run time.
OPENCODE_ENTITLEMENTS = ROOT / "dev/tools/opencode.entitlements"
# What the app itself needs under the hardened runtime: the microphone (Baby Blue).
APP_ENTITLEMENTS = ROOT / "dev/tools/baby-blue.entitlements"
# The app's own resources, the Chat's transcript page among them: the bundle
# SwiftPM builds beside the executable, which the app reads from
# Contents/Resources (Bundle.resources, app/Sources/Splash/WebPage.swift).
RESOURCE_BUNDLE = "Splash_Splash.bundle"
# Signing identifiers of the runtime's two programs, by their paths in the
# runtime; codesign names every other file after itself.
IDENTIFIERS = {
    "python/bin/python3": f"{BUNDLE_ID}.python",
    "engine/splash": f"{BUNDLE_ID}.engine",
}
# The disk image's signing identifier; codesign would name it after its file,
# which carries the version.
IMAGE_IDENTIFIER = f"{BUNDLE_ID}.dmg"


def short_version(version):
    """CFBundleShortVersionString for a release version: its x.y.z, which
    `git describe` suffixes (1.4.1-36-g6e9dfe3f), or None for a version that
    does not start with one."""
    match = re.fullmatch(r"(\d+\.\d+\.\d+)(-[A-Za-z0-9._-]+)?", version)
    return match and match[1]


def build_number(commit="HEAD"):
    """CFBundleVersion of a build of commit: the number of commits it has. It
    grows with every commit on main, so builds of one release version, as
    `git describe` names them, differ, and a later build has the larger number
    macOS and Sparkle prefer. A shallow clone counts only the commits it
    holds, a number below the releases', which Sparkle would never offer as
    an update, so it builds nothing."""

    def git(*arguments):
        return subprocess.run(
            ["git", *arguments], cwd=ROOT, check=True, capture_output=True, text=True
        ).stdout.strip()

    if git("rev-parse", "--is-shallow-repository") == "true":
        raise RuntimeError(
            "the checkout is a shallow clone, whose commit count, the app's build "
            "number (CFBundleVersion), is below the releases': git fetch --unshallow"
        )
    return git("rev-list", "--count", commit)


def info_plist(version, build, macos_min):
    """The app's Info.plist. Sparkle reads its keys: the appcast; once there is
    a release key, its public half and SUVerifyUpdateBeforeExtraction, for
    Sparkle to check a download's signature before it mounts the disk image,
    not after; and, left out, SUEnableAutomaticChecks, for Sparkle to ask on
    the second launch whether to check by itself."""
    sparkle = {"SUFeedURL": APPCAST_URL}
    if SPARKLE_PUBLIC_KEY:
        sparkle["SUPublicEDKey"] = SPARKLE_PUBLIC_KEY
        sparkle["SUVerifyUpdateBeforeExtraction"] = True
    return {
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleName": APP_NAME,
        "CFBundleDisplayName": APP_NAME,
        "CFBundleExecutable": APP_NAME,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": short_version(version),
        "CFBundleVersion": build,
        "CFBundleIconFile": "AppIcon",
        "CFBundleIconName": "AppIcon",
        "LSMinimumSystemVersion": macos_min,
        "LSApplicationCategoryType": "public.app-category.developer-tools",
        "NSHighResolutionCapable": True,
        # Baby Blue's dictation and Talk: macOS shows this as it asks for the microphone.
        "NSMicrophoneUsageDescription": f"{APP_NAME} listens only while you dictate or talk to it. "
        "What you say stays on this Mac.",
        # The app's chat, health and status requests go to its own server,
        # over plain HTTP on 127.0.0.1.
        "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
        "NSHumanReadableCopyright": f"Copyright © Inco AI. {APP_NAME} changes © 2026 its contributors.",
        **sparkle,
    }


def mach_o_files(root):
    """The Mach-O files under root, symbolic links aside."""
    found = []
    for path in sorted(root.rglob("*")):
        if path.is_file() and not path.is_symlink():
            with path.open("rb") as stream:
                if stream.read(4) in MACH_O_MAGICS:
                    found.append(path)
    return found


def build_products():
    """Build the app's executable, arm64 in release configuration, and return
    the folder that holds it and the Sparkle.framework it links."""
    command = [
        "swift",
        "build",
        "-c",
        "release",
        "--arch",
        "arm64",
        "--package-path",
        str(ROOT / "app"),
        "--product",
        "Splash",
    ]
    subprocess.run(command, check=True)
    products = subprocess.run(
        [*command, "--show-bin-path"], check=True, capture_output=True, text=True
    ).stdout.strip()
    return Path(products)


def compile_icon(resources, macos_min):
    """Compile app/AppIcon.icon, an Icon Composer icon, into resources: the
    Assets.car macOS 26 draws it from, with its dark, tinted and clear
    appearances, and AppIcon.icns for older readers of CFBundleIconFile.
    actool prints its errors only on stdout, in a property list, and can
    exit 0 having written neither file, as when --app-icon does not name
    the .icon."""
    with tempfile.TemporaryDirectory() as temporary:
        compiled = subprocess.run(
            ["xcrun", "actool", str(ROOT / "app/AppIcon.icon")]
            + ["--compile", str(resources), "--platform", "macosx"]
            + ["--minimum-deployment-target", macos_min, "--app-icon", "AppIcon"]
            + ["--output-partial-info-plist", str(Path(temporary) / "icon.plist")],
            stdout=subprocess.PIPE,
        )
    results = plistlib.loads(compiled.stdout) if compiled.stdout else {}
    errors = results.get("com.apple.actool.errors", [])
    if errors:
        raise RuntimeError(
            "actool: " + "; ".join(error["description"] for error in errors)
        )
    compiled.check_returncode()
    for name in ("Assets.car", "AppIcon.icns"):
        if not (resources / name).is_file():
            raise RuntimeError(f"actool wrote no {name} into {resources}")


def copy_resources(products, resources):
    """Copy the app's resource bundle, which SwiftPM built into products, into
    resources: a bundle at the .app's root would leave it unsealed. FluidAudio's
    resource bundles go beside it, where their Bundle.module looks (Baby Blue)."""
    shutil.copytree(
        products / RESOURCE_BUNDLE, resources / RESOURCE_BUNDLE, symlinks=True
    )
    for bundle in sorted(products.glob("FluidAudio_*.bundle")):
        shutil.copytree(bundle, resources / bundle.name, symlinks=True)


def add_sparkle(frameworks, framework):
    """Copy Sparkle.framework into frameworks with ditto, which keeps the links
    a framework's layout is made of, without its XPC services: only a
    sandboxed app needs them, and Splash is not one."""
    frameworks.mkdir()
    copy = frameworks / framework.name
    subprocess.run(["ditto", str(framework), str(copy)], check=True)
    shutil.rmtree(copy / "Versions/B/XPCServices")
    (copy / "XPCServices").unlink()


def release_version(runtime):
    """The version a packaged runtime tree's release.json names."""
    return json.loads((runtime / "release.json").read_text())["version"]


def fetch_runtime(cache):
    """The pinned runtime's release archive, downloaded into cache once and
    checked against its SHA-256 every time it is used."""
    archive = cache / PINNED_RUNTIME["url"].rsplit("/", 1)[1]
    if not archive.is_file():
        cache.mkdir(parents=True, exist_ok=True)
        partial = archive.with_suffix(".partial")
        with urllib.request.urlopen(PINNED_RUNTIME["url"]) as response, partial.open("wb") as out:
            shutil.copyfileobj(response, out)
        partial.replace(archive)
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    found = digest.hexdigest()
    if found != PINNED_RUNTIME["sha256"]:
        raise RuntimeError(f"{archive} has SHA-256 {found}, not the pinned {PINNED_RUNTIME['sha256']}")
    return archive


def sha256_of(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def copy_opencode(destination, binary=None, cache=None):
    """Put OpenCode into destination/opencode: binary where given, else the
    pinned release's, downloaded once into cache and checked; then check
    that it runs and is the pinned version."""
    destination.mkdir(parents=True, exist_ok=True)
    target = destination / "opencode"
    if binary is None:
        archive = cache / PINNED_OPENCODE["url"].rsplit("/", 1)[1]
        if not archive.is_file():
            cache.mkdir(parents=True, exist_ok=True)
            partial = archive.with_suffix(".partial")
            with urllib.request.urlopen(PINNED_OPENCODE["url"]) as response, partial.open("wb") as out:
                shutil.copyfileobj(response, out)
            partial.replace(archive)
        found = sha256_of(archive)
        if found != PINNED_OPENCODE["sha256"]:
            raise RuntimeError(f"{archive} has SHA-256 {found}, not the pinned {PINNED_OPENCODE['sha256']}")
        with zipfile.ZipFile(archive) as bundle, bundle.open("opencode") as source, target.open("wb") as out:
            shutil.copyfileobj(source, out)
    else:
        shutil.copy2(binary, target)
    target.chmod(0o755)
    printed = subprocess.run([str(target), "--version"], check=True, capture_output=True, text=True).stdout
    # It prints "opencode v2.5.0".
    version = printed.split()[-1].lstrip("v") if printed.split() else ""
    if version != PINNED_OPENCODE["version"]:
        raise RuntimeError(f"OpenCode is {version}, not the pinned {PINNED_OPENCODE['version']}")


def copy_runtime(destination, source=None, cache=None):
    """Put the pinned runtime into destination: from source, an extracted
    packaged tree of the pinned version, or else from the release archive
    fetch_runtime checks."""
    if source is None:
        with tarfile.open(fetch_runtime(cache)) as archive:
            # The archive is the pinned one, checked above; the "tar" filter
            # still refuses absolute paths and links out of destination.
            archive.extractall(destination, filter="tar")
        # The archive holds the tree in one top folder.
        entries = list(destination.iterdir())
        if len(entries) == 1 and entries[0].is_dir() and not (destination / "release.json").exists():
            top = entries[0]
            for entry in top.iterdir():
                entry.rename(destination / entry.name)
            top.rmdir()
    else:
        shutil.copytree(source, destination, symlinks=True, dirs_exist_ok=True)
    # Splash's license and notices travel with its runtime; Homebrew's copy
    # keeps the license beside libexec rather than in it.
    for name in package.LICENSE_FILES:
        if not (destination / name).exists():
            shutil.copy2(ROOT / name, destination / name)
    version = release_version(destination)
    if version != PINNED_RUNTIME["version"]:
        raise RuntimeError(f"the runtime is {version}, not the pinned {PINNED_RUNTIME['version']}")


# The notices and licenses of what the app ships, in the order its
# Acknowledgements window shows them (Baby Blue).
ACKNOWLEDGEMENTS = (
    ("Baby Blue", "NOTICE"),
    ("Splash, by Inco AI (Apache License 2.0)", "LICENSE"),
    ("Third-party code in Splash's runtime", "THIRD_PARTY_NOTICES"),
    ("OpenCode (MIT)", "dev/licenses/opencode-LICENSE"),
    ("Sparkle (MIT)", "dev/licenses/sparkle-LICENSE"),
    ("SwiftTerm (MIT)", "dev/licenses/swiftterm-LICENSE"),
    ("FluidAudio (Apache License 2.0)", "dev/licenses/fluidaudio-LICENSE"),
    ("KaTeX (MIT), which draws math in the Chat", "dev/licenses/katex-LICENSE"),
    ("text-processing-rs, in FluidAudio (Apache License 2.0)", "dev/licenses/text-processing-rs-LICENSE"),
    ("Voice models", "dev/licenses/voice-models-NOTICE"),
)


def write_acknowledgements(resources):
    """Write Acknowledgements.txt into resources: each notice and license under
    its heading."""
    parts = []
    for title, path in ACKNOWLEDGEMENTS:
        text = (ROOT / path).read_text().strip()
        parts.append(f"{title}\n{'=' * len(title)}\n\n{text}\n")
    (resources / "Acknowledgements.txt").write_text("\n\n".join(parts))


def assemble(app, products, version, macos_min, runtime_source=None, cache=None, opencode=None):
    """Lay out app: the executable, Sparkle.framework in Frameworks, where the
    executable's rpath finds it (app/Package.swift), Info.plist, the icon, the
    app's resource bundle and, in Resources/splash, the pinned runtime
    copy_runtime puts there, whose layout install/paths.py resolves."""
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    shutil.copy2(products / "Splash", contents / "MacOS" / APP_NAME)
    add_sparkle(contents / "Frameworks", products / "Sparkle.framework")
    with (contents / "Info.plist").open("wb") as stream:
        plistlib.dump(info_plist(version, build_number(), macos_min), stream)
    runtime = contents / "Resources/splash"
    runtime.mkdir(parents=True)
    copy_resources(products, contents / "Resources")
    compile_icon(contents / "Resources", macos_min)
    copy_runtime(runtime, runtime_source, cache)
    copy_opencode(contents / "Resources/opencode", opencode, cache)
    write_acknowledgements(contents / "Resources")


def codesign_command(path, identity, *options):
    """The command that signs path ad hoc ("-") or with identity and the secure
    timestamp notarization requires."""
    timestamp = "--timestamp=none" if identity == "-" else "--timestamp"
    return ["codesign", "--force", "--sign", identity, timestamp, *options, str(path)]


def codesign(path, identity, *options):
    subprocess.run(codesign_command(path, identity, *options), check=True)


def sign(app, identity):
    """Sign every Mach-O file of app's runtime, Sparkle's code from the inside
    out, then app, and verify them; return the number of runtime files signed.

    codesign --deep signs and checks only the code a bundle nests where code
    belongs, not the runtime's files in Resources, so each is signed on its
    own. The hardened runtime's library validation loads only libraries signed
    by the process's own team, and an ad-hoc signature names none, so an
    ad-hoc build signs without it."""
    hardened = () if identity == "-" else ("--options", "runtime")
    runtime = app / "Contents/Resources/splash"
    identifiers = {
        (runtime / path).resolve(): identifier
        for path, identifier in IDENTIFIERS.items()
    }
    binaries = mach_o_files(runtime)
    for binary in binaries:
        identifier = identifiers.get(binary.resolve())
        named = ("--identifier", identifier) if identifier else ()
        codesign(binary, identity, *hardened, *named)
    # OpenCode, with the JIT its JavaScript engine needs under the hardened runtime.
    opencode = app / "Contents/Resources/opencode/opencode"
    if opencode.exists():
        entitlements = ("--entitlements", str(OPENCODE_ENTITLEMENTS)) if hardened else ()
        codesign(opencode, identity, *hardened, *entitlements, "--identifier", f"{BUNDLE_ID}.opencode")
    sparkle = app / "Contents/Frameworks/Sparkle.framework"
    for helper in SPARKLE_HELPERS:
        codesign(sparkle / helper, identity, *hardened)
    codesign(sparkle, identity, *hardened)
    app_entitlements = ("--entitlements", str(APP_ENTITLEMENTS)) if hardened else ()
    codesign(app, identity, *hardened, *app_entitlements)
    for binary in binaries:
        subprocess.run(["codesign", "--verify", "--strict", str(binary)], check=True)
    subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)],
        check=True,
    )
    return len(binaries)


def check_signed(app):
    """Run the signed runtime as the app does, its libraries loading under
    their new signatures, then check that it left the bundle sealed: a
    bytecode file written into it, beside the runtime's own, would break the
    seal."""
    runtime = app / "Contents/Resources/splash"
    bytecode = set(app.rglob("*.pyc"))
    subprocess.run(
        [str(runtime / "python/bin/python3"), "-I", "-B", "-c", package.SMOKE_IMPORTS],
        cwd=runtime,
        check=True,
    )
    subprocess.run([str(runtime / "engine/splash"), "device-check"], check=True)
    if set(app.rglob("*.pyc")) != bytecode:
        raise RuntimeError(f"{app} gained bytecode")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)


def build_image(app, image, identity):
    """Write image, a DMG of app beside a link to /Applications, compressed
    with LZFSE (ULFO), as Sparkle recommends, rather than LZMA (ULMO), which
    is slower to open, and signed with identity unless that is ad hoc."""
    with tempfile.TemporaryDirectory(
        prefix=".package-app-", dir=image.parent
    ) as temporary:
        folder = Path(temporary) / APP_NAME
        folder.mkdir()
        subprocess.run(["ditto", str(app), str(folder / app.name)], check=True)
        (folder / "Applications").symlink_to("/Applications")
        temporary_image = Path(temporary) / image.name
        subprocess.run(
            ["hdiutil", "create", "-volname", APP_NAME, "-srcfolder", str(folder)]
            + ["-format", "ULFO", str(temporary_image)],
            check=True,
        )
        if identity != "-":
            codesign(temporary_image, identity, "--identifier", IMAGE_IDENTIFIER)
        temporary_image.replace(image)


def build_app(dist, version, macos_min, identity, runtime_source=None, opencode=None):
    """Build dist/APP_NAME.app, signed with identity, and return it."""
    products = build_products()
    app = dist / f"{APP_NAME}.app"
    with tempfile.TemporaryDirectory(prefix=".package-app-", dir=dist) as temporary:
        bundle = Path(temporary) / app.name
        assemble(bundle, products, version, macos_min, runtime_source, ROOT / "dist/cache", opencode)
        signed = sign(bundle, identity)
        check_signed(bundle)
        if app.exists():
            shutil.rmtree(app)
        bundle.replace(app)
    print(f"Built {app}; signed it and the {signed} Mach-O files of its runtime.")
    return app


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "target",
        choices=("app", "dmg"),
        help=f"app builds dist/{APP_NAME}.app; dmg also wraps it in dist/{APP_NAME}-VERSION.dmg",
    )
    parser.add_argument(
        "--dist",
        type=Path,
        default=ROOT / "dist",
        metavar="DIR",
        help="where to build (dist by default); the download cache stays in dist/cache",
    )
    parser.add_argument(
        "--opencode",
        type=Path,
        metavar="BINARY",
        help="the pinned OpenCode binary to bundle; by default its release archive is downloaded and checked",
    )
    parser.add_argument(
        "--runtime",
        type=Path,
        metavar="DIR",
        help="an extracted copy of the pinned runtime release to bundle, such as "
        "Homebrew's libexec; by default its release archive is downloaded and checked",
    )
    parser.add_argument("--version", required=True)
    parser.add_argument("--macos-min", required=True, help="minimum macOS, e.g. 26.4")
    parser.add_argument(
        "--sign",
        default="-",
        metavar="IDENTITY",
        help="codesign identity, a Developer ID Application; ad hoc (-) by default",
    )
    args = parser.parse_args(argv)
    if not short_version(args.version):
        parser.error("release version must start with x.y.z, e.g. 1.4.1-36-g6e9dfe3f")
    dist = args.dist.resolve()
    dist.mkdir(parents=True, exist_ok=True)
    image = dist / IMAGE_NAME
    if args.target == "dmg" and image.exists():
        parser.error(f"release already exists: {image}")
    app = build_app(dist, args.version, args.macos_min, args.sign, args.runtime, args.opencode)
    if args.target == "app":
        return
    build_image(app, image, args.sign)
    print(
        f"Built {image}. It is not notarized and is for local testing only: on "
        f"another Mac, Gatekeeper blocks the {APP_NAME}.app copied from it until it is "
        "allowed with Open Anyway in System Settings › Privacy & Security, or "
        "its quarantine is removed with "
        f"xattr -dr com.apple.quarantine /Applications/{APP_NAME}.app. make "
        "release-app makes a release (docs/package.md, Releases)."
    )


if __name__ == "__main__":
    main()
