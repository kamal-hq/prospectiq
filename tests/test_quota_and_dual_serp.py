"""
Quota Accuracy, Dual SerpApi EDF Failover, Daily Pacing & Global Market Tests — tests/test_quota_and_dual_serp.py

Covers completely offline (zero paid API calls, zero live DB writes):
1. Billed-only quota refunds:
   - Hunter 200 with 0 emails -> refund; Hunter 200 with email -> no refund; Hunter 429 -> refund
   - SerpApi cached metadata -> refund; SerpApi 429 on key1 -> refund + instant failover to key2
   - Brave 429 / error -> refund
2. Earliest-Renewal-First (EDF) dual-key SerpApi rotation (Dec 14 -> key1 first; Jan 4 -> key2 first)
3. Zero-credit live account sync (`sync_live_provider_quotas`) aggregating dual SerpApi keys + Hunter without exposing secrets
4. Daily automated budget pacer (`compute_run_budget`) reserving 50 SerpApi credits for manual runs & capping Brave at 990/1000
5. Interleaved 44 US + UK/Europe markets synchronized between `engine/niches_bank.py` & `web/src/data/nichesBank.ts`
6. Static Shared-DB isolation & table-free verification check on `proposals/04_*.sql`
"""

from datetime import datetime, timezone
import os
import re
import unittest
from unittest.mock import MagicMock, patch

from engine import config, database, discovery, extractor, niches_bank, tracker


class _FakeHttpResp:
    def __init__(self, status_code: int, payload=None):
        self.status_code = status_code
        self._payload = payload if payload is not None else {}

    def json(self):
        return self._payload


class TestBilledOnlyQuotaRefunds(unittest.TestCase):
    def setUp(self):
        tracker.reset_live_key_state()

    def tearDown(self):
        tracker.reset_live_key_state()

    def test_hunter_refunds_on_zero_emails_and_keeps_charge_on_hit(self):
        with patch("engine.extractor.HUNTER_API_KEY", "test_hunter_key"), \
             patch("engine.extractor.tracker.check_and_increment", return_value=10) as mock_inc, \
             patch("engine.extractor.tracker.refund_quota") as mock_refund, \
             patch(
                 "engine.extractor.stealth.get",
                 side_effect=[
                     _FakeHttpResp(200, {"data": {"emails": []}}),
                     _FakeHttpResp(200, {"data": {"emails": [{"value": "info@acmeplumbing.com"}]}}),
                     _FakeHttpResp(429, {}),
                 ],
             ):
            emails_empty, status_empty = extractor._query_hunter_api("noemail.com", "No Email Co", None)
            self.assertEqual(emails_empty, [])
            self.assertIsNone(status_empty)
            mock_refund.assert_called_once_with("hunter")

            mock_refund.reset_mock()
            emails_hit, status_hit = extractor._query_hunter_api("acmeplumbing.com", "Acme Plumbing", None)
            self.assertEqual(emails_hit, ["info@acmeplumbing.com"])
            self.assertIsNone(status_hit)
            mock_refund.assert_not_called()

            emails_429, status_429 = extractor._query_hunter_api("ratelimit.com", "Rate Limit Co", None)
            self.assertEqual(emails_429, [])
            self.assertEqual(status_429, "QUOTA_EXHAUSTED")
            mock_refund.assert_called_once_with("hunter")
            self.assertEqual(mock_inc.call_count, 3)

    def test_serpapi_refunds_on_cached_response_and_fails_over_on_429(self):
        with patch("engine.discovery.SERPAPI_API_KEY", "fake_key_1"), \
             patch("engine.discovery.SERPAPI_API_KEY_2", "fake_key_2"), \
             patch("engine.discovery.check_and_increment", return_value=30) as mock_inc, \
             patch("engine.discovery.refund_quota") as mock_refund, \
             patch(
                 "engine.discovery.stealth.get",
                 side_effect=[
                     _FakeHttpResp(429, {}),
                     _FakeHttpResp(
                         200,
                         {
                             "search_metadata": {"status": "Cached"},
                             "local_results": [
                                 {"title": "Cached Roofing Co", "place_id": "p_cached_1", "rating": 4.9, "reviews": 45}
                             ],
                         },
                     ),
                 ],
             ) as mock_get:
            candidates = discovery._search_serpapi("London, UK", "Roofing", max_results=20, start=0)

        self.assertEqual(len(candidates), 1)
        self.assertEqual(candidates[0].business_name, "Cached Roofing Co")
        # Both key1 (429) and key2 (Cached) incremented & both refunded -> 0 net credits burned
        self.assertEqual(mock_inc.call_count, 2)
        self.assertEqual(mock_refund.call_count, 2)
        called_keys = [c.kwargs["params"]["api_key"] for c in mock_get.call_args_list]
        self.assertEqual(called_keys, ["fake_key_1", "fake_key_2"])

    def test_brave_refunds_on_http_error(self):
        with patch("engine.discovery.BRAVE_API_KEY", "fake_brave_key"), \
             patch("engine.discovery.check_and_increment", return_value=4), \
             patch("engine.discovery.refund_quota") as mock_refund, \
             patch("engine.discovery.stealth.get", return_value=_FakeHttpResp(503, {})):
            res = discovery._search_brave("Berlin, Germany", "HVAC", max_results=20, offset=0)

        self.assertEqual(res, [])
        mock_refund.assert_called_once_with("brave")


class TestEarliestRenewalFirstAndLiveSync(unittest.TestCase):
    def setUp(self):
        tracker.reset_live_key_state()

    def tearDown(self):
        tracker.reset_live_key_state()

    def test_edf_key_selection_switches_by_soonest_renewal_and_skips_empty(self):
        keys = [
            {"id": "key1", "api_key": "k1", "monthly_limit": 250, "renewal_day": 3},
            {"id": "key2", "api_key": "k2", "monthly_limit": 250, "renewal_day": 8},
        ]

        # On Dec 14: key1 renews Jan 3 (sooner) vs key2 Jan 8 -> key1 first
        dec14 = datetime(2026, 12, 14, 18, 0, tzinfo=timezone.utc)
        order_dec = tracker.select_serpapi_key_order(keys, key_usage={}, now=dec14)
        self.assertEqual([k["id"] for k in order_dec], ["key1", "key2"])

        # On Jan 4: key1 just renewed (next is Feb 3), key2 renews Jan 8 -> key2 first!
        jan4 = datetime(2027, 1, 4, 12, 0, tzinfo=timezone.utc)
        order_jan = tracker.select_serpapi_key_order(
            keys,
            key_usage={"key1": {"left": 250}, "key2": {"left": 100}},
            now=jan4,
        )
        self.assertEqual([k["id"] for k in order_jan], ["key2", "key1"])

        # Key with 0 remaining is skipped
        order_empty = tracker.select_serpapi_key_order(
            keys,
            key_usage={"key1": {"left": 0}, "key2": {"left": 120}},
            now=dec14,
        )
        self.assertEqual([k["id"] for k in order_empty], ["key2"])

    def test_zero_credit_live_sync_aggregates_dual_serpapi_and_hunter(self):
        with patch.object(config, "SERPAPI_API_KEY", "SECRET_SERP_KEY_1"), \
             patch.object(config, "SERPAPI_API_KEY_2", "SECRET_SERP_KEY_2"), \
             patch.object(config, "HUNTER_API_KEY", "SECRET_HUNTER_KEY"), \
             patch.object(
                 tracker,
                 "get_quota_snapshot",
                 return_value={
                     "serpapi": {"calls_used": 33, "monthly_limit": 250, "metadata": {}},
                     "brave": {"calls_used": 3, "monthly_limit": 1000, "metadata": {}},
                     "hunter": {"calls_used": 50, "monthly_limit": 50, "metadata": {}},
                 },
             ), \
             patch.object(tracker, "sync_provider_quota") as mock_sync, \
             patch(
                 "engine.stealth.get",
                 side_effect=[
                     _FakeHttpResp(200, {"this_month_usage": 29, "searches_per_month": 250, "total_searches_left": 221}),
                     _FakeHttpResp(200, {"this_month_usage": 0, "searches_per_month": 250, "total_searches_left": 250}),
                     _FakeHttpResp(
                         200,
                         {
                             "data": {
                                 "reset_date": "2026-12-23",
                                 "requests": {"searches": {"used": 39, "available": 11}},
                             }
                         },
                     ),
                 ],
             ):
            snapshot = tracker.sync_live_provider_quotas()

        self.assertEqual(snapshot["serpapi"]["calls_used"], 29)
        self.assertEqual(snapshot["serpapi"]["monthly_limit"], 500)
        self.assertEqual(snapshot["hunter"]["calls_used"], 39)
        self.assertEqual(snapshot["hunter"]["monthly_limit"], 50)
        self.assertEqual(snapshot["hunter"]["reset_at"], "2026-12-23T00:00:00+00:00")
        self.assertEqual(mock_sync.call_count, 3)

        serialized = str(snapshot)
        self.assertNotIn("SECRET_SERP_KEY_1", serialized)
        self.assertNotIn("SECRET_SERP_KEY_2", serialized)
        self.assertNotIn("SECRET_HUNTER_KEY", serialized)


class TestDailyBudgetPacerAndGlobalMarkets(unittest.TestCase):
    def test_pacer_enforces_450_serp_auto_cap_and_990_brave_cap(self):
        dec14 = datetime(2026, 12, 14, 18, 0, tzinfo=timezone.utc)

        # Fresh headroom: schedules balanced non-zero SerpApi + Brave lanes within caps
        snap_fresh = {
            "serpapi": {
                "calls_used": 29,
                "monthly_limit": 500,
                "metadata": {
                    "keys": {
                        "key1": {"used": 29, "limit": 250, "left": 221, "renewal_day": 3},
                        "key2": {"used": 0, "limit": 250, "left": 250, "renewal_day": 8},
                    }
                },
            },
            "brave": {"calls_used": 3, "monthly_limit": 1000, "metadata": {}},
        }
        budget_fresh = tracker.compute_run_budget(
            usage_snapshot=snap_fresh,
            runs_per_day=3,
            serpapi_total_limit=500,
            now=dec14,
        )
        self.assertEqual(budget_fresh["serpapi_auto_cap"], 450)
        self.assertEqual(budget_fresh["serpapi_manual_reserve"], 50)
        self.assertEqual(budget_fresh["serpapi_remaining_auto"], 421)
        self.assertEqual(budget_fresh["brave_auto_cap"], 990)
        self.assertGreaterEqual(budget_fresh["serpapi_targets"], 1)
        self.assertGreaterEqual(budget_fresh["brave_targets"], 1)
        self.assertLessEqual(budget_fresh["serpapi_targets"], budget_fresh["serpapi_remaining_auto"])
        self.assertLessEqual(budget_fresh["brave_targets"], budget_fresh["brave_remaining_auto"])

        # At SerpApi 450/500: automated SerpApi stops at 0 while leaving 50 manual credits untouched
        snap_at_reserve = {
            "serpapi": {"calls_used": 450, "monthly_limit": 500, "metadata": {}},
            "brave": {"calls_used": 990, "monthly_limit": 1000, "metadata": {}},
        }
        budget_capped = tracker.compute_run_budget(
            usage_snapshot=snap_at_reserve,
            runs_per_day=3,
            serpapi_total_limit=500,
            now=dec14,
        )
        self.assertEqual(budget_capped["serpapi_targets"], 0)
        self.assertEqual(budget_capped["brave_targets"], 0)

    def test_global_markets_sync_and_us_europe_rotation(self):
        self.assertEqual(len(niches_bank.US_CITIES), 20)
        self.assertEqual(len(niches_bank.EUROPE_CITIES), 24)
        self.assertEqual(len(niches_bank.DEFAULT_TARGET_CITIES), 44)
        self.assertEqual(
            len(niches_bank.DEFAULT_TARGET_CITIES),
            len({c.lower() for c in niches_bank.DEFAULT_TARGET_CITIES}),
        )

        # Verify alternating US + UK/Europe market rotation in suggest_fresh_targets
        sample = niches_bank.suggest_fresh_targets(existing_pairs=[], limit=6)
        cities_returned = [row["city"] for row in sample]
        self.assertTrue(any(c in niches_bank.US_CITIES for c in cities_returned))
        self.assertTrue(any(c in niches_bank.EUROPE_CITIES for c in cities_returned))

        # Verify TypeScript bank matches Python DEFAULT_TARGET_CITIES identically
        ts_path = os.path.join(config.BASE_DIR, "web", "src", "data", "nichesBank.ts")
        with open(ts_path, "r", encoding="utf-8") as f:
            ts_src = f.read()
        us_block = ts_src.split("export const US_CITIES")[1].split("export const EUROPE_CITIES")[0]
        eu_block = ts_src.split("export const EUROPE_CITIES")[1].split("export const CITY_REGIONS")[0]
        ts_us = re.findall(r'"([^"]+)"', us_block)
        ts_eu = re.findall(r'"([^"]+)"', eu_block)
        self.assertEqual(ts_us, niches_bank.US_CITIES)
        self.assertEqual(ts_eu, niches_bank.EUROPE_CITIES)

    def test_proposals_04_shared_db_isolation_and_table_free_verifier(self):
        mig_path = os.path.join(config.BASE_DIR, "proposals", "04_quota_sync_and_dual_serp.sql")
        ver_path = os.path.join(config.BASE_DIR, "proposals", "04_quota_sync_postverify.sql")
        with open(mig_path, "r", encoding="utf-8") as f:
            mig_sql = f.read()
        with open(ver_path, "r", encoding="utf-8") as f:
            ver_sql = f.read()

        mig_upper = "\n".join(l for l in mig_sql.splitlines() if not l.lstrip().startswith("--")).upper()
        ver_upper = "\n".join(l for l in ver_sql.splitlines() if not l.lstrip().startswith("--")).upper()

        for forbidden in ("PUBLIC.", "CADENCE.", "CREATE EXTENSION", "DROP SCHEMA", "CREATE TRIGGER"):
            self.assertNotIn(forbidden, mig_upper)
            self.assertNotIn(forbidden, ver_upper)

        self.assertEqual(mig_sql.count("PERFORM prospectiq.assert_owner_rpc_access();"), 3)
        self.assertEqual(mig_sql.count("SET search_path = pg_catalog, prospectiq, auth"), 3)
        self.assertNotIn("LEAST(Q.MONTHLY_LIMIT", mig_upper)
        self.assertIn("GREATEST(Q.MONTHLY_LIMIT", mig_upper)
        self.assertNotIn("CREATE TABLE", ver_upper)
        self.assertNotIn("CREATE TEMP TABLE", ver_upper)
        self.assertIn("FROM jsonb_to_recordset(", ver_sql)


if __name__ == "__main__":
    unittest.main(verbosity=2)
