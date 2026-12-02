import unittest
from unittest.mock import Mock, patch

import store


def group(group_id, name, *, internal=False, **settings):
    return {
        "type": "betaGroups",
        "id": group_id,
        "attributes": {"name": name, "isInternalGroup": internal, **settings},
    }


class TestFlightGroupsTest(unittest.TestCase):
    def test_first_build_targets_the_new_app(self):
        app = {"data": {"attributes": {
            "bundleId": store.BUNDLE_ID, "name": store.DISPLAY_NAME, "sku": store.APP_SKU,
        }}}
        internal = {"data": [group("internal", store.INTERNAL_GROUP, internal=True)]}
        read = Mock(side_effect=[app, internal, {"data": []}, {"data": []}])
        with patch.object(store, "read", read):
            self.assertEqual(store.preflight(), ("1.0.0", 1))
        self.assertEqual(read.call_args_list[0].args, (f"/v1/apps/{store.APP_ID}",))
        self.assertEqual(read.call_args_list[-1].kwargs["filter[app]"], store.APP_ID)

    def test_rejects_mismatched_app_record(self):
        wrong = {"data": {"attributes": {"bundleId": "ru.atma.app", "name": "ATMA", "sku": "ATMA"}}}
        with patch.object(store, "read", return_value=wrong) as read:
            with self.assertRaisesRegex(RuntimeError, "standalone"):
                store.preflight()
        self.assertEqual(read.call_count, 1)

    def test_creates_external_group_on_the_new_app_only(self):
        created = group("public", store.EXTERNAL_GROUP)
        read = Mock(side_effect=[{"data": []}, {"data": created}, {"data": [created]}])
        with patch.object(store, "read", read):
            self.assertEqual(store.ensure_external_group(), "public")
            self.assertEqual(store.ensure_external_group(), "public")
        mutations = [call for call in read.call_args_list if "payload" in call.kwargs]
        self.assertEqual(len(mutations), 1)
        self.assertEqual(mutations[0].kwargs["payload"]["data"]["relationships"]["app"]["data"]["id"],
                         store.APP_ID)

    def test_internal_group_with_matching_name_cannot_be_made_public(self):
        response = {"data": [group("internal", store.EXTERNAL_GROUP, internal=True)]}
        with patch.object(store, "read", return_value=response) as read:
            with self.assertRaisesRegex(RuntimeError, "unexpected TestFlight group"):
                store.ensure_external_group()
        self.assertEqual(read.call_count, 1)

    def test_adds_build_once_through_each_group_and_checks_them(self):
        initial = {"included": []}
        linked = {"included": [group("public", store.EXTERNAL_GROUP), group("team", store.INTERNAL_GROUP, internal=True)]}
        read = Mock(side_effect=[initial, None, None, initial, linked, linked])
        desired = {store.EXTERNAL_GROUP: "public", store.INTERNAL_GROUP: "team"}
        with patch.object(store, "read", read), patch.object(store.time, "sleep"):
            store.assign_groups("new-build", desired)
            store.assign_groups("new-build", desired)
        posts = [call for call in read.call_args_list if "payload" in call.kwargs]
        self.assertEqual([call.args for call in posts], [
            ("/v1/betaGroups/public/relationships/builds",),
            ("/v1/betaGroups/team/relationships/builds",),
        ])
        self.assertTrue(all(call.kwargs["payload"] == {"data": [
            {"type": "builds", "id": "new-build"},
        ]} for call in posts))

    def test_enables_and_checks_the_open_public_link(self):
        original = group("public", store.EXTERNAL_GROUP, publicLinkEnabled=False)
        enabled = group("public", store.EXTERNAL_GROUP, publicLinkEnabled=True, publicLinkLimitEnabled=False,
                        publicLink="https://testflight.apple.com/join/example")
        read = Mock(side_effect=[{"data": original}, {"data": enabled}, {"data": enabled}, {"data": enabled}])
        with patch.object(store, "read", read):
            self.assertIs(store.enable_public_link("public"), True)
            self.assertIs(store.enable_public_link("public"), True)
        patches = [call for call in read.call_args_list if call.kwargs.get("method") == "PATCH"]
        self.assertEqual(len(patches), 1)
        self.assertEqual(patches[0].args, ("/v1/betaGroups/public",))
        self.assertEqual(patches[0].kwargs["payload"]["data"]["attributes"],
                         {"publicLinkEnabled": True, "publicLinkLimitEnabled": False})

    def test_rejects_internal_only_build_before_assigning_groups(self):
        response = {
            "data": [{
                "id": "new-build",
                "attributes": {"version": "1", "processingState": "VALID", "buildAudienceType": "INTERNAL_ONLY"},
                "relationships": {"preReleaseVersion": {"data": {"id": "release"}}},
            }],
            "included": [{"id": "release", "attributes": {"version": "1.0.0", "platform": "IOS"}}],
        }
        with patch.object(store, "read", return_value=response):
            with self.assertRaisesRegex(RuntimeError, "internal TestFlight"):
                store.wait_for_build("1.0.0", "1")
            self.assertEqual(store.wait_for_build("1.0.0", "1", internal_only=True), "new-build")

    def test_internal_delivery_never_checks_or_assigns_external_group(self):
        team = group("team", store.INTERNAL_GROUP, internal=True, hasAccessToAllBuilds=False)
        with patch.object(store, "wait_for_build", return_value="new-build") as wait, \
                patch.object(store, "internal_group", return_value=team), \
                patch.object(store, "assign_groups") as assign, \
                patch.object(store, "ensure_external_group") as external, \
                patch.object(store, "read", return_value={"data": {"attributes": {"internalBuildState": "READY_FOR_BETA_TESTING"}}}):
            store.verify("1.0.0", "17", internal_only=True)
        wait.assert_called_once_with("1.0.0", "17", internal_only=True)
        assign.assert_called_once_with("new-build", {store.INTERNAL_GROUP: "team"})
        external.assert_not_called()

    def test_regular_delivery_includes_all_existing_gaga_groups(self):
        inventory = [
            group("team", store.INTERNAL_GROUP, internal=True, hasAccessToAllBuilds=True),
            group("internal-manual", "Additional internal", internal=True, hasAccessToAllBuilds=False),
            group("public", store.EXTERNAL_GROUP),
            group("private", store.ADDRESSED_GROUP),
        ]
        statuses = {"internalBuildState": "READY_FOR_BETA_TESTING", "externalBuildState": "IN_BETA_TESTING"}
        with patch.object(store, "wait_for_build", return_value="new-build"), \
                patch.object(store, "beta_groups", return_value=inventory), \
                patch.object(store, "assign_groups") as assign, \
                patch.object(store, "read", return_value={"data": {"attributes": statuses}}), \
                patch.object(store, "enable_public_link", return_value=True) as enable_public:
            store.verify("1.0.0", "23")
        assign.assert_called_once_with("new-build", {
            "Additional internal": "internal-manual", store.EXTERNAL_GROUP: "public", store.ADDRESSED_GROUP: "private",
        })
        enable_public.assert_called_once_with("public")


if __name__ == "__main__":
    unittest.main()
