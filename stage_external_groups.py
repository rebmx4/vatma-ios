from time import sleep

from store import APP_ID, read

BUILD_ID = "da5d27d7-01c2-49fb-b163-a6ffc99da866"
REQUESTED_GROUPS = {
    "02249196-d038-4a12-8546-14248bac790b",
    "33903aaa-30ca-42f7-9352-6dcbe72319a0",
}


def add_group_access():
    builds = read("/v1/builds", **{
        "filter[app]": APP_ID,
        "filter[version]": "17",
        "fields[builds]": "version,processingState,buildAudienceType",
    })["data"]
    build = next((item for item in builds if item["id"] == BUILD_ID), None)
    if not build or build["attributes"] != {
        "version": "17",
        "processingState": "VALID",
        "buildAudienceType": "APP_STORE_ELIGIBLE",
    }:
        raise RuntimeError("Unexpected TestFlight build identity or eligibility")

    groups = read("/v1/betaGroups", **{
        "filter[app]": APP_ID,
        "fields[betaGroups]": "isInternalGroup",
        "limit": 200,
    })["data"]
    external = {group["id"] for group in groups if group["attributes"]["isInternalGroup"] is False}
    if not REQUESTED_GROUPS <= external:
        raise RuntimeError("The two requested groups are not external groups of the expected app")

    detail_path = f"/v1/builds/{BUILD_ID}/buildBetaDetail"
    state = read(detail_path)["data"]["attributes"]["externalBuildState"]
    if state != "READY_FOR_BETA_SUBMISSION":
        raise RuntimeError(f"Build no longer waiting for beta submission: {state}")

    link_path = f"/v1/builds/{BUILD_ID}/relationships/betaGroups"
    attached = {group["id"] for group in read(link_path)["data"]}
    missing = REQUESTED_GROUPS - attached
    if missing:
        read(link_path, payload={"data": [
            {"type": "betaGroups", "id": group_id} for group_id in sorted(missing)
        ]})
    for attempt in range(6):
        attached = {group["id"] for group in read(link_path)["data"]}
        if REQUESTED_GROUPS <= attached:
            state = read(detail_path)["data"]["attributes"]["externalBuildState"]
            print(f"Verified both external TestFlight group links for build 17. Build state: {state}", flush=True)
            return
        if attempt != 5:
            sleep(2)
    raise RuntimeError("Could not verify both beta group links")


if __name__ == "__main__":
    add_group_access()
