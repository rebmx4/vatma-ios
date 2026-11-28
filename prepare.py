import argparse
import hashlib
import json
import plistlib
import urllib.request
import zipfile
from pathlib import Path
from subprocess import run

SOURCE_REVISION = "58e322d7ae76c8a727aa58aedca8b59a17c60540"
SOURCE_SHA256 = "ce9dc33682e7a900c9dc8c11bb15277b3531136b618746d7f5d657c037a4443e"
SOURCE_URL = f"https://codeload.github.com/mraxeart-svg/BFA7Bridge/zip/{SOURCE_REVISION}"
ICON_SHA256 = "94f571a98cdf62af01a2d70ce9db162797c14862425f5849a617c7b5bcf038e8"
ICON_URL = (
    "https://raw.githubusercontent.com/rebmx4/vatma-ios/3a128e4e0bbab8e7218f6bccb7699a15653f0e34/"
    "BrowserResources/Assets.xcassets/AppIcon.appiconset/icon-ios-marketing-1024%401x.png"
)
BUNDLE_ID = "ru.atma.app"
TEAM_ID = "GR3WB4Z646"
DISPLAY_NAME = "Гагарка"
HOTSPOT_ENTITLEMENT = "com.apple.developer.networking.HotspotConfiguration"
PACKAGING_DIR = Path(__file__).resolve().parent
GAGARKA_SOURCES = ("GagarkaConnection.swift", "GagarkaHome.swift")


def verified_bytes(path, url, expected_hash):
    if path:
        data = path.read_bytes()
    else:
        with urllib.request.urlopen(url, timeout=30) as response:
            data = response.read()
    if hashlib.sha256(data).hexdigest() != expected_hash:
        raise ValueError(f"SHA-256 mismatch for {url}")
    return data


def replace(project, old, new, count=1):
    if project.count(old) != count:
        raise ValueError(f"Unexpected Xcode project layout near {old!r}")
    return project.replace(old, new)


def configure_project(project):
    settings = (
        f"PRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_ID};\n"
        f"\t\t\t\tDEVELOPMENT_TEAM = {TEAM_ID};\n"
        "\t\t\t\tCODE_SIGN_STYLE = Automatic;\n"
        "\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;\n"
        "\t\t\t\tCURRENT_PROJECT_VERSION = 16;\n"
        "\t\t\t\tMARKETING_VERSION = 1.0.0;"
    )
    project = replace(project, "PRODUCT_BUNDLE_IDENTIFIER = com.mraxeart.BFA7Bridge;", settings, 2)
    project = replace(project, "\t\t\t\tCODE_SIGNING_ALLOWED = NO;\n", "", 4)
    project = replace(project, "\t\t\t\tCODE_SIGNING_REQUIRED = NO;\n", "", 4)

    resources = [
        ("Assets.xcassets", "folder.assetcatalog", "Resources"),
        ("PrivacyInfo.xcprivacy", "text.xml", "Resources"),
    ]
    return add_project_files(project, resources, start=0)


def add_project_files(project, files, start):
    for index, (name, file_type, phase) in enumerate(files, start=start):
        build_id = f"AA00000000000000000000B{index * 2 + 1}"
        reference_id = f"AA00000000000000000000B{index * 2 + 2}"
        build_line = (
            f"\t\t{build_id} /* {name} in {phase} */ = {{isa = PBXBuildFile; "
            f"fileRef = {reference_id} /* {name} */; }};\n"
        )
        ref_line = (
            f"\t\t{reference_id} /* {name} */ = {{isa = PBXFileReference; "
            f'lastKnownFileType = {file_type}; path = {name}; sourceTree = "<group>"; }};\n'
        )
        for section, line in (("PBXBuildFile", build_line), ("PBXFileReference", ref_line)):
            end = f"/* End {section} section */"
            project = replace(project, end, line + end)
        group_anchor = "\t\t\t\tAA0000000000000000000024 /* Info.plist */,"
        project = replace(project, group_anchor, f"\t\t\t\t{reference_id} /* {name} */,\n{group_anchor}")
        phase_start, phase_end = (
            project.index(f"/* Begin PBX{phase}BuildPhase section */"),
            project.index(f"/* End PBX{phase}BuildPhase section */"),
        )
        build_phase = replace(
            project[phase_start:phase_end],
            "\t\t\tfiles = (\n",
            f"\t\t\tfiles = (\n\t\t\t\t{build_id} /* {name} in {phase} */,\n",
        )
        project = project[:phase_start] + build_phase + project[phase_end:]
    return project


def prepare(source_bytes, icon, output):
    import io

    prefix = f"BFA7Bridge-{SOURCE_REVISION}/"
    if output.exists():
        raise ValueError(f"Output already exists: {output}")
    with zipfile.ZipFile(io.BytesIO(source_bytes)) as upstream:
        read = lambda path: upstream.read(prefix + path)
        project_path = "BFA7Bridge.xcodeproj/project.pbxproj"
        project = configure_project(read(project_path).decode("utf-8"))
        plist = plistlib.loads(read("BFA7Bridge/Info.plist"))
        plist.update(
            CFBundleDisplayName=DISPLAY_NAME,
            CFBundleIdentifier="$(PRODUCT_BUNDLE_IDENTIFIER)",
            CFBundleShortVersionString="$(MARKETING_VERSION)",
            CFBundleVersion="$(CURRENT_PROJECT_VERSION)",
        )
        entitlements = read("BFA7Bridge/BFA7Bridge.entitlements")
        if plistlib.loads(entitlements) != {HOTSPOT_ENTITLEMENT: True}:
            raise ValueError("Unexpected upstream entitlements")
        shared_scheme = "xcshareddata/xcschemes"
        scheme = read(f"BFA7ImportTool15.xcodeproj/{shared_scheme}/BFA7ImportTool15.xcscheme")
        scheme = scheme.replace(b"BFA7ImportTool15", b"BFA7Bridge")
        scheme = scheme.replace(b"BB0000000000000000000060", b"AA0000000000000000000060")

        resources = output / "BFA7Bridge"
        assets = resources / "Assets.xcassets"
        app_icon = assets / "AppIcon.appiconset"
        app_icon.mkdir(parents=True)
        for item in upstream.infolist():
            relative = item.filename.removeprefix(prefix + "BFA7Bridge/")
            leaf = Path(relative)
            if len(leaf.parts) == 1 and leaf.suffix == ".swift":
                (resources / leaf.name).write_bytes(upstream.read(item))
        (resources / "BFA7Bridge.entitlements").write_bytes(entitlements)
        (resources / "Info.plist").write_bytes(plistlib.dumps(plist))
        manifest = dict(NSPrivacyAccessedAPITypes=[
            dict(NSPrivacyAccessedAPIType="NSPrivacyAccessedAPICategoryUserDefaults",
                 NSPrivacyAccessedAPITypeReasons=["CA92.1"]),
        ])
        (resources / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(manifest))
        info = {"author": "xcode", "version": 1}
        (assets / "Contents.json").write_text(json.dumps({"info": info}), encoding="utf-8")
        (app_icon / "AppIcon.png").write_bytes(icon)
        icon_set = {
            "images": [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
            "info": info,
        }
        (app_icon / "Contents.json").write_text(json.dumps(icon_set, indent=2) + "\n", encoding="utf-8")
        scheme_path = output / "BFA7Bridge.xcodeproj" / shared_scheme / "BFA7Bridge.xcscheme"
        scheme_path.parent.mkdir(parents=True)
        scheme_path.write_bytes(scheme)
        (output / project_path).write_text(project, encoding="utf-8", newline="\n")

    for name in ("diagnostics.patch", "gagarka.patch"):
        patch = (PACKAGING_DIR / name).read_bytes().replace(b"\r\n", b"\n")
        run(["git", "-c", "core.autocrlf=false", "apply", "--whitespace=error", "-"],
            input=patch, cwd=output, check=True)
    plist_path = resources / "Info.plist"
    plist = plistlib.loads(plist_path.read_bytes())
    plist.update(CFBundleName=DISPLAY_NAME, ITSAppUsesNonExemptEncryption=False)
    for key in plist:
        if key.endswith("UsageDescription") and isinstance(plist[key], str):
            plist[key] = plist[key].replace("BFA7 Bridge", DISPLAY_NAME)
    plist_path.write_bytes(plistlib.dumps(plist))

    project_file = output / project_path
    sources = [(name, "sourcecode.swift", "Sources") for name in GAGARKA_SOURCES]
    project = add_project_files(project_file.read_text(encoding="utf-8"), sources, start=2)
    project_file.write_text(project, encoding="utf-8", newline="\n")
    for name in GAGARKA_SOURCES:
        (resources / name).write_bytes((PACKAGING_DIR / "ios" / name).read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--icon", type=Path)
    args = parser.parse_args()
    prepare(
        verified_bytes(args.source, SOURCE_URL, SOURCE_SHA256),
        verified_bytes(args.icon, ICON_URL, ICON_SHA256),
        args.output,
    )
    print(f"Prepared {DISPLAY_NAME} for {BUNDLE_ID} from {SOURCE_REVISION}")
