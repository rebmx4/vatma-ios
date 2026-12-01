"""Check the pinned ATMA2 host conversion without claiming WebKit compilation."""

import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "release"))
from build_webkit_filter import build, HOSTS, OUTPUT


class FilterSnapshotTests(unittest.TestCase):
    def test_pinned_snapshot_generates_the_bundled_rules(self):
        self.assertEqual(OUTPUT.read_bytes(), build())
        hosts = json.loads(HOSTS.read_text(encoding="utf-8"))["hosts"]
        rules = json.loads(build())
        self.assertEqual(len(hosts), 82498)
        self.assertEqual(len(rules), 27 + len(hosts) + 21)
        self.assertEqual(rules[-8]["trigger"]["resource-type"], ["top-document"])
        self.assertEqual(rules[-8]["action"]["type"], "ignore-previous-rules")
        self.assertEqual(rules[-2]["trigger"]["if-domain"], ["*rutube.ru"])
        self.assertEqual(rules[-1]["trigger"]["if-domain"], ["*vkvideo.ru"])

    def test_host_expression_matches_subdomains_without_suffix_lookalikes(self):
        hosts = json.loads(HOSTS.read_text(encoding="utf-8"))["hosts"]
        rules = json.loads(build())
        for hostname in ("doubleclick.com", "adnxs.net", "smetrics.bravenhealth.com"):
            index = hosts.index(hostname)
            pattern = rules[27 + index]["trigger"]["url-filter"]
            self.assertNotIn("|", pattern)
            self.assertRegex("https://" + hostname + "/ad.js", pattern)
            self.assertRegex("https://sub." + hostname + "/ad.js", pattern)
            self.assertNotRegex("https://" + hostname + ".example/ad.js", pattern)
            self.assertNotRegex("https://not" + hostname + "/ad.js", pattern)

    def test_shared_media_cdn_rule_matches_only_promo_assets(self):
        rules = json.loads(build())
        cdn_rules = [rule for rule in rules if r"phncdn\.com" in rule["trigger"]["url-filter"]]
        self.assertEqual(len(cdn_rules), 1)
        self.assertEqual(cdn_rules[0]["action"]["type"], "block")
        pattern = cdn_rules[0]["trigger"]["url-filter"]
        self.assertRegex("https://cdn.phncdn.com/pics/promobanners/image.jpg", pattern)
        self.assertNotRegex("https://cdn.phncdn.com/pics/thumbnails/image.jpg", pattern)
        self.assertNotRegex("https://cdn.phncdn.com/videos/movie.mp4", pattern)
        self.assertNotRegex("https://phncdn.com.example/pics/promobanners/image.jpg", pattern)

    def test_video_site_network_filters_target_ad_urls(self):
        network_rules = json.loads(build())[-14:-8]
        cases = [
            ("https://www.youporn.com/_xa/ads?slot=1", "https://www.youporn.com/watch/123/", None),
            ("https://yandex.ru/ads/adfox/slot", "https://passport.yandex.ru/auth", ["*kinopoisk.ru"]),
            ("https://ya.ru/adfox/slot", "https://ya.ru/video", ["*kinopoisk.ru"]),
            ("https://deltarockme.com/services/?id=174265", "https://playcdnfb.top/kinobox.js", ["*gimobrimo.cfd"]),
            ("https://rt.pornhub.com/_xa/ads", "https://rt.pornhub.com/view_video.php?viewkey=fixture", None),
            ("https://www.pornhub.org/_xa/ads", "https://www.pornhub.org/view_video.php?viewkey=fixture", None),
        ]
        for rule, (ad_url, page_url, domains) in zip(network_rules, cases):
            with self.subTest(url=ad_url):
                trigger = rule["trigger"]
                self.assertEqual(rule["action"]["type"], "block")
                self.assertEqual(trigger.get("if-domain"), domains)
                self.assertRegex(ad_url, trigger["url-filter"])
                self.assertNotRegex(page_url, trigger["url-filter"])


if __name__ == "__main__":
    unittest.main()
