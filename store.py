import json
import os
import sys
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

import jwt

from prepare import BUNDLE_ID

APP_ID = "6774934498"
API = "https://api.appstoreconnect.apple.com"
APPROVED_STATES = {
    "ACCEPTED", "AVAILABLE", "PENDING_APPLE_RELEASE", "PENDING_DEVELOPER_RELEASE",
    "PROCESSING_FOR_DISTRIBUTION", "PROCESSING_FOR_APP_STORE", "READY_FOR_DISTRIBUTION",
    "READY_FOR_SALE", "REMOVED_FROM_SALE", "REPLACED_WITH_NEW_VERSION", "DEVELOPER_REMOVED_FROM_SALE",
}


def read(path, payload=None, **params):
    if not path.startswith("/v1/"):
        raise ValueError("Expected an App Store Connect API resource")
    timestamp = int(time.time())
    token = jwt.encode(
        {"iss": os.environ["APP_STORE_CONNECT_ISSUER_ID"], "iat": timestamp, "exp": timestamp + 600,
         "aud": "appstoreconnect-v1"},
        os.environ["APP_STORE_CONNECT_PRIVATE_KEY"].strip().replace("\\n", "\n"),
        algorithm="ES256",
        headers={"kid": os.environ["APP_STORE_CONNECT_KEY_IDENTIFIER"]},
    )
    url = f"{API}{path}"
    if params:
        url += "?" + urlencode(params)
    try:
        headers = {"Authorization": f"Bearer {token}"}
        body = None
        if payload is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(payload).encode()
        with urlopen(Request(url, data=body, headers=headers), timeout=25) as response:
            return json.load(response)
    except HTTPError as exc:
        method = "POST" if payload is not None else "GET"
        try:
            errors = json.load(exc).get("errors", [])
        except (ValueError, OSError):
            errors = []
        codes = [item.get("code", "") for item in errors]
        safe_codes = ", ".join(code for code in codes if all(c.isupper() or c.isdigit() or c in "._" for c in code))
        raise RuntimeError(f"App Store Connect {method} {path} returned HTTP {exc.code} {safe_codes}".rstrip()) from None


def version_parts(value):
    parts = tuple(map(int, value.split(".")))
    return (parts + (0, 0, 0))[:3]


def preflight():
    app = read(f"/v1/apps/{APP_ID}", **{"fields[apps]": "bundleId"})["data"]["attributes"]
    if app["bundleId"] != BUNDLE_ID:
        raise RuntimeError("Target App Store Connect record has another bundle identifier")
    groups = read("/v1/betaGroups", **{
        "filter[app]": APP_ID, "fields[betaGroups]": "isInternalGroup,hasAccessToAllBuilds", "limit": 200,
    })
    if groups.get("links", {}).get("next"):
        raise RuntimeError("Could not check every TestFlight group in one response")
    automatic_testers = set()
    for group in groups["data"]:
        attrs = group["attributes"]
        if attrs["isInternalGroup"] and attrs.get("hasAccessToAllBuilds"):
            response = read(f"/v1/betaGroups/{group['id']}/betaTesters", limit=2, **{
                "fields[betaTesters]": "state",
            })
            if response.get("links", {}).get("next"):
                raise RuntimeError("An internal group automatically distributes builds to multiple testers")
            automatic_testers.update(item["id"] for item in response["data"])
    if len(automatic_testers) > 1:
        raise RuntimeError("Automatic TestFlight distribution would reach multiple testers")
    print(f"Automatic internal testers: {len(automatic_testers)}", file=sys.stderr)
    versions = read(f"/v1/apps/{APP_ID}/appStoreVersions", **{
        "filter[platform]": "IOS", "fields[appStoreVersions]": "versionString,appStoreState", "limit": 50,
    })["data"]
    states = [(version_parts(v["attributes"]["versionString"]), v["attributes"]["appStoreState"])
              for v in versions]
    version = (1, 0, 0)
    if any(number >= version and state in APPROVED_STATES for number, state in states):
        major, minor, patch = max(number for number, _ in states)
        version = (major, minor, patch + 1)
    latest = read("/v1/builds", **{
        "filter[app]": APP_ID, "sort": "-uploadedDate", "limit": 50, "fields[builds]": "version",
    })["data"]
    integer_builds = [int(item["attributes"]["version"]) for item in latest
                      if item["attributes"]["version"].isdigit()]
    return ".".join(str(part) for part in version), max([15, *integer_builds]) + 1


def enable_hotspot():
    result = read("/v1/bundleIds", **{
        "filter[identifier]": BUNDLE_ID,
        "fields[bundleIds]": "identifier,bundleIdCapabilities",
        "include": "bundleIdCapabilities", "fields[bundleIdCapabilities]": "capabilityType",
        "limit[bundleIdCapabilities]": 50,
    })
    bundles = result["data"]
    if len(bundles) != 1 or bundles[0]["attributes"]["identifier"] != BUNDLE_ID:
        raise RuntimeError("Could not resolve the ATMA developer identifier")
    bundle_id = bundles[0]["id"]
    capabilities = result.get("included", [])
    if any(item["attributes"]["capabilityType"] == "HOT_SPOT" for item in capabilities):
        print("Hotspot Configuration is already enabled for ATMA.")
        return
    result = read("/v1/bundleIdCapabilities", payload={
        "data": {
            "type": "bundleIdCapabilities",
            "attributes": {"capabilityType": "HOT_SPOT"},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle_id}}},
        },
    })
    if result["data"]["attributes"]["capabilityType"] != "HOT_SPOT":
        raise RuntimeError("Apple did not confirm Hotspot Configuration")
    print("Enabled Hotspot Configuration for the ATMA developer identifier.")


def verify(version, number):
    for attempt in range(32):
        try:
            result = read("/v1/builds", **{
                "filter[app]": APP_ID, "filter[version]": str(number), "include": "preReleaseVersion",
                "fields[builds]": "version,processingState,buildAudienceType,preReleaseVersion,usesNonExemptEncryption",
                "fields[preReleaseVersions]": "version,platform", "limit": 10,
            })
        except (OSError, RuntimeError) as exc:
            print(f"Waiting for App Store Connect ({type(exc).__name__}).", flush=True)
        else:
            releases = {r["id"]: r["attributes"] for r in result.get("included", [])}
            for build in result["data"]:
                release = build["relationships"]["preReleaseVersion"]["data"]
                pre_release = releases.get(release["id"] if release else "", {})
                if pre_release.get("platform") != "IOS" or pre_release.get("version") != version:
                    continue
                attrs = build["attributes"]
                status = attrs["processingState"]
                print(f"TestFlight {version} ({number}) {status}", flush=True)
                if status in {"FAILED", "INVALID"}:
                    raise RuntimeError(f"Apple processing ended with {status}")
                if status == "VALID":
                    if attrs.get("buildAudienceType") != "INTERNAL_ONLY":
                        raise RuntimeError("App Store Connect did not confirm an internal-only TestFlight build")
                    try:
                        beta = read(f"/v1/builds/{build['id']}/buildBetaDetail", **{
                            "fields[buildBetaDetails]": "internalBuildState",
                        })["data"]["attributes"]
                    except (OSError, RuntimeError) as exc:
                        print(f"Waiting for internal TestFlight state ({type(exc).__name__}).", flush=True)
                    else:
                        internal = beta["internalBuildState"]
                        print(f"Internal TestFlight {internal}", flush=True)
                        if internal == "IN_BETA_TESTING":
                            print(f"Verified installable internal TestFlight build {build['id']}", flush=True)
                            return
        if attempt < 31:
            time.sleep(25)
    raise RuntimeError("Upload succeeded but internal TestFlight testing did not become available in time")


if __name__ == "__main__":
    if sys.argv[1] == "preflight":
        app_version, build_number = preflight()
        Path(sys.argv[2]).write_text(f"{app_version}\n{build_number}\n", encoding="utf-8")
        print(f"Selected TestFlight {app_version} ({build_number})")
    elif sys.argv[1] == "enable-hotspot":
        enable_hotspot()
    elif sys.argv[1] == "verify":
        app_version, build_number = Path(sys.argv[2]).read_text(encoding="utf-8").splitlines()
        verify(app_version, build_number)
    else:
        raise SystemExit("Expected preflight or verify")
