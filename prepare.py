import argparse
import hashlib
import json
import os
import plistlib
import struct
import urllib.request
import zipfile
from pathlib import Path
from subprocess import run

SOURCE_REVISION = "58e322d7ae76c8a727aa58aedca8b59a17c60540"
SOURCE_SHA256 = "ce9dc33682e7a900c9dc8c11bb15277b3531136b618746d7f5d657c037a4443e"
SOURCE_URL = f"https://codeload.github.com/mraxeart-svg/BFA7Bridge/zip/{SOURCE_REVISION}"
BUNDLE_ID = "ru.atma.gaga"
TEAM_ID = "GR3WB4Z646"
DISPLAY_NAME = "Гага"
HOTSPOT_ENTITLEMENT = "com.apple.developer.networking.HotspotConfiguration"
PACKAGING_DIR = Path(__file__).resolve().parent
APP_ICON = PACKAGING_DIR / "ios" / "AppIcon.png"
GAGARKA_SOURCES = ("GagarkaConnection.swift", "GagarkaHome.swift", "GagarkaDesign.swift", "GagarkaDashboard.swift",
                   "XiaomiWearProtocol.swift", "XiaomiGlassesSession.swift", "GagarkaQRCodeScanner.swift")
GAGARKA_DASHBOARD = "GagarkaDashboard.html"
META_CAMERA_SOURCES = ("GagarkaMetaCamera.swift", "GagarkaMetaCameraStartup.swift")
META_PACKAGE_URL = "https://github.com/meta/meta-wearables-dat-ios"
META_PACKAGE_VERSION = "1.0.1"  # Ray-Ban Meta firmware V128 is supported.
LEO_UPLOAD_TASK = f"{BUNDLE_ID}.leo.upload"
LEO_JOURNAL_SOURCES = ("GagarkaLeoJournal.swift", "GagarkaLeoNotesDelivery.swift",
                       "GagarkaLeoVoiceProcessing.swift", "GagarkaLeoUploadSchedule.swift", "GagarkaLeoSpectrum.swift",
                       "GagarkaLeoJournalStats.swift", "GagarkaLeoMediaCommand.swift", "GagarkaLeoMediaTest.swift",
                       "GagarkaLeoClipWriter.swift")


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


def read_app_icon(path):
    data = path.read_bytes()
    png_header = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
    rgb_1024 = struct.pack(">IIBB", 1024, 1024, 8, 2)
    if not data.startswith(png_header + rgb_1024):
        raise ValueError(f"{path} must be a 1024 by 1024 RGB PNG")
    return data


def configure_project(project):
    settings = (
        f"PRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_ID};\n"
        f"\t\t\t\tDEVELOPMENT_TEAM = {TEAM_ID};\n"
        "\t\t\t\tCODE_SIGN_STYLE = Automatic;\n"
        "\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;\n"
        "\t\t\t\tCURRENT_PROJECT_VERSION = 1;\n"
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


def configure_meta_project(project, leo_journal=False, meta_voice_test=False):
    project = project.replace(
        'IPHONEOS_DEPLOYMENT_TARGET = 17.0;',
        'IPHONEOS_DEPLOYMENT_TARGET = 17.2;\n'
        '\t\t\t\tLD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks");',
    )
    specs = [("FA0000000000000000000001", META_PACKAGE_URL, META_PACKAGE_VERSION, ("MWDATCore", "MWDATCamera"))]
    if leo_journal:
        flags = "-DGAGA_LEO_JOURNAL"
        if meta_voice_test:
            flags += " -DGAGA_META_VOICE_TEST"
        project = project.replace(
            'IPHONEOS_DEPLOYMENT_TARGET = 17.2;',
            'IPHONEOS_DEPLOYMENT_TARGET = 17.2;\n'
            f'\t\t\t\tOTHER_SWIFT_FLAGS = "$(inherited) {flags}";',
        )
    packages = []
    products = []
    framework_entries = []
    target_entries = []
    for package_id, url, version, names in specs:
        packages.append(f"\t\t{package_id} = {{isa = XCRemoteSwiftPackageReference; repositoryURL = \"{url}\"; "
                        f"requirement = {{kind = exactVersion; version = {version}; }}; }};\n")
        for name in names:
            index = 16 + 2 * len(products)
            product_id = f"FA00000000000000000000{index:02X}"
            build_id = f"FA00000000000000000000{index + 1:02X}"
            products.append(f"\t\t{product_id} = {{isa = XCSwiftPackageProductDependency; package = {package_id}; productName = {name}; }};\n")
            target_entries.append(f"\t\t\t\t{product_id},\n")
            framework_entries.append(f"\t\t\t\t{build_id},\n")
            anchor = "/* End PBXBuildFile section */"
            project = replace(project, anchor, f"\t\t{build_id} = {{isa = PBXBuildFile; productRef = {product_id}; }};\n{anchor}")
    sections = "/* Begin XCRemoteSwiftPackageReference section */\n" + "".join(packages)
    sections += "/* End XCRemoteSwiftPackageReference section */\n"
    sections += "/* Begin XCSwiftPackageProductDependency section */\n" + "".join(products)
    sections += "/* End XCSwiftPackageProductDependency section */\n"
    project = replace(project, "/* Begin XCBuildConfiguration section */", sections + "\n/* Begin XCBuildConfiguration section */")
    package_ids = ", ".join(spec[0] for spec in specs)
    project = replace(project, "\t\t\ttargets = (\n", f"\t\t\tpackageReferences = ({package_ids},);\n\t\t\ttargets = (\n")
    project = replace(project, "\t\t\tbuildRules = (\n",
                      "\t\t\tpackageProductDependencies = (\n" + "".join(target_entries) + "\t\t\t);\n\t\t\tbuildRules = (\n")
    start = project.index("/* Begin PBXFrameworksBuildPhase section */")
    end = project.index("/* End PBXFrameworksBuildPhase section */")
    phase = replace(project[start:end], "\t\t\tfiles = (\n", "\t\t\tfiles = (\n" + "".join(framework_entries))
    return project[:start] + phase + project[end:]


def configure_meta_app(plist, resources, meta_voice_test=False):
    scheme = "gaga-meta-dat"
    plist.setdefault("CFBundleURLTypes", []).append({
        "CFBundleURLName": f"{BUNDLE_ID}.MetaWearables", "CFBundleURLSchemes": [scheme],
    })
    plist["MWDAT"] = dict(AppLinkURLScheme=f"{scheme}://", MetaAppID="0", ClientToken="", TeamID=TEAM_ID)
    if meta_voice_test:
        app_id = os.environ.get("GAGA_META_BETA_APP_ID", "").strip()
        client_token = os.environ.get("GAGA_META_BETA_CLIENT_TOKEN", "").strip()
        if app_id or client_token:
            if not (app_id.isascii() and app_id.isdecimal() and int(app_id) > 0 and client_token):
                raise ValueError("The Meta voice test requires both beta configuration values.")
            plist["MWDAT"].update(MetaAppID=app_id, ClientToken=client_token)
    plist["UIBackgroundModes"] = list(dict.fromkeys(plist.get("UIBackgroundModes", []) + [
        "bluetooth-central", "bluetooth-peripheral",
    ]))
    plist["NSBonjourServices"] = list(dict.fromkeys(plist.get("NSBonjourServices", []) + ["_bonjour._tcp"]))
    plist["NSLocalNetworkUsageDescription"] = "Гага подключается к очкам по локальной сети для передачи видео."
    entitlements_file = resources / "BFA7Bridge.entitlements"
    entitlements = plistlib.loads(entitlements_file.read_bytes())
    entitlements["com.apple.developer.networking.wifi-info"] = True
    entitlements_file.write_bytes(plistlib.dumps(entitlements))

    app_file = resources / "BFA7BridgeApp.swift"
    app = app_file.read_text(encoding="utf-8")
    app = replace(app, ".onOpenURL { diagnostics.handlePairingLink($0) }", """.onOpenURL { url in
                    if url.scheme == "gaga-meta-dat" {
                        Task { await GagarkaMetaCamera.shared.handleCallback(url) }
                    } else {
                        diagnostics.handlePairingLink(url)
                    }
                }""")
    app_file.write_text(app, encoding="utf-8", newline="\n")


def configure_leo_background_upload(resources, meta_voice_test=False):
    app_path = resources / "BFA7BridgeApp.swift"
    app = app_path.read_text(encoding="utf-8")
    app = replace(app, "struct BFA7BridgeApp: App {", r"""struct BFA7BridgeApp: App {
    @Environment(\.scenePhase) private var scenePhase""")
    app = replace(app, "            ContentView()\n", """            ContentView()
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if #available(iOS 26.0, *) {
                        Task { await GagarkaLeoJournal.shared.setScenePhase(phase) }
                    }
                }
""")
    if meta_voice_test:
        app = replace(app, "            ContentView()\n", """            ContentView()
                .task { await GagarkaMetaCamera.shared.observeVoiceLaunchDevices() }
""")
    app = replace(app, "        }\n    }\n}\n", f"""        }}
        .backgroundTask(.appRefresh("{LEO_UPLOAD_TASK}")) {{
            if #available(iOS 26.0, *) {{
                await GagarkaLeoJournal.shared.handleBackgroundUpload()
            }}
        }}
    }}
}}
""")
    app_path.write_text(app, encoding="utf-8", newline="\n")


def prepare(source_bytes, icon, output, *, meta_dat=False, leo_journal=False, meta_voice_test=False):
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
        artwork = assets / "GlassesHero.imageset"
        artwork.mkdir()
        (artwork / "GlassesHero.png").write_bytes((PACKAGING_DIR / "ios" / "GlassesHero.png").read_bytes())
        (artwork / "Contents.json").write_text(
            json.dumps({"images": [{"filename": "GlassesHero.png", "idiom": "universal"}], "info": info}),
            encoding="utf-8",
        )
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

    for name in ("diagnostics.patch", "gagarka.patch", "xiaomi_ble.patch"):
        patch = (PACKAGING_DIR / name).read_bytes().replace(b"\r\n", b"\n")
        run(["git", "-c", "core.autocrlf=false", "apply", "--whitespace=error", "-"],
            input=patch, cwd=output, check=True)
    plist_path = resources / "Info.plist"
    plist = plistlib.loads(plist_path.read_bytes())
    plist.update(CFBundleName=DISPLAY_NAME, ITSAppUsesNonExemptEncryption=False)
    for key in plist:
        if key.endswith("UsageDescription") and isinstance(plist[key], str):
            plist[key] = plist[key].replace("BFA7 Bridge", DISPLAY_NAME)
    plist["NSCameraUsageDescription"] = "Гага использует камеру для сканирования QR-кодов подключения очков и Obsidian, а также для работы с изображениями."
    if meta_dat:
        configure_meta_app(plist, resources, meta_voice_test)
    if leo_journal:
        plist["UIBackgroundModes"] = list(dict.fromkeys(plist.get("UIBackgroundModes", []) + ["audio", "location", "fetch"]))
        plist["BGTaskSchedulerPermittedIdentifiers"] = [LEO_UPLOAD_TASK]
        configure_leo_background_upload(resources, meta_voice_test)
        plist["NSMicrophoneUsageDescription"] = "Дневник Ле расшифровывает речь через Bluetooth-микрофон Ray-Ban."
        plist["NSContactsUsageDescription"] = "Лео ищет номер в контактах только по команде звонка."
        plist["NSMotionUsageDescription"] = "Гага показывает число шагов, измеренных iPhone, и добавляет его в дневник при выгрузке."
        plist["NSLocationWhenInUseUsageDescription"] = "Дневник Ле добавляет место записи к заметке в Obsidian, пока дневник включён."
        plist["NSLocalNetworkUsageDescription"] = "Гага подключается к очкам для видео и к твоему ПК для отправки текста заметок."
        transport = plist.setdefault("NSAppTransportSecurity", {})
        exceptions = transport.setdefault("NSExceptionDomains", {})
        # The diary uses HTTPS only and verifies the certificate fingerprint from the pairing QR.
        exceptions.setdefault("100.64.0.0/10", {})["NSExceptionAllowsInsecureHTTPLoads"] = True
    plist_path.write_bytes(plistlib.dumps(plist))

    project_file = output / project_path
    source_names = GAGARKA_SOURCES + (META_CAMERA_SOURCES if meta_dat else ()) + (LEO_JOURNAL_SOURCES if leo_journal else ())
    sources = [(name, "sourcecode.swift", "Sources") for name in source_names]
    files = sources + [(GAGARKA_DASHBOARD, "text.html", "Resources")]
    project = add_project_files(project_file.read_text(encoding="utf-8"), files, start=2)
    if meta_dat:
        project = configure_meta_project(project, leo_journal, meta_voice_test)
    project_file.write_text(project, encoding="utf-8", newline="\n")
    for name in (*source_names, GAGARKA_DASHBOARD):
        (resources / name).write_bytes((PACKAGING_DIR / "ios" / name).read_bytes())

    # This file is already in the upstream Xcode target.
    cipher = "MIWBTAESCTR.swift"
    (resources / cipher).write_bytes((PACKAGING_DIR / "ios" / cipher).read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--icon", type=Path, default=APP_ICON)
    parser.add_argument("--meta-dat", action="store_true", help="Include the Ray-Ban Meta developer test screen")
    parser.add_argument("--leo-journal", action="store_true", help="Include the Ray-Ban voice journal")
    parser.add_argument("--meta-voice-test", action="store_true", help="Include experimental Meta voice launch testing")
    args = parser.parse_args()
    prepare(
        verified_bytes(args.source, SOURCE_URL, SOURCE_SHA256),
        read_app_icon(args.icon),
        args.output,
        meta_dat=args.meta_dat or args.leo_journal or args.meta_voice_test,
        leo_journal=args.leo_journal or args.meta_voice_test,
        meta_voice_test=args.meta_voice_test,
    )
    print(f"Prepared {DISPLAY_NAME} for {BUNDLE_ID} from {SOURCE_REVISION}")
