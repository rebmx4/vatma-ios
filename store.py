import json
import os
import sys
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from prepare import BUNDLE_ID, DISPLAY_NAME

APP_ID = "6840504761"
APP_SKU = "GAGA-IOS-001"
API = "https://api.appstoreconnect.apple.com"
INTERNAL_GROUP = "Команда"
EXTERNAL_GROUP = "Для всех"
ADDRESSED_GROUP = "Leo media test"
APPROVED_STATES = {
    "ACCEPTED", "AVAILABLE", "PENDING_APPLE_RELEASE", "PENDING_DEVELOPER_RELEASE",
    "PROCESSING_FOR_DISTRIBUTION", "PROCESSING_FOR_APP_STORE", "READY_FOR_DISTRIBUTION",
    "READY_FOR_SALE", "REMOVED_FROM_SALE", "REPLACED_WITH_NEW_VERSION", "DEVELOPER_REMOVED_FROM_SALE",
}


def read(path, payload=None, *, method=None, **params):
    import jwt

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
    method = method or ("POST" if payload is not None else "GET")
    url = f"{API}{path}"
    if params:
        url += "?" + urlencode(params)
    try:
        headers = {"Authorization": f"Bearer {token}"}
        body = None
        if payload is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(payload).encode()
        with urlopen(Request(url, data=body, headers=headers, method=method), timeout=25) as response:
            return None if response.status == 204 else json.load(response)
    except HTTPError as exc:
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


def beta_groups():
    return read("/v1/betaGroups", **{
        "filter[app]": APP_ID, "fields[betaGroups]": "name,isInternalGroup,hasAccessToAllBuilds", "limit": 200,
    })["data"]


def internal_group():
    matches = [group for group in beta_groups() if group["attributes"]["name"] == INTERNAL_GROUP
               and group["attributes"]["isInternalGroup"]]
    if len(matches) != 1:
        raise RuntimeError("The internal TestFlight group for Gaga was not found uniquely")
    return matches[0]


def ensure_external_group(name=EXTERNAL_GROUP):
    matches = [group for group in beta_groups() if group["attributes"]["name"] == name]
    if matches:
        if len(matches) != 1 or matches[0]["attributes"]["isInternalGroup"]:
            raise RuntimeError("An unexpected TestFlight group is using the external group name")
        return matches[0]["id"]

    created = read("/v1/betaGroups", payload={
        "data": {
            "type": "betaGroups",
            "attributes": {"name": name, "isInternalGroup": False},
            "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}},
        },
    })["data"]
    if created["attributes"]["name"] != name or created["attributes"]["isInternalGroup"]:
        raise RuntimeError("Apple returned an unexpected beta group")
    return created["id"]


def enable_public_link(group_id):
    path = f"/v1/betaGroups/{group_id}"
    fields = {"fields[betaGroups]": "name,isInternalGroup,publicLinkEnabled,publicLinkLimitEnabled,publicLink"}
    attributes = read(path, **fields)["data"]["attributes"]
    if attributes["name"] != EXTERNAL_GROUP or attributes["isInternalGroup"]:
        raise RuntimeError("Expected the authorized external TestFlight group")
    if not attributes.get("publicLinkEnabled") or attributes.get("publicLinkLimitEnabled"):
        read(path, method="PATCH", payload={
            "data": {
                "type": "betaGroups", "id": group_id,
                "attributes": {"publicLinkEnabled": True, "publicLinkLimitEnabled": False},
            },
        })
        attributes = read(path, **fields)["data"]["attributes"]
    link = attributes.get("publicLink") or ""
    return (attributes.get("publicLinkEnabled") is True and not attributes.get("publicLinkLimitEnabled")
            and link.startswith("https://testflight.apple.com/join/"))


def preflight():
    app = read(f"/v1/apps/{APP_ID}", **{"fields[apps]": "bundleId,name,sku"})["data"]["attributes"]
    if (app["bundleId"], app["name"], app["sku"]) != (BUNDLE_ID, DISPLAY_NAME, APP_SKU):
        raise RuntimeError("The App Store Connect record does not match the standalone Gaga app")
    internal_group()
    print(f"Verified App Store Connect app {DISPLAY_NAME} ({APP_ID}) for {BUNDLE_ID}", flush=True)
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
    return ".".join(str(part) for part in version), max([0, *integer_builds]) + 1


def enable_capability(capability_type, display_name):
    result = read("/v1/bundleIds", **{
        "filter[identifier]": BUNDLE_ID,
        "fields[bundleIds]": "identifier,bundleIdCapabilities",
        "include": "bundleIdCapabilities", "fields[bundleIdCapabilities]": "capabilityType",
        "limit[bundleIdCapabilities]": 50,
    })
    bundles = result["data"]
    if len(bundles) != 1 or bundles[0]["attributes"]["identifier"] != BUNDLE_ID:
        raise RuntimeError("Could not resolve the Gaga developer identifier")
    bundle_id = bundles[0]["id"]
    capabilities = result.get("included", [])
    if any(item["attributes"]["capabilityType"] == capability_type for item in capabilities):
        print(f"{display_name} is already enabled for Gaga.")
        return
    result = read("/v1/bundleIdCapabilities", payload={
        "data": {
            "type": "bundleIdCapabilities",
            "attributes": {"capabilityType": capability_type},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle_id}}},
        },
    })
    if result["data"]["attributes"]["capabilityType"] != capability_type:
        raise RuntimeError(f"Apple did not confirm {display_name}")
    print(f"Enabled {display_name} for the Gaga developer identifier.")


def wait_for_build(version, number, *, internal_only=False):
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
                if attrs.get("version") != str(number):
                    continue
                status = attrs["processingState"]
                print(f"TestFlight {version} ({number}) {status}", flush=True)
                if status in {"FAILED", "INVALID"}:
                    raise RuntimeError(f"Apple processing ended with {status}")
                if status == "VALID":
                    expected_audience = "INTERNAL_ONLY" if internal_only else "APP_STORE_ELIGIBLE"
                    if attrs.get("buildAudienceType") == expected_audience:
                        return build["id"]
                    if attrs.get("buildAudienceType") == "INTERNAL_ONLY":
                        raise RuntimeError("The uploaded build is restricted to internal TestFlight")
                    if internal_only and attrs.get("buildAudienceType") == "APP_STORE_ELIGIBLE":
                        raise RuntimeError("The internal test build was uploaded with an unexpected audience")
        if attempt < 31:
            time.sleep(25)
    raise RuntimeError("Upload succeeded but Apple has not validated the build")


def linked_groups(build_id):
    result = read(f"/v1/builds/{build_id}", **{
        "fields[builds]": "betaGroups", "include": "betaGroups",
        "fields[betaGroups]": "name", "limit[betaGroups]": 50,
    })
    return {group["id"] for group in result.get("included", []) if group["type"] == "betaGroups"}


def assign_groups(build_id, groups):
    targets = set(groups.values())
    requested = set()
    last_error = None
    for attempt in range(6):
        try:
            missing = targets - linked_groups(build_id)
            if not missing:
                return
            for group_id in sorted(missing - requested):
                read(f"/v1/betaGroups/{group_id}/relationships/builds", payload={
                    "data": [{"type": "builds", "id": build_id}],
                })
                requested.add(group_id)
        except (OSError, RuntimeError) as exc:
            last_error = exc
        if attempt < 5:
            time.sleep(8)
    raise RuntimeError("App Store Connect did not confirm the TestFlight group assignments") from last_error


def addressed_tester(group_id, email):
    path = f"/v1/betaGroups/{group_id}/betaTesters"
    fields = {"fields[betaTesters]": "email,state", "limit": 200}
    members = read(path, **fields)["data"]
    if any(member["attributes"]["email"].casefold() != email.casefold() for member in members):
        raise RuntimeError("The addressed TestFlight group already contains a different tester")
    if members:
        return members[0]
    filters = {"filter[apps]": APP_ID, "filter[email]": email}
    matching = read("/v1/betaTesters", **fields, **filters)["data"]
    matching = [tester for tester in matching if tester["attributes"]["email"].casefold() == email.casefold()]
    if len(matching) > 1:
        external_ids = [group["id"] for group in beta_groups()
                        if not group["attributes"]["isInternalGroup"] and group["id"] != group_id]
        if external_ids:
            external_testers = read("/v1/betaTesters", **fields, **{
                **filters, "filter[betaGroups]": ",".join(external_ids),
            })["data"]
            external_ids = {tester["id"] for tester in external_testers}
            preferred = [tester for tester in matching if tester["id"] in external_ids]
            if preferred:
                matching = preferred
        if len(matching) > 1:
            for state in ("INSTALLED", "ACCEPTED", "INVITED"):
                active = [tester for tester in matching if tester["attributes"].get("state") == state]
                if active:
                    matching = active
                    break
        if len(matching) > 1:
            raise RuntimeError("Apple returned multiple indistinguishable tester records for Gaga")
    if matching:
        read(f"/v1/betaGroups/{group_id}/relationships/betaTesters", payload={
            "data": [{"type": "betaTesters", "id": matching[0]["id"]}],
        })
    else:
        read("/v1/betaTesters", payload={
            "data": {
                "type": "betaTesters",
                "attributes": {"email": email},
                "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group_id}]}},
            },
        })
    for attempt in range(5):
        members = read(path, **fields)["data"]
        if len(members) == 1 and members[0]["attributes"]["email"].casefold() == email.casefold():
            return members[0]
        if members:
            raise RuntimeError("Apple returned an unexpected tester in the addressed group")
        if attempt < 4:
            time.sleep(5)
    raise RuntimeError("App Store Connect did not confirm the requested tester's membership")


def submit_external_review(build_id, external):
    if external == "READY_FOR_BETA_SUBMISSION":
        submission = read("/v1/betaAppReviewSubmissions", payload={
            "data": {
                "type": "betaAppReviewSubmissions",
                "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
            },
        })
        print(f"Submitted TestFlight build for beta review: {submission['data']['attributes']['betaReviewState']}", flush=True)
        external = read(f"/v1/builds/{build_id}/buildBetaDetail", **{
            "fields[buildBetaDetails]": "externalBuildState",
        })["data"]["attributes"]["externalBuildState"]
    return external


def verify_addressed_build(version, number, build_id, recipient):
    group_id = ensure_external_group(ADDRESSED_GROUP)
    group = read(f"/v1/betaGroups/{group_id}", **{
        "fields[betaGroups]": "name,isInternalGroup,publicLinkEnabled",
    })["data"]["attributes"]
    if (group["name"] != ADDRESSED_GROUP or group["isInternalGroup"]
            or group.get("publicLinkEnabled") is not False):
        raise RuntimeError("Expected a non-public external TestFlight group")
    tester = addressed_tester(group_id, recipient)
    assign_groups(build_id, {ADDRESSED_GROUP: group_id})
    path = f"/v1/builds/{build_id}/buildBetaDetail"
    fields = {"fields[buildBetaDetails]": "externalBuildState,autoNotifyEnabled"}
    detail = read(path, **fields)["data"]
    if detail["attributes"].get("autoNotifyEnabled") is not True:
        detail_id = detail["id"]
        read(f"/v1/buildBetaDetails/{detail_id}", method="PATCH", payload={
            "data": {"type": "buildBetaDetails", "id": detail_id,
                     "attributes": {"autoNotifyEnabled": True}},
        })
        detail = read(path, **fields)["data"]
    if detail["attributes"].get("autoNotifyEnabled") is not True:
        raise RuntimeError("Apple did not confirm automatic tester notifications")
    external = submit_external_review(build_id, detail["attributes"]["externalBuildState"])
    tester_state = addressed_tester(group_id, recipient)["attributes"].get("state", "unknown")
    if tester_state == "NOT_INVITED" and external in {"READY_FOR_BETA_TESTING", "IN_BETA_TESTING"}:
        read("/v1/betaTesterInvitations", payload={
            "data": {
                "type": "betaTesterInvitations",
                "relationships": {
                    "app": {"data": {"type": "apps", "id": APP_ID}},
                    "betaTester": {"data": {"type": "betaTesters", "id": tester["id"]}},
                },
            },
        })
        print("Apple accepted the email invitation request", flush=True)
    print(f"Verified private external TestFlight {version} ({number}): {external}; "
          f"tester state: {tester_state}; automatic notifications enabled", flush=True)
    if external not in {"WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "READY_FOR_BETA_TESTING",
                        "IN_BETA_TESTING", "BETA_APPROVED"}:
        raise RuntimeError(f"TestFlight external build is not ready for testing or review: {external}")


def verify(version, number, *, internal_only=False, recipient=None):
    build_id = wait_for_build(version, number, internal_only=internal_only)
    print(f"Verified processed TestFlight build {build_id}", flush=True)
    if recipient is not None:
        verify_addressed_build(version, number, build_id, recipient)
        return
    if internal_only:
        team = internal_group()
        if not team["attributes"].get("hasAccessToAllBuilds", False):
            assign_groups(build_id, {INTERNAL_GROUP: team["id"]})
        beta = read(f"/v1/builds/{build_id}/buildBetaDetail", **{
            "fields[buildBetaDetails]": "internalBuildState",
        })["data"]["attributes"]
        print(f"Internal TestFlight {version} ({number}) · {INTERNAL_GROUP}: {beta['internalBuildState']}", flush=True)
        return
    group_id = ensure_external_group()
    # The app-scoped list includes secondary private groups and automatically linked internal groups.
    inventory = beta_groups()
    groups = {group["attributes"]["name"]: group["id"] for group in inventory
              if not group["attributes"].get("hasAccessToAllBuilds", False)}
    groups[EXTERNAL_GROUP] = group_id
    assign_groups(build_id, groups)
    group_names = sorted({group["attributes"]["name"] for group in inventory} | {EXTERNAL_GROUP})
    print("Verified TestFlight groups: " + ", ".join(group_names), flush=True)

    beta = read(f"/v1/builds/{build_id}/buildBetaDetail", **{
        "fields[buildBetaDetails]": "internalBuildState,externalBuildState",
    })["data"]["attributes"]
    internal, external = beta["internalBuildState"], beta["externalBuildState"]
    external = submit_external_review(build_id, external)
    print(f"Internal TestFlight {internal}; external TestFlight {external}", flush=True)
    if os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::notice title=Gaga TestFlight status::{version} ({number}) · internal: {internal} · "
              f"external: {external} · groups: {', '.join(group_names)}", flush=True)

    try:
        enabled = enable_public_link(group_id)
    except (RuntimeError, OSError) as exc:
        print(f"TestFlight public link setup pending: {exc}", flush=True)
    else:
        print(f"Verified public link settings: {'enabled, open to anyone' if enabled else 'pending'}", flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "preflight":
        app_version, build_number = preflight()
        Path(sys.argv[2]).write_text(f"{app_version}\n{build_number}\n", encoding="utf-8")
        print(f"Selected TestFlight {app_version} ({build_number})")
        if os.environ.get("GITHUB_ACTIONS") == "true":
            print(f"::notice title=Gaga TestFlight build::{app_version} ({build_number})", flush=True)
    elif sys.argv[1] == "enable-hotspot":
        enable_capability("HOT_SPOT", "Hotspot Configuration")
    elif sys.argv[1] == "enable-wifi-info":
        enable_capability("ACCESS_WIFI_INFORMATION", "Access Wi-Fi Information")
    elif sys.argv[1] == "verify":
        app_version, build_number = Path(sys.argv[2]).read_text(encoding="utf-8").splitlines()
        recipient = None
        if os.environ.get("GAGA_TESTFLIGHT_ADDRESSED") == "1":
            recipient = os.environ.get("GAGA_TESTFLIGHT_RECIPIENT", "").strip()
            if not recipient or "@" not in recipient:
                raise RuntimeError("Missing addressed TestFlight recipient")
        verify(app_version, build_number, internal_only=os.environ.get("GAGA_TESTFLIGHT_INTERNAL_ONLY") == "1",
               recipient=recipient)
    else:
        raise SystemExit("Expected preflight or verify")
