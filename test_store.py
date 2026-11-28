import unittest
from unittest.mock import Mock, patch

import store


def group(group_id, name, *, internal=False):
    return {
        "type": "betaGroups",
        "id": group_id,
        "attributes": {"name": name, "isInternalGroup": internal},
    }


class TestFlightGroupsTest(unittest.TestCase):
    def test_selects_only_the_two_named_external_groups(self):
        response = {"data": [
            group("internal", "Test", internal=True),
            group("unrelated", "Other"),
            group("disk", "Мой диск"),
            group("test", "Test1"),
        ]}
        with patch.object(store, "read", return_value=response) as read:
            self.assertEqual(store.required_external_groups(), {"Мой диск": "disk", "Test1": "test"})
            self.assertEqual(read.call_args.kwargs["filter[app]"], store.APP_ID)

    def test_internal_group_with_matching_name_does_not_replace_an_external_group(self):
        response = {"data": [group("disk", "Мой диск"), group("test", "Test1", internal=True)]}
        with patch.object(store, "read", return_value=response):
            with self.assertRaisesRegex(RuntimeError, "Test1"):
                store.required_external_groups()

    def test_adds_missing_group_then_checks_both_assignments(self):
        initial = {"included": [group("disk", "Мой диск")]}
        linked = {"included": [group("disk", "Мой диск"), group("test", "Test1")]}
        read = Mock(side_effect=[initial, None, linked, linked])
        desired = {"Мой диск": "disk", "Test1": "test"}
        with patch.object(store, "read", read), patch.object(store.time, "sleep"):
            store.assign_external_groups("new-build", desired)
            store.assign_external_groups("new-build", desired)
        posts = [call for call in read.call_args_list if "payload" in call.kwargs]
        self.assertEqual(len(posts), 1)
        self.assertEqual(posts[0].args, ("/v1/builds/new-build/relationships/betaGroups",))
        self.assertEqual(posts[0].kwargs["payload"], {"data": [{"type": "betaGroups", "id": "test"}]})

    def test_rejects_internal_only_build_before_assigning_groups(self):
        response = {
            "data": [{
                "id": "new-build",
                "attributes": {"version": "21", "processingState": "VALID", "buildAudienceType": "INTERNAL_ONLY"},
                "relationships": {"preReleaseVersion": {"data": {"id": "release"}}},
            }],
            "included": [{"id": "release", "attributes": {"version": "1.0.0", "platform": "IOS"}}],
        }
        with patch.object(store, "read", return_value=response):
            with self.assertRaisesRegex(RuntimeError, "internal TestFlight"):
                store.wait_for_build("1.0.0", "21")


if __name__ == "__main__":
    unittest.main()
