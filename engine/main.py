"""
CLI & GitHub Actions Orchestrator — main.py

Central pipeline orchestrator and CLI interface for ProspectIQ v3.0.
Single responsibility: Parse CLI/CI arguments, manage cloud scrape_jobs & target_queue
lifecycle when Supabase is configured, orchestrate sequential typed data flow across
modules (discovery -> pre-scrape dedup -> validator -> extractor -> scorer -> models ->
database), render ASCII-safe progress, and print summary metrics.
Contains NO business logic, NO direct HTTP calls, and NO HTML parsing.
"""

import argparse
from datetime import datetime, timezone
import json
import os
import sys
import time
from typing import Any, Dict, List, Optional, Tuple

from colorama import Fore, Style, init as colorama_init

from engine import config, database, discovery, extractor, scorer, tracker, validator
from engine.logger import setup_logger
from engine.models import BusinessLead, RawCandidate

colorama_init(autoreset=True)
log = setup_logger("main")

BANNER = f"""
{Fore.CYAN}+==================================================================+
|                                                                  |
|   {Fore.WHITE}*  ProspectIQ v3.0 -- Agency Lead Intelligence Engine  *{Fore.CYAN}         |
|   {Fore.YELLOW}   Muhammad Kamal -- Automated Prospecting Pipeline{Fore.CYAN}            |
|                                                                  |
+==================================================================+{Style.RESET_ALL}
"""


def _parse_multi_value_arg(raw_values: List[str]) -> List[str]:
    """
    Parse CLI or GitHub Actions workflow_dispatch list inputs without splitting
    city names containing commas (e.g. 'Houston, TX').

    Supported formats:
      - Standard CLI tokens:  ['Houston, TX', 'Austin, TX']
      - JSON array string:    ['["Houston, TX", "Austin, TX"]']
      - Pipe/semicolon list:  ['Houston, TX | Austin, TX'] or ['Houston, TX; Austin, TX']
    """
    parsed: List[str] = []
    for item in raw_values:
        text = (item or "").strip()
        if not text:
            continue
        if text.startswith("[") and text.endswith("]"):
            try:
                loaded = json.loads(text)
                if isinstance(loaded, list):
                    for entry in loaded:
                        val = str(entry).strip()
                        if val:
                            parsed.append(val)
                    continue
            except Exception:
                pass
        if "|" in text:
            parsed.extend(part.strip() for part in text.split("|") if part.strip())
        elif ";" in text:
            parsed.extend(part.strip() for part in text.split(";") if part.strip())
        else:
            parsed.append(text)
    return parsed


def _get_github_run_url() -> Optional[str]:
    """Construct the GitHub Actions run URL when executing inside GitHub Actions CI."""
    server = os.getenv("GITHUB_SERVER_URL", "").strip().rstrip("/")
    repo = os.getenv("GITHUB_REPOSITORY", "").strip().strip("/")
    run_id = os.getenv("GITHUB_RUN_ID", "").strip()
    if server and repo and run_id:
        return f"{server}/{repo}/actions/runs/{run_id}"
    return None


def _build_mock_candidates() -> List[RawCandidate]:
    """
    Offline mock dataset exercising all v3.0 anti-garbage paths:
    live site, no-website hot lead, Facebook-only social split, broken 404, and franchise flag.
    """
    raw_items = [
        {
            "place_id": "mock_place_001",
            "business_name": "Bayou City Rooter",
            "city": "Houston, TX",
            "industry": "Plumbing",
            "phone": "(713) 555-0184",
            "address": "1919 N Loop W, Houston, TX 77008",
            "rating": 4.9,
            "reviews_count": 214,
            "raw_url": None,
        },
        {
            "place_id": "mock_place_002",
            "business_name": "Plumb Masters TX",
            "city": "Austin, TX",
            "industry": "Plumbing",
            "phone": "(512) 555-0147",
            "address": "4401 Freidrich Ln, Austin, TX 78744",
            "rating": 4.8,
            "reviews_count": 162,
            "raw_url": "https://m.facebook.com/plumb.masters/?utm_source=gmb",
        },
        {
            "place_id": "mock_place_003",
            "business_name": "Apex Plumbing Pros",
            "city": "Dallas, TX",
            "industry": "Plumbing",
            "phone": "(214) 555-0192",
            "address": "2727 Irving Blvd, Dallas, TX 75207",
            "rating": 4.7,
            "reviews_count": 95,
            "raw_url": "https://example.com/?utm_source=google&utm_medium=gmb",
        },
        {
            "place_id": "mock_place_004",
            "business_name": "GreenLeaf Lawn Care",
            "city": "San Antonio, TX",
            "industry": "Landscaping",
            "phone": "(210) 555-0133",
            "address": "1040 Broadway, San Antonio, TX 78215",
            "rating": 4.6,
            "reviews_count": 78,
            "raw_url": "https://httpbin.org/status/404",
        },
        {
            "place_id": "mock_place_005",
            "business_name": "Service Experts Heating & Air",
            "city": "Miami, FL",
            "industry": "HVAC",
            "phone": "(305) 555-0199",
            "address": "8325 NW 64th St, Miami, FL 33166",
            "rating": 4.5,
            "reviews_count": 410,
            "raw_url": "https://example.org",
        },
    ]

    candidates: List[RawCandidate] = []
    for item in raw_items:
        clean_url, prefilled_socials, is_agg = discovery.classify_candidate_url(item["raw_url"])
        if is_agg:
            clean_url = None
        domain = discovery.extract_root_domain(clean_url)
        candidates.append(
            RawCandidate(
                place_id=item["place_id"],
                business_name=item["business_name"],
                city=item["city"],
                industry=item["industry"],
                phone=item["phone"],
                address=item["address"],
                rating=item["rating"],
                reviews_count=item["reviews_count"],
                is_franchise=discovery._is_franchise(item["business_name"], domain),
                website_url=clean_url,
                prefilled_socials=prefilled_socials,
            )
        )
    return candidates


def render_progress_bar(current: int, total: int, business_name: str) -> None:
    """Render a dynamic pure-ASCII progress bar in stdout."""
    bar_width = 30
    filled = int(bar_width * current / total) if total > 0 else 0
    bar = "#" * filled + "-" * (bar_width - filled)
    pct = (current / total) * 100 if total > 0 else 0.0
    color = Fore.GREEN if pct >= 80 else Fore.YELLOW if pct >= 40 else Fore.CYAN

    sys.stdout.write(
        f"\r  {color}[{bar}] {pct:5.1f}%{Style.RESET_ALL}  "
        f"({current}/{total})  {Fore.WHITE}Evaluating:{Style.RESET_ALL} {business_name[:32]:<32}"
    )
    sys.stdout.flush()
    if current == total:
        sys.stdout.write("\n")


def print_summary_table(summary: Dict[str, Any], elapsed_seconds: float) -> None:
    """Render an ASCII execution summary table."""
    print(f"\n{Fore.CYAN}+-----------------------------------------------------------+")
    print("|               PROSPECTIQ v3.0 RUN SUMMARY                 |")
    print("+-----------------------------------------------+-----------+")
    print("| Metric                                        | Value     |")
    print("+-----------------------------------------------+-----------+")
    print(f"| Leads Discovered                              | {summary['leads_discovered']:<9} |")
    print(f"| Total Leads Processed                         | {summary['total_processed']:<9} |")
    ins_upd_cell = f"{summary['leads_inserted']}/{summary['leads_updated']}"
    print(f"| Leads Inserted / Updated                      | {ins_upd_cell:<9} |")
    print(f"| Hot Agency Pitches (80+ Score)                | {summary['hot_pitches']:<9} |")
    print(f"| Warm Agency Pitches (50-79 Score)             | {summary['warm_pitches']:<9} |")
    print(f"| Websites Live                                 | {summary['website_live']:<9} |")
    print(f"| Websites WAF Protected (403/CF)               | {summary['website_waf']:<9} |")
    print(f"| No Website / Broken / Parked                  | {summary['website_missing']:<9} |")
    email_cell = f"{summary['email_found']} ({summary['email_mx_valid']} MX)"
    print(f"| Emails Found (MX Verified)                    | {email_cell:<9} |")
    print(f"| Social Profiles Found                         | {summary['socials_found']:<9} |")
    print(f"| Blocked Extractions                           | {summary['blocked']:<9} |")
    print(f"| API Quota Exhausted Events                    | {summary['quota_exhausted']:<9} |")
    print(f"| Skipped Duplicates (Pre-Scrape)               | {summary['skipped_duplicates']:<9} |")
    print(f"| Total Elapsed Duration                        | {elapsed_seconds:>7.2f}s   |")
    print(f"+-----------------------------------------------+-----------+{Style.RESET_ALL}\n")


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="ProspectIQ v3.0 -- Automated Agency Lead Intelligence Engine",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "--live",
        action="store_true",
        help="Enable live search discovery via SerpApi / Brave Search APIs (default: offline mock mode)",
    )
    parser.add_argument(
        "--cities",
        nargs="+",
        default=config.TARGET_CITIES,
        help="Target city or cities for discovery (supports CLI tokens, JSON array, or '|'-delimited string)",
    )
    parser.add_argument(
        "--niches",
        nargs="+",
        default=config.TARGET_NICHES,
        help="Target industry niches (supports CLI tokens, JSON array, or '|'-delimited string)",
    )
    parser.add_argument(
        "--max-results",
        type=int,
        default=20,
        help="Maximum leads to fetch per city x niche query (default: 20)",
    )
    parser.add_argument(
        "--start",
        type=int,
        default=None,
        help="Optional explicit Google Maps offset override; omit to use adaptive target_queue cursor",
    )
    parser.add_argument(
        "--force-saturated",
        action="store_true",
        help="Bypass adaptive cooldown/exhaustion guard and force scraping saturated targets",
    )
    parser.add_argument(
        "--queue",
        action="store_true",
        help="Cloud cron mode: pull enabled targets from Supabase prospectiq.target_queue and advance pagination cursors",
    )
    parser.add_argument(
        "--queue-limit",
        type=int,
        default=2,
        help="Maximum target_queue rows to process per --queue run (default: 2)",
    )
    parser.add_argument(
        "--auto-pace",
        action="store_true",
        help="Automatically pace queue targets across SerpApi (450 auto/50 manual) & Brave (990 auto) monthly caps",
    )
    parser.add_argument(
        "--auto-replenish",
        action="store_true",
        help="Auto-seed fresh US + UK/Europe Evergreen Niches targets into target_queue when eligible targets run low",
    )
    parser.add_argument(
        "--runs-per-day",
        type=int,
        default=3,
        help="Scheduled runs per UTC day used for monthly budget pacing (default: 3)",
    )
    parser.add_argument(
        "--sync-quotas",
        action="store_true",
        help="Force 0-credit live quota sync from SerpApi and Hunter account endpoints",
    )
    parser.add_argument(
        "--skip-quota-sync",
        action="store_true",
        help="Skip live 0-credit provider account sync",
    )
    parser.add_argument(
        "--job-id",
        type=str,
        default=None,
        help="Optional UUID of a pre-created QUEUED prospectiq.scrape_jobs row",
    )
    parser.add_argument(
        "--trigger-source",
        choices=["CLI", "CRON", "MANUAL_UI"],
        default="CLI",
        help="Job execution trigger label recorded in prospectiq.scrape_jobs",
    )
    return parser.parse_args(argv)


def _collect_live_candidates(
    args: argparse.Namespace,
    cities: List[str],
    niches: List[str],
) -> Tuple[
    List[RawCandidate],
    List[Dict[str, Any]],
    List[str],
    List[str],
    List[str],
    List[Optional[str]],
]:
    """
    Execute live discovery either from Supabase `target_queue` (`--queue`) or explicit
    `cities x niches` with adaptive auto-cursor lookup and cooldown protection.
    """
    candidates: List[RawCandidate] = []
    candidate_target_ids: List[Optional[str]] = []
    query_records: List[Dict[str, Any]] = []
    errors: List[str] = []

    if args.queue:
        if not database.is_cloud_enabled():
            log.warning("--queue requested without Supabase config; falling back to --cities x --niches.")
        else:
            auto_pace = bool(getattr(args, "auto_pace", False))
            auto_replenish = bool(getattr(args, "auto_replenish", False))
            runs_per_day = int(getattr(args, "runs_per_day", 3) or 3)

            if auto_pace:
                budget = tracker.compute_run_budget(runs_per_day=runs_per_day)
                serp_count = budget["serpapi_targets"]
                brave_count = budget["brave_targets"]
                fetch_limit = serp_count + brave_count
                log.info(
                    f"Auto-paced run budget: serpapi={serp_count} (auto remaining={budget['serpapi_remaining_auto']}, "
                    f"manual reserve={budget['serpapi_manual_reserve']}), "
                    f"brave={brave_count} (auto remaining={budget['brave_remaining_auto']})"
                )
                if fetch_limit <= 0:
                    log.info("All automated SerpApi and Brave cron budgets exhausted for current cycle.")
                    return [], [], [], [], [], []
                if auto_replenish:
                    database.replenish_target_queue_if_needed(
                        min_eligible=max(fetch_limit + 4, 8),
                        max_results_per_run=args.max_results,
                    )
                targets = database.fetch_next_targets(limit=fetch_limit)
                if not targets:
                    log.info("No eligible (active, non-cooled-down) rows found in prospectiq.target_queue.")
                    return [], [], [], [], [], []
                lane_pairs: List[Tuple[Optional[str], Dict[str, Any]]] = (
                    [("serpapi", t) for t in targets[:serp_count]]
                    + [("brave", t) for t in targets[serp_count : serp_count + brave_count]]
                )
            else:
                if auto_replenish:
                    database.replenish_target_queue_if_needed(
                        min_eligible=max(args.queue_limit, 4),
                        max_results_per_run=args.max_results,
                    )
                targets = database.fetch_next_targets(limit=args.queue_limit)
                if not targets:
                    log.info("No eligible (active, non-cooled-down) rows found in prospectiq.target_queue.")
                    return [], [], [], [], [], []
                lane_pairs = [(None, t) for t in targets]

            resolved_cities = [str(t["city"]) for _, t in lane_pairs]
            resolved_niches = [str(t["industry"]) for _, t in lane_pairs]
            print(
                f"{Fore.GREEN}[MODE] Running CLOUD QUEUE MODE across {len(lane_pairs)} queued targets.{Style.RESET_ALL}"
            )
            for lane_provider, target in lane_pairs:
                t_city = str(target["city"])
                t_niche = str(target["industry"])
                t_offset = int(target.get("next_page_offset") or 0)
                t_max = int(target.get("max_results_per_run") or args.max_results)
                t_id = str(target["id"])
                try:
                    if lane_provider is not None:
                        discovered = discovery.discover_leads(
                            city=t_city,
                            industry=t_niche,
                            max_results=t_max,
                            start=t_offset,
                            provider=lane_provider,
                        )
                    else:
                        discovered = discovery.discover_leads(
                            city=t_city,
                            industry=t_niche,
                            max_results=t_max,
                            start=t_offset,
                        )
                    candidates.extend(discovered)
                    candidate_target_ids.extend([t_id] * len(discovered))
                    query_records.append(
                        {
                            "target_id": t_id,
                            "city": t_city,
                            "industry": t_niche,
                            "requested_max": t_max,
                            "start_offset": t_offset,
                            "discovered_count": len(discovered),
                            "current_row": dict(target),
                        }
                    )
                except Exception as exc:
                    msg = f"Discovery error for queued {t_niche} in {t_city}: {exc}"
                    log.error(msg)
                    errors.append(msg)
            return candidates, query_records, resolved_cities, resolved_niches, errors, candidate_target_ids

    start_label = "auto" if args.start is None else str(args.start)
    print(
        f"{Fore.GREEN}[MODE] Running in LIVE DISCOVERY MODE across "
        f"{len(cities)} cities x {len(niches)} niches "
        f"(max={args.max_results}, start={start_label}).{Style.RESET_ALL}"
    )
    use_auto_cursor = args.start is None and database.is_cloud_enabled()
    force_saturated = bool(getattr(args, "force_saturated", False))

    for city in cities:
        for niche in niches:
            target_id: Optional[str] = None
            target_row: Dict[str, Any] = {}
            query_start = 0 if args.start is None else int(args.start)

            if use_auto_cursor:
                fetched_row = database.get_or_create_target_queue_row(
                    city=city,
                    industry=niche,
                    max_results_per_run=args.max_results,
                )
                if fetched_row:
                    target_row = dict(fetched_row)
                    target_id = str(fetched_row["id"]) if fetched_row.get("id") else None
                    cooled_down, reason = database.is_target_cooled_down(fetched_row)
                    if cooled_down and not force_saturated:
                        log.warning(
                            f"Skipping saturated/cooled-down query '{niche}' in '{city}' "
                            f"(reason={reason}) to preserve SerpApi quota."
                        )
                        continue
                    query_start = int(fetched_row.get("next_page_offset") or 0)

            try:
                discovered = discovery.discover_leads(
                    city=city,
                    industry=niche,
                    max_results=args.max_results,
                    start=query_start,
                )
                candidates.extend(discovered)
                candidate_target_ids.extend([target_id] * len(discovered))
                if target_id:
                    query_records.append(
                        {
                            "target_id": target_id,
                            "city": city,
                            "industry": niche,
                            "requested_max": args.max_results,
                            "start_offset": query_start,
                            "discovered_count": len(discovered),
                            "current_row": target_row,
                        }
                    )
            except Exception as exc:
                msg = f"Discovery error for {niche} in {city}: {exc}"
                log.error(msg)
                errors.append(msg)

    return candidates, query_records, cities, niches, errors, candidate_target_ids


def main(argv: Optional[List[str]] = None) -> None:
    print(BANNER)
    args = parse_args(argv)
    cities = _parse_multi_value_arg(args.cities)
    niches = _parse_multi_value_arg(args.niches)

    # Guardrail: never silently fall back to ephemeral SQLite on GitHub Actions or --job-id runs
    if (args.job_id or os.getenv("GITHUB_ACTIONS") == "true") and not database.is_cloud_enabled():
        missing_vars = [
            name
            for name, val in (
                ("SUPABASE_URL / NEXT_PUBLIC_SUPABASE_URL", config.SUPABASE_URL),
                ("SUPABASE_ANON_KEY / NEXT_PUBLIC_SUPABASE_ANON_KEY", config.SUPABASE_ANON_KEY),
                ("SUPABASE_OWNER_EMAIL", config.SUPABASE_OWNER_EMAIL),
                ("SUPABASE_OWNER_PASSWORD", config.SUPABASE_OWNER_PASSWORD),
            )
            if not (val or "").strip()
        ]
        msg = (
            "Cloud persistence is required in GitHub Actions / --job-id runs, but missing: "
            + ", ".join(missing_vars)
        )
        log.error(msg)
        raise RuntimeError(msg)

    database.init_db()
    backend_label = (
        f"Supabase ({config.SUPABASE_SCHEMA})" if database.is_cloud_enabled() else "Local SQLite"
    )
    log.info(f"Database initialized successfully (backend={backend_label}).")

    summary: Dict[str, int] = {
        "leads_discovered": 0,
        "total_processed": 0,
        "leads_inserted": 0,
        "leads_updated": 0,
        "hot_pitches": 0,
        "warm_pitches": 0,
        "website_live": 0,
        "website_waf": 0,
        "website_missing": 0,
        "email_found": 0,
        "email_mx_valid": 0,
        "socials_found": 0,
        "blocked": 0,
        "quota_exhausted": 0,
        "skipped_duplicates": 0,
    }

    start_time = time.time()
    candidates: List[RawCandidate] = []
    candidate_target_ids: List[Optional[str]] = []
    query_records: List[Dict[str, Any]] = []
    errors: List[str] = []
    job_id: Optional[str] = None
    final_status = "COMPLETED"

    should_sync_quotas = bool(
        args.live
        and not getattr(args, "skip_quota_sync", False)
        and (
            getattr(args, "auto_pace", False)
            or getattr(args, "sync_quotas", False)
            or os.getenv("GITHUB_ACTIONS") == "true"
        )
    )

    try:
        if not args.live:
            candidates = _build_mock_candidates()
            candidate_target_ids = [None] * len(candidates)
            job_cities = sorted({c.city for c in candidates})
            job_niches = sorted({c.industry for c in candidates})
            print(
                f"{Fore.YELLOW}[MODE] Running in OFFLINE MOCK MODE ({len(candidates)} test records).{Style.RESET_ALL}"
            )
            if database.is_cloud_enabled() and args.job_id:
                job_id = database.create_scrape_job(
                    trigger_source=args.trigger_source,
                    cities=job_cities,
                    niches=job_niches,
                    max_results_per_query=args.max_results,
                    github_run_url=_get_github_run_url(),
                    job_id=args.job_id,
                )
        else:
            if should_sync_quotas:
                try:
                    tracker.sync_live_provider_quotas()
                except Exception as exc:
                    log.debug(f"Pre-run quota sync skipped: {exc}")

            candidates, query_records, job_cities, job_niches, errors, candidate_target_ids = _collect_live_candidates(
                args, cities, niches
            )
            if database.is_cloud_enabled():
                job_id = database.create_scrape_job(
                    trigger_source=args.trigger_source,
                    cities=job_cities,
                    niches=job_niches,
                    max_results_per_query=args.max_results,
                    github_run_url=_get_github_run_url(),
                    job_id=args.job_id,
                )

        per_target_stats: Dict[str, Dict[str, int]] = {
            str(rec["target_id"]): {
                "discovered": int(rec["discovered_count"]),
                "inserted": 0,
                "updated": 0,
                "duplicates": 0,
            }
            for rec in query_records
            if rec.get("target_id")
        }

        total_candidates = len(candidates)
        summary["leads_discovered"] = total_candidates
        database.update_scrape_job_progress(job_id, summary)
        print(
            f"{Fore.CYAN}[QUEUE] {total_candidates} lead candidates queued for evaluation.{Style.RESET_ALL}\n"
        )

        for idx, candidate in enumerate(candidates, start=1):
            cand_target_id = (
                candidate_target_ids[idx - 1]
                if (idx - 1) < len(candidate_target_ids)
                else None
            )
            render_progress_bar(idx, total_candidates, candidate.business_name)

            try:
                # 1. Pre-Scrape Deduplication across place_id, (name, city), AND root_domain
                if database.is_duplicate(
                    business_name=candidate.business_name,
                    city=candidate.city,
                    place_id=candidate.place_id,
                    website_url=candidate.website_url,
                ):
                    log.info(
                        f"Pre-scrape duplicate skipped: '{candidate.business_name}' in '{candidate.city}'."
                    )
                    summary["skipped_duplicates"] += 1
                    if cand_target_id and cand_target_id in per_target_stats:
                        per_target_stats[cand_target_id]["duplicates"] += 1
                    database.update_scrape_job_progress(job_id, summary)
                    continue

                summary["total_processed"] += 1

                # 2. Web Presence Validation + Digital Health Audit (returns HTML body)
                audit = validator.validate_url(candidate.website_url)
                if audit.website_status == "LIVE":
                    summary["website_live"] += 1
                elif audit.website_status == "WAF_PROTECTED":
                    summary["website_waf"] += 1
                else:
                    summary["website_missing"] += 1

                # 3. Free-First Contact & Social Extraction (reuses audit.html_body!)
                contacts = extractor.extract_contacts(
                    audit=audit,
                    business_name=candidate.business_name,
                    city=candidate.city,
                    prefilled_socials=candidate.prefilled_socials,
                )

                # 4. Deterministic Agency Opportunity Scoring & Pitch Angle
                score_result = scorer.score_lead(candidate, audit, contacts)

                if score_result.pitch_tier == "HOT":
                    summary["hot_pitches"] += 1
                elif score_result.pitch_tier == "WARM":
                    summary["warm_pitches"] += 1
                if contacts.email:
                    summary["email_found"] += 1
                    if contacts.email_mx_valid:
                        summary["email_mx_valid"] += 1
                if any([contacts.linkedin, contacts.instagram, contacts.facebook, contacts.twitter]):
                    summary["socials_found"] += 1
                if contacts.email_status == "BLOCKED" or contacts.social_status == "BLOCKED":
                    summary["blocked"] += 1
                if contacts.email_status == "QUOTA_EXHAUSTED":
                    summary["quota_exhausted"] += 1

                # 5. Assemble Strict BusinessLead Data Contract
                best_phone = candidate.phone or contacts.extracted_phone
                lead = BusinessLead(
                    place_id=candidate.place_id,
                    business_name=candidate.business_name,
                    city=candidate.city,
                    industry=candidate.industry,
                    phone=best_phone,
                    address=candidate.address,
                    rating=candidate.rating,
                    reviews_count=candidate.reviews_count,
                    business_status=candidate.business_status,
                    is_franchise=candidate.is_franchise,
                    timestamp=datetime.now(timezone.utc).isoformat(),
                    website_found=audit.website_found,
                    website_status=audit.website_status,
                    website_url=audit.website_url,
                    root_domain=audit.root_domain,
                    http_status=audit.http_status,
                    has_ssl=audit.has_ssl,
                    is_mobile_friendly=audit.is_mobile_friendly,
                    cms_platform=audit.cms_platform,
                    has_analytics=audit.has_analytics,
                    has_meta_pixel=audit.has_meta_pixel,
                    load_time_ms=audit.load_time_ms,
                    email=contacts.email,
                    email_status=contacts.email_status,
                    email_mx_valid=contacts.email_mx_valid,
                    secondary_emails=contacts.secondary_emails,
                    linkedin=contacts.linkedin,
                    instagram=contacts.instagram,
                    facebook=contacts.facebook,
                    twitter=contacts.twitter,
                    social_status=contacts.social_status,
                    opportunity_score=score_result.opportunity_score,
                    pitch_tier=score_result.pitch_tier,
                    pitch_angle=score_result.pitch_angle,
                    pitch_summary=score_result.pitch_summary,
                )

                # 6. Persist via True UPSERT (Supabase RPC or SQLite)
                outcome = database.upsert_lead_with_status(lead, scrape_job_id=job_id)
                if outcome == "inserted":
                    summary["leads_inserted"] += 1
                    if cand_target_id and cand_target_id in per_target_stats:
                        per_target_stats[cand_target_id]["inserted"] += 1
                elif outcome == "updated":
                    summary["leads_updated"] += 1
                    if cand_target_id and cand_target_id in per_target_stats:
                        per_target_stats[cand_target_id]["updated"] += 1
                else:
                    summary["skipped_duplicates"] += 1
                    if cand_target_id and cand_target_id in per_target_stats:
                        per_target_stats[cand_target_id]["duplicates"] += 1

                database.update_scrape_job_progress(job_id, summary)
            except Exception as exc:
                msg = f"Lead evaluation error for '{candidate.business_name}' in '{candidate.city}': {exc}"
                log.error(msg)
                if len(errors) < 25:
                    errors.append(msg)
                continue

        # Advance pagination cursors and record adaptive yield telemetry per target
        for rec in query_records:
            target_id = str(rec.get("target_id") or "")
            if not target_id:
                continue
            tstats = per_target_stats.get(
                target_id,
                {
                    "discovered": int(rec.get("discovered_count") or 0),
                    "inserted": 0,
                    "updated": 0,
                    "duplicates": 0,
                },
            )
            yield_decision = database.compute_target_yield_update(
                current_row=rec.get("current_row") or {},
                discovered=tstats["discovered"],
                inserted=tstats["inserted"],
                updated=tstats["updated"],
                duplicates=tstats["duplicates"],
                requested_max=int(rec.get("requested_max") or args.max_results),
            )
            try:
                database.advance_target_cursor(
                    target_id,
                    leads_found=tstats["discovered"],
                    page_step=int(yield_decision["page_step"]),
                )
            except Exception as exc:
                msg = f"Failed advancing target_queue cursor {target_id}: {exc}"
                log.error(msg)
                errors.append(msg)

            try:
                database.record_target_yield(
                    target_id=target_id,
                    discovered=tstats["discovered"],
                    inserted=tstats["inserted"],
                    updated=tstats["updated"],
                    duplicates=tstats["duplicates"],
                    requested_max=int(rec.get("requested_max") or args.max_results),
                    current_row=rec.get("current_row"),
                )
            except Exception as exc:
                log.warning(f"Non-fatal failure recording target yield for {target_id}: {exc}")

        if should_sync_quotas:
            try:
                tracker.sync_live_provider_quotas()
            except Exception as exc:
                log.debug(f"Post-run quota sync skipped: {exc}")

        if errors or summary["quota_exhausted"] > 0:
            final_status = "PARTIAL"

    except KeyboardInterrupt:
        final_status = "PARTIAL"
        errors.append("Execution halted by user (KeyboardInterrupt).")
        print(
            f"\n{Fore.RED}[INTERRUPT] Execution halted by user (Ctrl+C). Summarizing...{Style.RESET_ALL}"
        )
    except Exception as exc:
        final_status = "FAILED"
        errors.append(str(exc))
        log.error(f"Fatal orchestrator error: {exc}")
        raise
    finally:
        database.finish_scrape_job(
            job_id=job_id,
            status=final_status,
            stats=summary,
            error_summary="; ".join(errors) if errors else None,
        )
        elapsed = time.time() - start_time
        print_summary_table(summary, elapsed)


if __name__ == "__main__":
    main()
