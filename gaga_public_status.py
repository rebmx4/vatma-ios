import store


def main():
    build = store.wait_for_build("1.0.0", "4")
    detail = store.read(f"/v1/builds/{build}/buildBetaDetail", **{
        "fields[buildBetaDetails]": "internalBuildState,externalBuildState",
    })["data"]["attributes"]
    groups = [group for group in store.beta_groups() if group["attributes"]["name"] == store.EXTERNAL_GROUP
              and not group["attributes"]["isInternalGroup"]]
    if len(groups) != 1:
        raise RuntimeError("Expected one public group")
    group = groups[0]["id"]
    attributes = store.read(f"/v1/betaGroups/{group}", **{
        "fields[betaGroups]": "publicLink,publicLinkEnabled",
    })["data"]["attributes"]
    builds = store.read(f"/v1/betaGroups/{group}/relationships/builds", limit=100)["data"]
    linked = any(item["id"] == build for item in builds)
    public = attributes.get("publicLinkEnabled") and attributes.get("publicLink") == "https://testflight.apple.com/join/XmvksERp"
    internal, external = detail["internalBuildState"], detail["externalBuildState"]
    print(f"Gaga 1.0.0 (4): internal={internal} external={external} linked={linked} public_link={bool(public)}", flush=True)


if __name__ == "__main__":
    main()
