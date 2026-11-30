import time

import store


VERSION, NUMBER = "1.0.0", "5"
SUBMITTED = {
    "WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING",
}


def external_state(build_id):
    result = store.read(f"/v1/builds/{build_id}/buildBetaDetail", **{
        "fields[buildBetaDetails]": "internalBuildState,externalBuildState",
    })
    details = result["data"]["attributes"]
    print(f"Internal TestFlight {details['internalBuildState']}; external TestFlight {details['externalBuildState']}", flush=True)
    return details["externalBuildState"]


def ensure_public_build(group_id, build_id):
    path = f"/v1/betaGroups/{group_id}/relationships/builds"
    def is_linked():
        return any(item["id"] == build_id for item in store.read(path, limit=100)["data"])

    if not is_linked():
        store.read(path, payload={"data": [{"type": "builds", "id": build_id}]})
        for _ in range(6):
            if is_linked():
                return
            time.sleep(5)
        raise RuntimeError(f"The expected public group is not linked to build {NUMBER}")


def submit():
    app = store.read(f"/v1/apps/{store.APP_ID}", **{"fields[apps]": "bundleId,name,sku"})["data"]["attributes"]
    if (app["bundleId"], app["name"], app["sku"]) != (store.BUNDLE_ID, store.DISPLAY_NAME, store.APP_SKU):
        raise RuntimeError("Unexpected App Store Connect app")

    build_id = store.wait_for_build(VERSION, NUMBER)
    groups = [group for group in store.beta_groups() if group["attributes"]["name"] == store.EXTERNAL_GROUP
              and not group["attributes"]["isInternalGroup"]]
    if len(groups) != 1:
        raise RuntimeError("The expected public group was not found")
    group_id = groups[0]["id"]
    group = store.read(f"/v1/betaGroups/{group_id}", **{
        "fields[betaGroups]": "publicLink,publicLinkEnabled",
    })["data"]["attributes"]
    link = group.get("publicLink")
    if not group.get("publicLinkEnabled") or link != "https://testflight.apple.com/join/XmvksERp":
        raise RuntimeError("App Store Connect did not confirm the existing public link")
    external_state(build_id)
    ensure_public_build(group_id, build_id)
    print(f"::notice title=Gaga public TestFlight link::{link}", flush=True)

    state = external_state(build_id)
    if state == "READY_FOR_BETA_SUBMISSION":
        submission = store.read("/v1/betaAppReviewSubmissions", payload={
            "data": {
                "type": "betaAppReviewSubmissions",
                "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
            },
        })
        review_state = submission["data"]["attributes"]["betaReviewState"]
        print(f"::notice title=Gaga submitted to TestFlight beta review::{VERSION} ({NUMBER}) · {review_state}", flush=True)
        for _ in range(6):
            state = external_state(build_id)
            if state != "READY_FOR_BETA_SUBMISSION":
                break
            time.sleep(5)
    elif state not in SUBMITTED:
        raise RuntimeError(f"Unexpected external TestFlight status: {state}")

    print(f"::notice title=Gaga external TestFlight::{VERSION} ({NUMBER}) · {state}", flush=True)


if __name__ == "__main__":
    submit()
