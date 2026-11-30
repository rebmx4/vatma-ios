import time

import store


VERSION, NUMBER = "1.0.0", "2"
SUBMITTED = {
    "WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING",
}


def external_state(build_id):
    result = store.read(f"/v1/builds/{build_id}/buildBetaDetail", **{
        "fields[buildBetaDetails]": "externalBuildState",
    })
    return result["data"]["attributes"]["externalBuildState"]


def submit():
    app = store.read(f"/v1/apps/{store.APP_ID}", **{"fields[apps]": "bundleId,name,sku"})["data"]["attributes"]
    if (app["bundleId"], app["name"], app["sku"]) != (store.BUNDLE_ID, store.DISPLAY_NAME, store.APP_SKU):
        raise RuntimeError("Unexpected App Store Connect app")

    build_id = store.wait_for_build(VERSION, NUMBER)
    group_id = store.ensure_external_group()
    store.assign_groups(build_id, {store.EXTERNAL_GROUP: group_id})
    if not store.enable_public_link(group_id):
        raise RuntimeError("App Store Connect did not confirm the public link")
    group = store.read(f"/v1/betaGroups/{group_id}", **{"fields[betaGroups]": "publicLink"})
    link = group["data"]["attributes"]["publicLink"]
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
