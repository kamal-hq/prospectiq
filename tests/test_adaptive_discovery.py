"""
Adaptive Discovery, Yield Scoring & Evergreen Niches Bank Tests — tests/test_adaptive_discovery.py

Covers completely offline (zero paid API calls, zero live DB writes):
1. `compute_target_yield_update` (fresh/productive vs high-duplicate vs zero-result vs 1-lead runs)
2. `is_target_cooled_down` and `rank_target_queue` filtering & priority ordering
3. `engine.main` manual-mode auto-cursor lookup, cooldown skipping, explicit `--start`, `--force-saturated`
4. Graceful pre-migration fallback in `database.record_target_yield`
5. `engine.niches_bank` coverage, uniqueness, banned-category exclusion, and Py/TS synchronization
6. Static Shared-DB isolation & table-free verification check on `proposals/03_*.sql`
"""

from datetime import datetime, timedelta, timezone
import os
import re
import unittest
from unittest.mock import MagicMock, patch

from engine import config, database, niches_bank
from engine import main as app_main
from engine.models import ContactEnrichment, LeadScore, RawCandidate, SiteAudit


class TestAdaptiveYieldScoringAndQueueRanking(unittest.TestCase):
    def setUp(self):
        self.fixed_now = datetime(2026, 12, 5, 12, 0, 0, tzinfo=timezone.utc)

    def test_productive_run_resets_streak_and_improves_priority(self):
        row = {"id": "tq-1", "priority": 5, "consecutive_low_yield": 1, "next_page_offset": 20}
        decision = database.compute_target_yield_update(
            current_row=row,
            discovered=20,
            inserted=16,
            updated=0,
            duplicates=4,
            requested_max=20,
            now=self.fixed_now,
        )
        self.assertEqual(decision["last_duplicate_rate"], 0.2)
        self.assertEqual(decision["consecutive_low_yield"], 0)
        self.assertEqual(decision["priority"], 4)
        self.assertIsNone(decision["cooldown_until"])
        self.assertFalse(decision["exhausted"])
        self.assertEqual(decision["page_step"], 20)

    def test_high_duplicate_two_strike_triggers_14_day_cooldown(self):
        # Strike 1: >= 80% dupes increments streak without cooldown yet
        strike1 = database.compute_target_yield_update(
            current_row={"priority": 5, "consecutive_low_yield": 0},
            discovered=20,
            inserted=2,
            updated=0,
            duplicates=18,
            requested_max=20,
            now=self.fixed_now,
        )
        self.assertEqual(strike1["last_duplicate_rate"], 0.9)
        self.assertEqual(strike1["consecutive_low_yield"], 1)
        self.assertIsNone(strike1["cooldown_until"])
        self.assertFalse(strike1["exhausted"])
        self.assertEqual(strike1["page_step"], 20)

        # Strike 2: 2nd consecutive high-dup run triggers 14-day cooldown and priority penalty
        strike2 = database.compute_target_yield_update(
            current_row={"priority": 5, "consecutive_low_yield": 1},
            discovered=20,
            inserted=1,
            updated=0,
            duplicates=19,
            requested_max=20,
            now=self.fixed_now,
        )
        self.assertEqual(strike2["consecutive_low_yield"], 2)
        self.assertEqual(strike2["priority"], 7)
        self.assertFalse(strike2["exhausted"])
        expected_until = (self.fixed_now + timedelta(days=14)).isoformat()
        self.assertEqual(strike2["cooldown_until"], expected_until)

    def test_zero_results_marks_exhausted_with_30_day_cooldown_and_zero_step(self):
        decision = database.compute_target_yield_update(
            current_row={"priority": 4, "consecutive_low_yield": 0},
            discovered=0,
            inserted=0,
            updated=0,
            duplicates=0,
            requested_max=20,
            now=self.fixed_now,
        )
        self.assertTrue(decision["exhausted"])
        self.assertEqual(decision["page_step"], 0)
        self.assertEqual(decision["priority"], 7)
        self.assertEqual(
            decision["cooldown_until"],
            (self.fixed_now + timedelta(days=30)).isoformat(),
        )

    def test_single_productive_lead_does_not_falsely_mark_exhausted(self):
        decision = database.compute_target_yield_update(
            current_row={"priority": 5, "next_page_offset": 20},
            discovered=1,
            inserted=1,
            updated=0,
            duplicates=0,
            requested_max=10,
            now=self.fixed_now,
        )
        self.assertFalse(decision["exhausted"])
        self.assertEqual(decision["page_step"], 20)

    def test_is_target_cooled_down_and_rank_target_queue_order(self):
        future_iso = (self.fixed_now + timedelta(days=5)).isoformat()
        past_iso = (self.fixed_now - timedelta(days=1)).isoformat()

        self.assertEqual(
            database.is_target_cooled_down({"cooldown_until": future_iso}, now=self.fixed_now),
            (True, "cooldown"),
        )
        self.assertEqual(
            database.is_target_cooled_down({"exhausted": True}, now=self.fixed_now),
            (True, "exhausted"),
        )
        self.assertEqual(
            database.is_target_cooled_down(
                {"cooldown_until": past_iso, "exhausted": False}, now=self.fixed_now
            ),
            (False, ""),
        )

        rows = [
            {
                "id": "high-dup-cooled",
                "last_scraped_at": "2026-12-01T00:00:00+00:00",
                "last_duplicate_rate": 0.95,
                "consecutive_low_yield": 2,
                "cooldown_until": future_iso,
                "priority": 1,
            },
            {
                "id": "exhausted-row",
                "last_scraped_at": "2026-12-01T00:00:00+00:00",
                "exhausted": True,
                "priority": 1,
            },
            {
                "id": "streak-penalized",
                "last_scraped_at": "2026-12-02T00:00:00+00:00",
                "last_duplicate_rate": 0.85,
                "consecutive_low_yield": 1,
                "priority": 1,
            },
            {
                "id": "healthy-row",
                "last_scraped_at": "2026-12-03T00:00:00+00:00",
                "last_duplicate_rate": 0.15,
                "consecutive_low_yield": 0,
                "priority": 4,
            },
            {
                "id": "never-scraped",
                "last_scraped_at": None,
                "priority": 5,
            },
        ]
        ranked = database.rank_target_queue(rows, limit=3, now=self.fixed_now)
        self.assertEqual([r["id"] for r in ranked], ["never-scraped", "healthy-row", "streak-penalized"])

        # All cooled down -> empty list so cron spends 0 SerpApi credits
        all_cooled = database.rank_target_queue(rows[:2], limit=2, now=self.fixed_now)
        self.assertEqual(all_cooled, [])

    def test_record_target_yield_gracefully_handles_missing_migration(self):
        fake_schema = MagicMock()
        fake_schema.rpc.return_value.execute.side_effect = RuntimeError(
            "function record_target_yield does not exist"
        )
        fake_schema.table.return_value.update.return_value.eq.return_value.execute.side_effect = (
            RuntimeError("column last_duplicate_rate does not exist")
        )

        with patch.object(database, "is_cloud_enabled", return_value=True), \
             patch.object(database, "get_supabase_schema_client", return_value=fake_schema):
            decision = database.record_target_yield(
                target_id="tq-1",
                discovered=20,
                inserted=15,
                updated=0,
                duplicates=5,
                requested_max=20,
            )

        self.assertEqual(decision["last_duplicate_rate"], 0.25)
        self.assertEqual(decision["page_step"], 20)


class TestMainManualAutoCursorAndCooldown(unittest.TestCase):
    def _mock_pipeline(self):
        audit = SiteAudit(website_found=False, website_status="NO_WEBSITE", http_status="NO_URL")
        contacts = ContactEnrichment(email_status="NOT_ATTEMPTED", social_status="NOT_ATTEMPTED")
        score = LeadScore(
            opportunity_score=85,
            pitch_tier="HOT",
            pitch_angle="NO_WEBSITE",
            pitch_summary="Hot lead",
        )
        return audit, contacts, score

    def test_manual_mode_uses_persisted_cursor_skips_cooldown_and_records_yield(self):
        future_iso = (datetime.now(timezone.utc) + timedelta(days=7)).isoformat()
        audit, contacts, score = self._mock_pipeline()

        fresh_candidate = RawCandidate(
            place_id="p_new_1",
            business_name="Lone Star Roofers",
            city="Dallas, TX",
            industry="Roofing",
        )
        dup_candidate = RawCandidate(
            place_id="p_dup_1",
            business_name="Repeat Roofers",
            city="Dallas, TX",
            industry="Roofing",
        )

        queue_lookup = {
            ("Houston, TX", "Roofing"): {
                "id": "tq-houston-roofing",
                "city": "Houston, TX",
                "industry": "Roofing",
                "next_page_offset": 60,
                "cooldown_until": future_iso,
                "exhausted": False,
                "priority": 7,
            },
            ("Dallas, TX", "Roofing"): {
                "id": "tq-dallas-roofing",
                "city": "Dallas, TX",
                "industry": "Roofing",
                "next_page_offset": 20,
                "cooldown_until": None,
                "exhausted": False,
                "priority": 3,
            },
        }

        with patch.object(database, "is_cloud_enabled", return_value=True), \
             patch.object(database, "init_db"), \
             patch.object(
                 database,
                 "get_or_create_target_queue_row",
                 side_effect=lambda city, industry, max_results_per_run=20: queue_lookup[(city, industry)],
             ), \
             patch.object(database, "create_scrape_job", return_value="job-manual-1"), \
             patch.object(database, "update_scrape_job_progress"), \
             patch.object(database, "finish_scrape_job"), \
             patch.object(database, "is_duplicate", side_effect=[False, True]), \
             patch.object(database, "upsert_lead_with_status", return_value="inserted"), \
             patch.object(database, "advance_target_cursor") as mock_advance, \
             patch.object(database, "record_target_yield") as mock_record_yield, \
             patch("engine.discovery.discover_leads", return_value=[fresh_candidate, dup_candidate]) as mock_discover, \
             patch("engine.validator.validate_url", return_value=audit), \
             patch("engine.extractor.extract_contacts", return_value=contacts), \
             patch("engine.scorer.score_lead", return_value=score):
            app_main.main([
                "--live",
                "--cities", "Houston, TX | Dallas, TX",
                "--niches", "Roofing",
                "--max-results", "20",
                "--trigger-source", "MANUAL_UI",
            ])

        # Cooled-down Houston/Roofing was skipped; only Dallas/Roofing ran starting at offset=20
        mock_discover.assert_called_once_with(
            city="Dallas, TX",
            industry="Roofing",
            max_results=20,
            start=20,
        )
        mock_advance.assert_called_once_with("tq-dallas-roofing", leads_found=2, page_step=20)
        mock_record_yield.assert_called_once()
        yield_kwargs = mock_record_yield.call_args.kwargs
        self.assertEqual(yield_kwargs["target_id"], "tq-dallas-roofing")
        self.assertEqual(yield_kwargs["discovered"], 2)
        self.assertEqual(yield_kwargs["inserted"], 1)
        self.assertEqual(yield_kwargs["duplicates"], 1)

    def test_explicit_start_zero_honors_override(self):
        audit, contacts, score = self._mock_pipeline()
        candidate = RawCandidate(
            place_id="p_explicit_1",
            business_name="Explicit Start HVAC",
            city="Austin, TX",
            industry="HVAC",
        )

        with patch.object(database, "is_cloud_enabled", return_value=True), \
             patch.object(database, "init_db"), \
             patch.object(database, "get_or_create_target_queue_row") as mock_lookup, \
             patch.object(database, "create_scrape_job", return_value="job-manual-2"), \
             patch.object(database, "update_scrape_job_progress"), \
             patch.object(database, "finish_scrape_job"), \
             patch.object(database, "is_duplicate", return_value=False), \
             patch.object(database, "upsert_lead_with_status", return_value="inserted"), \
             patch("engine.discovery.discover_leads", return_value=[candidate]) as mock_discover, \
             patch("engine.validator.validate_url", return_value=audit), \
             patch("engine.extractor.extract_contacts", return_value=contacts), \
             patch("engine.scorer.score_lead", return_value=score):
            app_main.main([
                "--live",
                "--cities", "Austin, TX",
                "--niches", "HVAC",
                "--start", "0",
                "--max-results", "20",
            ])

        mock_lookup.assert_not_called()
        mock_discover.assert_called_once_with(
            city="Austin, TX",
            industry="HVAC",
            max_results=20,
            start=0,
        )

    def test_force_saturated_overrides_cooldown(self):
        future_iso = (datetime.now(timezone.utc) + timedelta(days=7)).isoformat()
        audit, contacts, score = self._mock_pipeline()
        candidate = RawCandidate(
            place_id="p_force_1",
            business_name="Force Scrape Plumbing",
            city="Houston, TX",
            industry="Plumbing",
        )
        cooled_row = {
            "id": "tq-cooled",
            "city": "Houston, TX",
            "industry": "Plumbing",
            "next_page_offset": 80,
            "cooldown_until": future_iso,
            "exhausted": False,
            "priority": 9,
        }

        with patch.object(database, "is_cloud_enabled", return_value=True), \
             patch.object(database, "init_db"), \
             patch.object(database, "get_or_create_target_queue_row", return_value=cooled_row), \
             patch.object(database, "create_scrape_job", return_value="job-force-1"), \
             patch.object(database, "update_scrape_job_progress"), \
             patch.object(database, "finish_scrape_job"), \
             patch.object(database, "is_duplicate", return_value=False), \
             patch.object(database, "upsert_lead_with_status", return_value="inserted"), \
             patch.object(database, "advance_target_cursor") as mock_advance, \
             patch.object(database, "record_target_yield") as mock_yield, \
             patch("engine.discovery.discover_leads", return_value=[candidate]) as mock_discover, \
             patch("engine.validator.validate_url", return_value=audit), \
             patch("engine.extractor.extract_contacts", return_value=contacts), \
             patch("engine.scorer.score_lead", return_value=score):
            app_main.main([
                "--live",
                "--cities", "Houston, TX",
                "--niches", "Plumbing",
                "--force-saturated",
            ])

        mock_discover.assert_called_once_with(
            city="Houston, TX",
            industry="Plumbing",
            max_results=20,
            start=80,
        )
        mock_advance.assert_called_once()
        mock_yield.assert_called_once()


class TestEvergreenNichesBankAndProposals(unittest.TestCase):
    def test_evergreen_niches_bank_integrity_and_filtering(self):
        names = [item["name"] for item in niches_bank.EVERGREEN_NICHES]
        lowered = [n.lower() for n in names]

        self.assertGreaterEqual(len(names), 150)
        self.assertLessEqual(len(names), 190)
        self.assertEqual(len(names), len(set(lowered)))

        present_verticals = {item["vertical"] for item in niches_bank.EVERGREEN_NICHES}
        self.assertEqual(present_verticals, set(niches_bank.VERTICALS))
        self.assertEqual(len(niches_bank.VERTICALS), 9)

        banned = ["1000 calorie diet", "wholesale", "amusement parks", "escorts", "cemeteries"]
        joined = " || ".join(lowered)
        for bad in banned:
            self.assertNotIn(bad, joined)

        # suggest_fresh_targets excludes existing pairs (case-insensitive) and prefers HIGH tier
        existing = [("houston, tx", "plumbing"), ("Houston, TX", "HVAC")]
        suggestions = niches_bank.suggest_fresh_targets(
            existing_pairs=existing,
            cities=["Houston, TX", "Austin, TX"],
            limit=5,
        )
        self.assertEqual(len(suggestions), 5)
        for item in suggestions:
            self.assertEqual(item["ticket_tier"], "HIGH")
            self.assertNotIn((item["city"].lower(), item["industry"].lower()), {
                ("houston, tx", "plumbing"),
                ("houston, tx", "hvac"),
            })

    def test_python_and_typescript_niche_banks_are_in_sync(self):
        ts_path = os.path.join(config.BASE_DIR, "web", "src", "data", "nichesBank.ts")
        with open(ts_path, "r", encoding="utf-8") as f:
            ts_src = f.read()

        body = ts_src.split("export const EVERGREEN_NICHES")[1].split("export function suggestFreshPairs")[0]
        ts_names = re.findall(r'name:\s*"([^"]+)"', body)
        py_names = [item["name"] for item in niches_bank.EVERGREEN_NICHES]
        self.assertEqual(ts_names, py_names)

    def test_proposals_03_shared_db_isolation_and_table_free_verifier(self):
        migration_path = os.path.join(config.BASE_DIR, "proposals", "03_adaptive_queue_telemetry.sql")
        verify_path = os.path.join(config.BASE_DIR, "proposals", "03_adaptive_queue_postverify.sql")

        with open(migration_path, "r", encoding="utf-8") as f:
            mig_sql = f.read()
        with open(verify_path, "r", encoding="utf-8") as f:
            ver_sql = f.read()

        mig_upper = "\n".join(
            l for l in mig_sql.splitlines() if not l.lstrip().startswith("--")
        ).upper()
        ver_upper = "\n".join(
            l for l in ver_sql.splitlines() if not l.lstrip().startswith("--")
        ).upper()

        for forbidden in ("PUBLIC.", "CADENCE.", "CREATE EXTENSION", "DROP SCHEMA", "CREATE TRIGGER"):
            self.assertNotIn(forbidden, mig_upper)
            self.assertNotIn(forbidden, ver_upper)

        self.assertIn("PERFORM prospectiq.assert_owner_rpc_access();", mig_sql)
        self.assertIn("SET search_path = pg_catalog, prospectiq, auth", mig_sql)
        self.assertIn("FROM PUBLIC, anon;", mig_sql)
        self.assertIn("TO authenticated, service_role;", mig_sql)

        # Table-free SQL Editor guarantee
        self.assertNotIn("CREATE TABLE", ver_upper)
        self.assertNotIn("CREATE TEMP TABLE", ver_upper)
        self.assertIn("FROM jsonb_to_recordset(", ver_sql)

    def test_page4_depth_cap_and_page3_deep_low_yield_exit(self):
        fixed_now = datetime(2026, 12, 21, 13, 0, tzinfo=timezone.utc)

        # Page 4 (offset=60): stops advancing and marks exhausted with 30-day cooldown
        page4 = database.compute_target_yield_update(
            current_row={"priority": 4, "next_page_offset": 60, "consecutive_low_yield": 0},
            discovered=20,
            inserted=10,
            updated=0,
            duplicates=10,
            requested_max=20,
            now=fixed_now,
        )
        self.assertTrue(page4["exhausted"])
        self.assertEqual(page4["page_step"], 0)
        self.assertEqual(
            page4["cooldown_until"],
            (fixed_now + timedelta(days=30)).isoformat(),
        )

        # Page 3 (offset=40) with 75% duplicates: immediate 14-day cooldown & page_step=0
        page3 = database.compute_target_yield_update(
            current_row={"priority": 4, "next_page_offset": 40, "consecutive_low_yield": 0},
            discovered=20,
            inserted=5,
            updated=0,
            duplicates=15,
            requested_max=20,
            now=fixed_now,
        )
        self.assertFalse(page3["exhausted"])
        self.assertEqual(page3["page_step"], 0)
        self.assertGreaterEqual(page3["consecutive_low_yield"], 2)
        self.assertEqual(
            page3["cooldown_until"],
            (fixed_now + timedelta(days=14)).isoformat(),
        )

    def test_rank_target_queue_diversifies_cities_and_industries(self):
        rows = [
            {"id": "p1", "city": "Houston, TX", "industry": "Plumbing", "last_scraped_at": None, "priority": 1},
            {"id": "p2", "city": "London, UK", "industry": "Plumbing", "last_scraped_at": None, "priority": 2},
            {"id": "p3", "city": "Berlin, Germany", "industry": "Plumbing", "last_scraped_at": None, "priority": 3},
            {"id": "p4", "city": "Houston, TX", "industry": "HVAC", "last_scraped_at": None, "priority": 4},
            {"id": "r1", "city": "Austin, TX", "industry": "Roofing", "last_scraped_at": None, "priority": 5},
            {"id": "d1", "city": "Paris, France", "industry": "Dentists", "last_scraped_at": None, "priority": 5},
        ]
        selected = database.rank_target_queue(rows, limit=3)
        self.assertEqual([r["id"] for r in selected], ["p1", "r1", "d1"])
        self.assertEqual(len({r["city"] for r in selected}), 3)
        self.assertEqual(len({r["industry"] for r in selected}), 3)

    def test_suggest_fresh_targets_rotates_diagonally_across_verticals_and_cities(self):
        suggestions = niches_bank.suggest_fresh_targets(existing_pairs=[], limit=9)
        self.assertEqual(len(suggestions), 9)
        self.assertEqual(len({s["city"] for s in suggestions}), 9)
        self.assertEqual(len({s["industry"] for s in suggestions}), 9)
        self.assertEqual(len({s["vertical"] for s in suggestions}), 9)
        self.assertTrue(any(s["city"] in niches_bank.US_CITIES for s in suggestions))
        self.assertTrue(any(s["city"] in niches_bank.EUROPE_CITIES for s in suggestions))


if __name__ == "__main__":
    unittest.main(verbosity=2)
