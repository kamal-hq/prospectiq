"""
tracker.py — API usage, billing-cycle alignment, and live quota tracking module.

Dual-mode monthly quota guard for third-party APIs (SerpApi, Brave, Hunter.io):
  - Cloud Mode (Supabase): executes atomic row-locked `prospectiq.check_and_increment_quota`,
    `prospectiq.decrement_api_quota`, and `prospectiq.sync_api_quota` RPCs against
    `prospectiq.api_quotas` (zero race conditions across CI runs).
  - Local Fallback Mode: persists monthly counters keyed by YYYY-MM into `usage_tracker.json`.

Upgrades:
  - Supports billed-only metering via `refund_quota()` when SerpApi returns Cached/429/error,
    Hunter returns 0 emails/error, or Brave returns non-200/error.
  - Supports 0-credit live account sync (`sync_live_provider_quotas()`) against SerpApi's
    `/account.json` (key1 + key2) and Hunter's `/v2/account`.
  - Implements Earliest-Renewal-First (EDF) dual SerpApi key ordering and automated daily
    cron budget pacing (450 auto / 50 manual reserved on SerpApi, 990/1000 on Brave).
"""

import calendar
from datetime import datetime, timedelta, timezone
import json
import math
import os
from typing import Any, Dict, List, Optional

from engine import config
from engine.config import BASE_DIR
from engine import database
from engine.logger import setup_logger

# Initialize logger for tracking operations
log = setup_logger("tracker")

# Path to the JSON persistence file storing local monthly usage counters
TRACKER_FILE = os.path.join(BASE_DIR, "usage_tracker.json")

# Map of accepted api_name aliases to canonical keys in local usage_tracker.json
API_KEY_MAP = {
    "serpapi": "serpapi_calls",
    "serpapi_calls": "serpapi_calls",
    "brave": "brave_calls",
    "brave_calls": "brave_calls",
    "hunter": "hunter_calls",
    "hunter_calls": "hunter_calls",
    "apollo": "hunter_calls",
}

# Map of accepted api_name aliases to canonical provider names in prospectiq.api_quotas
PROVIDER_MAP = {
    "serpapi": "serpapi",
    "serpapi_calls": "serpapi",
    "brave": "brave",
    "brave_calls": "brave",
    "hunter": "hunter",
    "hunter_calls": "hunter",
    "apollo": "hunter",
}

DEFAULT_MONTHLY_COUNTERS: Dict[str, int] = {
    "serpapi_calls": 0,
    "brave_calls": 0,
    "hunter_calls": 0,
}

# Non-secret in-memory cache of per-key SerpApi balances populated by live sync / runtime checks
_SERPAPI_LIVE_KEY_STATE: Dict[str, Dict[str, Any]] = {}


def get_serpapi_live_key_state() -> Dict[str, Dict[str, Any]]:
    """Return a shallow copy of the current non-secret SerpApi key balance map."""
    return {k: dict(v) for k, v in _SERPAPI_LIVE_KEY_STATE.items()}


def set_serpapi_live_key_state(state: Dict[str, Dict[str, Any]]) -> None:
    """Replace the cached non-secret SerpApi key balance state."""
    _SERPAPI_LIVE_KEY_STATE.clear()
    for k, v in (state or {}).items():
        _SERPAPI_LIVE_KEY_STATE[str(k)] = dict(v)


def reset_live_key_state() -> None:
    """Clear in-memory SerpApi key state cache (used by tests)."""
    _SERPAPI_LIVE_KEY_STATE.clear()


class QuotaExhaustedError(Exception):
    """Raised when an API's configured monthly request ceiling has been reached."""

    def __init__(self, api_name: str, max_limit: int, month: str, current_count: int = 0):
        self.api_name = api_name
        self.max_limit = max_limit
        self.month = month
        self.current_count = current_count
        super().__init__(
            f"Monthly quota exhausted for API '{api_name}' (limit: {max_limit}, used: {current_count}) for month {month}."
        )


def _get_current_month() -> str:
    """Retrieve the current UTC year and month as a string key ('YYYY-MM')."""
    return datetime.now(timezone.utc).strftime("%Y-%m")


def compute_next_renewal_date(
    renewal_day: int,
    now: Optional[datetime] = None,
) -> datetime:
    """
    Compute the next upcoming renewal timestamp (00:00:00 UTC on `renewal_day`).
    Clamps day to the month's last day (e.g., 31 -> 28/29 in Feb).
    """
    current_now = now or datetime.now(timezone.utc)
    if current_now.tzinfo is None:
        current_now = current_now.replace(tzinfo=timezone.utc)

    safe_day = max(1, min(31, int(renewal_day)))
    year, month = current_now.year, current_now.month
    last_dom = calendar.monthrange(year, month)[1]
    candidate = datetime(year, month, min(safe_day, last_dom), 0, 0, 0, tzinfo=timezone.utc)

    if candidate <= current_now:
        if month == 12:
            year += 1
            month = 1
        else:
            month += 1
        next_last_dom = calendar.monthrange(year, month)[1]
        candidate = datetime(
            year, month, min(safe_day, next_last_dom), 0, 0, 0, tzinfo=timezone.utc
        )
    return candidate


def days_until_renewal(renewal_day: int, now: Optional[datetime] = None) -> int:
    """Return integer days (>= 1) remaining until the next renewal date."""
    current_now = now or datetime.now(timezone.utc)
    if current_now.tzinfo is None:
        current_now = current_now.replace(tzinfo=timezone.utc)
    next_dt = compute_next_renewal_date(renewal_day, current_now)
    seconds = max(1.0, (next_dt - current_now).total_seconds())
    return max(1, math.ceil(seconds / 86400.0))


def select_serpapi_key_order(
    keys: List[Dict[str, Any]],
    key_usage: Optional[Dict[str, Dict[str, Any]]] = None,
    now: Optional[datetime] = None,
) -> List[Dict[str, Any]]:
    """
    Order SerpApi keys using Earliest-Renewal-First (EDF) so credits expiring
    soonest are always consumed before later-renewing keys. Skips exhausted keys.
    """
    state = _SERPAPI_LIVE_KEY_STATE if key_usage is None else key_usage
    current_now = now or datetime.now(timezone.utc)
    eligible: List[Dict[str, Any]] = []

    for entry in keys:
        key_id = str(entry.get("id") or "")
        info = state.get(key_id) or {}
        if info.get("exhausted"):
            continue
        if "left" in info and info["left"] is not None:
            try:
                if int(info["left"]) <= 0:
                    continue
            except (TypeError, ValueError):
                pass
        eligible.append(entry)

    return sorted(
        eligible,
        key=lambda item: (
            compute_next_renewal_date(int(item.get("renewal_day", 1)), current_now),
            str(item.get("id") or ""),
        ),
    )


def _load_tracker() -> dict:
    """Load API usage statistics from the local persistent JSON file."""
    if not os.path.exists(TRACKER_FILE):
        return {}
    try:
        with open(TRACKER_FILE, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception as exc:
        log.error(f"Failed to load tracker file: {exc}")
        return {}


def _save_tracker(data: dict) -> None:
    """Write updated API usage statistics back to the local JSON file."""
    try:
        with open(TRACKER_FILE, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=4)
    except Exception as exc:
        log.error(f"Failed to save tracker file: {exc}")


def _normalize_month_record(record: dict) -> dict:
    """Ensure all tracked API keys exist in the monthly record, supporting legacy keys."""
    normalized = dict(DEFAULT_MONTHLY_COUNTERS)
    if "serpapi" in record:
        normalized["serpapi_calls"] = record["serpapi"]
    if "brave" in record:
        normalized["brave_calls"] = record["brave"]
    if "hunter" in record:
        normalized["hunter_calls"] = record["hunter"]

    for k in DEFAULT_MONTHLY_COUNTERS:
        if k in record:
            normalized[k] = record[k]
    return normalized


def _check_and_increment_cloud(provider: str, api_name: str, max_limit: int, month: str) -> int:
    """Execute atomic PostgreSQL RPC `prospectiq.check_and_increment_quota` via Supabase."""
    schema = database.get_supabase_schema_client()
    resp = schema.rpc(
        "check_and_increment_quota",
        {
            "p_month_key": month,
            "p_provider": provider,
            "p_monthly_limit": int(max_limit),
        },
    ).execute()

    raw_data: Any = resp.data
    row: Optional[Dict[str, Any]] = None
    if isinstance(raw_data, list) and raw_data:
        row = raw_data[0]
    elif isinstance(raw_data, dict):
        row = raw_data

    if not row:
        raise RuntimeError(
            f"Unexpected empty response from prospectiq.check_and_increment_quota for '{provider}'."
        )

    allowed = bool(row.get("allowed", False))
    calls_used = int(row.get("calls_used", 0))
    effective_limit = int(row.get("monthly_limit", max_limit))

    if not allowed:
        raise QuotaExhaustedError(
            api_name=api_name,
            max_limit=effective_limit,
            month=month,
            current_count=calls_used,
        )

    log.debug(
        f"Cloud API quota incremented: {provider} -> {calls_used}/{effective_limit} for {month}"
    )
    return calls_used


def check_and_increment(api_name: str, max_limit: int) -> int:
    """
    Verify whether an API quota is available, and atomically increment the counter if under limit.

    Routes to Supabase `prospectiq.api_quotas` when cloud mode is enabled, and falls back
    to local `usage_tracker.json` during offline/local CLI runs.
    """
    normalized_name = api_name.lower().strip()
    canonical_key = API_KEY_MAP.get(normalized_name)
    provider = PROVIDER_MAP.get(normalized_name)
    if not canonical_key or not provider:
        raise ValueError(
            f"Unknown API '{api_name}'. Expected one of: 'serpapi', 'brave', 'hunter'."
        )

    month = _get_current_month()

    if database.is_cloud_enabled():
        return _check_and_increment_cloud(
            provider=provider,
            api_name=api_name,
            max_limit=max_limit,
            month=month,
        )

    data = _load_tracker()

    if month not in data:
        data[month] = dict(DEFAULT_MONTHLY_COUNTERS)
    else:
        data[month] = _normalize_month_record(data[month])

    current_count = data[month].get(canonical_key, 0)

    if current_count >= max_limit:
        raise QuotaExhaustedError(
            api_name=api_name,
            max_limit=max_limit,
            month=month,
            current_count=current_count,
        )

    new_count = current_count + 1
    data[month][canonical_key] = new_count
    _save_tracker(data)

    log.debug(f"API quota counter incremented: {api_name} -> {new_count}/{max_limit} for {month}")
    return new_count


def refund_quota(api_name: str, amount: int = 1) -> int:
    """
    Refund unbilled API calls (e.g. SerpApi Cached/429/error, Hunter 0-email/error,
    Brave HTTP error) so free-tier quota tracking stays exact, floored at 0.
    """
    normalized_name = api_name.lower().strip()
    canonical_key = API_KEY_MAP.get(normalized_name)
    provider = PROVIDER_MAP.get(normalized_name)
    if not canonical_key or not provider:
        raise ValueError(
            f"Unknown API '{api_name}'. Expected one of: 'serpapi', 'brave', 'hunter'."
        )

    dec = max(0, int(amount))
    if dec == 0:
        return 0

    month = _get_current_month()

    if database.is_cloud_enabled():
        try:
            schema = database.get_supabase_schema_client()
            try:
                resp = schema.rpc(
                    "decrement_api_quota",
                    {"p_month_key": month, "p_provider": provider, "p_amount": dec},
                ).execute()
                raw = resp.data
                if isinstance(raw, int):
                    return max(0, raw)
                if isinstance(raw, list) and raw:
                    first = raw[0]
                    if isinstance(first, dict) and "calls_used" in first:
                        return max(0, int(first["calls_used"]))
                    if isinstance(first, int):
                        return max(0, first)
                return 0
            except Exception:
                cur_resp = (
                    schema.table("api_quotas")
                    .select("calls_used")
                    .eq("month_key", month)
                    .eq("provider", provider)
                    .limit(1)
                    .execute()
                )
                cur_val = int(cur_resp.data[0].get("calls_used") or 0) if cur_resp.data else 0
                new_val = max(0, cur_val - dec)
                if cur_resp.data:
                    schema.table("api_quotas").update({"calls_used": new_val}).eq(
                        "month_key", month
                    ).eq("provider", provider).execute()
                return new_val
        except Exception as exc:
            log.debug(f"Non-fatal cloud refund fallback for {provider}: {exc}")
            return 0

    data = _load_tracker()
    if month not in data:
        data[month] = dict(DEFAULT_MONTHLY_COUNTERS)
    else:
        data[month] = _normalize_month_record(data[month])

    cur_val = int(data[month].get(canonical_key) or 0)
    new_val = max(0, cur_val - dec)
    data[month][canonical_key] = new_val
    _save_tracker(data)
    log.debug(f"API quota refunded: {api_name} -> {new_val} for {month}")
    return new_val


def sync_provider_quota(
    provider: str,
    calls_used: int,
    monthly_limit: int,
    reset_at: Optional[str] = None,
    metadata: Optional[Dict[str, Any]] = None,
    month: Optional[str] = None,
) -> None:
    """
    Persist authoritative provider quota usage into Supabase `prospectiq.api_quotas`
    or local `usage_tracker.json`, degrading gracefully if SQL columns are pending.
    """
    clean_provider = PROVIDER_MAP.get(provider.lower().strip(), "")
    canonical_key = API_KEY_MAP.get(provider.lower().strip(), "")
    if not clean_provider or not canonical_key:
        raise ValueError(f"Unknown provider '{provider}'")

    target_month = month or _get_current_month()
    safe_used = max(0, int(calls_used))
    safe_limit = max(1, int(monthly_limit))
    safe_meta = dict(metadata or {})

    if database.is_cloud_enabled():
        try:
            schema = database.get_supabase_schema_client()
            try:
                schema.rpc(
                    "sync_api_quota",
                    {
                        "p_month_key": target_month,
                        "p_provider": clean_provider,
                        "p_calls_used": safe_used,
                        "p_monthly_limit": safe_limit,
                        "p_reset_at": reset_at,
                        "p_metadata": safe_meta,
                    },
                ).execute()
            except Exception:
                schema.table("api_quotas").upsert(
                    {
                        "month_key": target_month,
                        "provider": clean_provider,
                        "calls_used": safe_used,
                        "monthly_limit": safe_limit,
                    },
                    on_conflict="month_key,provider",
                ).execute()
        except Exception as exc:
            log.debug(f"Non-fatal cloud sync_provider_quota failure for {clean_provider}: {exc}")
        return

    data = _load_tracker()
    if target_month not in data:
        data[target_month] = dict(DEFAULT_MONTHLY_COUNTERS)
    else:
        data[target_month] = _normalize_month_record(data[target_month])

    data[target_month][canonical_key] = safe_used
    meta_root = data.setdefault("_meta", {})
    month_meta = meta_root.setdefault(target_month, {})
    month_meta[clean_provider] = {
        "monthly_limit": safe_limit,
        "reset_at": reset_at,
        "metadata": safe_meta,
    }
    _save_tracker(data)


def get_monthly_usage(month: Optional[str] = None) -> Dict[str, int]:
    """Return current month API call counts keyed by provider (`serpapi`, `brave`, `hunter`)."""
    target_month = month or _get_current_month()
    usage: Dict[str, int] = {"serpapi": 0, "brave": 0, "hunter": 0}

    if database.is_cloud_enabled():
        schema = database.get_supabase_schema_client()
        resp = (
            schema.table("api_quotas")
            .select("provider, calls_used")
            .eq("month_key", target_month)
            .execute()
        )
        for row in resp.data or []:
            prov = str(row.get("provider") or "").lower()
            if prov in usage:
                usage[prov] = int(row.get("calls_used") or 0)
        return usage

    data = _load_tracker()
    record = _normalize_month_record(data.get(target_month, {}))
    usage["serpapi"] = int(record.get("serpapi_calls", 0))
    usage["brave"] = int(record.get("brave_calls", 0))
    usage["hunter"] = int(record.get("hunter_calls", 0))
    return usage


def get_quota_snapshot(month: Optional[str] = None) -> Dict[str, Dict[str, Any]]:
    """
    Return detailed quota snapshot per provider (`calls_used`, `monthly_limit`,
    `reset_at`, `metadata`) for pacer calculations and diagnostics.
    """
    target_month = month or _get_current_month()
    defaults: Dict[str, Dict[str, Any]] = {
        "serpapi": {
            "calls_used": 0,
            "monthly_limit": config.SERPAPI_MONTHLY_QUOTA,
            "reset_at": compute_next_renewal_date(config.SERPAPI_KEY_1_RENEWAL_DAY).isoformat(),
            "metadata": {},
        },
        "brave": {
            "calls_used": 0,
            "monthly_limit": config.BRAVE_MONTHLY_QUOTA,
            "reset_at": compute_next_renewal_date(config.BRAVE_RENEWAL_DAY).isoformat(),
            "metadata": {"auto_cap": config.BRAVE_CRON_MONTHLY_CAP},
        },
        "hunter": {
            "calls_used": 0,
            "monthly_limit": config.HUNTER_MONTHLY_QUOTA,
            "reset_at": compute_next_renewal_date(config.HUNTER_RENEWAL_DAY).isoformat(),
            "metadata": {},
        },
    }

    if database.is_cloud_enabled():
        try:
            schema = database.get_supabase_schema_client()
            resp = (
                schema.table("api_quotas")
                .select("*")
                .eq("month_key", target_month)
                .execute()
            )
            for row in resp.data or []:
                prov = str(row.get("provider") or "").lower()
                if prov in defaults:
                    defaults[prov]["calls_used"] = int(row.get("calls_used") or 0)
                    defaults[prov]["monthly_limit"] = int(
                        row.get("monthly_limit") or defaults[prov]["monthly_limit"]
                    )
                    if row.get("reset_at"):
                        defaults[prov]["reset_at"] = row.get("reset_at")
                    if isinstance(row.get("metadata"), dict):
                        defaults[prov]["metadata"] = row.get("metadata")
        except Exception as exc:
            log.debug(f"Non-fatal quota snapshot fetch failure: {exc}")
        return defaults

    data = _load_tracker()
    record = _normalize_month_record(data.get(target_month, {}))
    defaults["serpapi"]["calls_used"] = int(record.get("serpapi_calls", 0))
    defaults["brave"]["calls_used"] = int(record.get("brave_calls", 0))
    defaults["hunter"]["calls_used"] = int(record.get("hunter_calls", 0))
    meta_root = (data.get("_meta") or {}).get(target_month) or {}
    for prov, meta_entry in meta_root.items():
        if prov in defaults and isinstance(meta_entry, dict):
            defaults[prov]["monthly_limit"] = int(
                meta_entry.get("monthly_limit") or defaults[prov]["monthly_limit"]
            )
            if meta_entry.get("reset_at"):
                defaults[prov]["reset_at"] = meta_entry["reset_at"]
            if isinstance(meta_entry.get("metadata"), dict):
                defaults[prov]["metadata"] = meta_entry["metadata"]
    return defaults


def _parse_reset_iso(raw_reset: Any, fallback_day: int) -> str:
    """Normalize a provider reset date string (YYYY-MM-DD or ISO) to ISO-8601 UTC."""
    if isinstance(raw_reset, str) and raw_reset.strip():
        cleaned = raw_reset.strip()
        if len(cleaned) == 10 and cleaned[4] == "-" and cleaned[7] == "-":
            return f"{cleaned}T00:00:00+00:00"
        return cleaned
    return compute_next_renewal_date(fallback_day).isoformat()


def sync_live_provider_quotas() -> Dict[str, Dict[str, Any]]:
    """
    Query 0-credit provider account endpoints (`serpapi.com/account.json` for all
    configured SerpApi keys and `api.hunter.io/v2/account`) and sync exact balances
    into `prospectiq.api_quotas`. Never prints or stores raw API secrets.
    """
    from engine import stealth

    snapshot = get_quota_snapshot()

    # 1. SerpApi 0-credit account balance sync across configured keys
    serp_keys = config.get_serpapi_keys()
    if serp_keys:
        per_key_state: Dict[str, Dict[str, Any]] = {}
        total_used = 0
        total_limit = 0
        any_success = False

        for entry in serp_keys:
            key_id = str(entry["id"])
            fallback_limit = int(entry.get("monthly_limit") or config.SERPAPI_PER_KEY_QUOTA)
            renewal_day = int(entry.get("renewal_day") or 1)
            try:
                resp = stealth.get(
                    "https://serpapi.com/account.json",
                    params={"api_key": entry["api_key"]},
                    timeout=10,
                    apply_delay=False,
                )
                if resp.status_code == 200:
                    payload = resp.json() or {}
                    used = max(0, int(payload.get("this_month_usage") or 0))
                    limit = max(1, int(payload.get("searches_per_month") or fallback_limit))
                    left = max(
                        0,
                        int(
                            payload.get("total_searches_left")
                            if payload.get("total_searches_left") is not None
                            else max(0, limit - used)
                        ),
                    )
                    per_key_state[key_id] = {
                        "used": used,
                        "limit": limit,
                        "left": left,
                        "renewal_day": renewal_day,
                        "exhausted": left <= 0,
                    }
                    total_used += used
                    total_limit += limit
                    any_success = True
                    continue
            except Exception as exc:
                log.debug(f"SerpApi account sync skipped for {key_id}: {exc}")

            # Fallback for failed/offline single key check so combined limit stays accurate
            per_key_state[key_id] = {
                "used": 0,
                "limit": fallback_limit,
                "left": fallback_limit,
                "renewal_day": renewal_day,
                "exhausted": False,
            }
            total_limit += fallback_limit

        if any_success:
            set_serpapi_live_key_state(per_key_state)
            manual_reserve = (
                50 if total_limit >= 500 else min(50, max(0, total_limit // 5))
            )
            auto_cap = max(0, total_limit - manual_reserve)
            active_days = [
                compute_next_renewal_date(int(info["renewal_day"]))
                for info in per_key_state.values()
                if int(info.get("left") or 0) > 0
            ]
            if not active_days:
                active_days = [
                    compute_next_renewal_date(int(info["renewal_day"]))
                    for info in per_key_state.values()
                ]
            earliest_reset = min(active_days).isoformat()
            serp_meta = {
                "auto_cap": auto_cap,
                "manual_reserve": manual_reserve,
                "keys": per_key_state,
            }
            sync_provider_quota(
                provider="serpapi",
                calls_used=total_used,
                monthly_limit=total_limit,
                reset_at=earliest_reset,
                metadata=serp_meta,
            )
            snapshot["serpapi"] = {
                "calls_used": total_used,
                "monthly_limit": total_limit,
                "reset_at": earliest_reset,
                "metadata": serp_meta,
            }
            log.info(f"Synced live SerpApi quota: {total_used}/{total_limit} across {len(per_key_state)} key(s).")

    # 2. Hunter.io 0-credit account balance sync
    hunter_key = (config.HUNTER_API_KEY or "").strip()
    if hunter_key:
        try:
            resp = stealth.get(
                "https://api.hunter.io/v2/account",
                params={"api_key": hunter_key},
                timeout=10,
                apply_delay=False,
            )
            if resp.status_code == 200:
                payload = resp.json() or {}
                data = payload.get("data") or {}
                reqs = data.get("requests") or {}
                bucket = reqs.get("searches") or reqs.get("credits") or {}
                used = max(0, int(bucket.get("used") or 0))
                available = bucket.get("available")
                # Hunter.io `/v2/account` reports `available` as the TOTAL monthly allowance
                # (e.g. 50), NOT remaining credits.
                limit = (
                    max(1, int(available))
                    if available is not None and int(available) > 0
                    else config.HUNTER_MONTHLY_QUOTA
                )
                remaining = max(0, limit - used)
                reset_iso = _parse_reset_iso(
                    data.get("reset_date"), config.HUNTER_RENEWAL_DAY
                )
                hunter_meta = {
                    "remaining": remaining,
                    "available": limit,
                    "refund_unbilled": True,
                }
                sync_provider_quota(
                    provider="hunter",
                    calls_used=used,
                    monthly_limit=limit,
                    reset_at=reset_iso,
                    metadata=hunter_meta,
                )
                snapshot["hunter"] = {
                    "calls_used": used,
                    "monthly_limit": limit,
                    "reset_at": reset_iso,
                    "metadata": hunter_meta,
                }
                log.info(f"Synced live Hunter.io quota: {used}/{limit} (reset={reset_iso}).")
        except Exception as exc:
            log.debug(f"Hunter.io account sync skipped: {exc}")

    # 3. Brave Search: refresh reset metadata without altering tracked calls_used
    brave_info = snapshot.get("brave") or {}
    brave_used = max(0, int(brave_info.get("calls_used") or 0))
    brave_reset = compute_next_renewal_date(config.BRAVE_RENEWAL_DAY).isoformat()
    brave_meta = {"auto_cap": config.BRAVE_CRON_MONTHLY_CAP}
    sync_provider_quota(
        provider="brave",
        calls_used=brave_used,
        monthly_limit=config.BRAVE_MONTHLY_QUOTA,
        reset_at=brave_reset,
        metadata=brave_meta,
    )
    snapshot["brave"] = {
        "calls_used": brave_used,
        "monthly_limit": config.BRAVE_MONTHLY_QUOTA,
        "reset_at": brave_reset,
        "metadata": brave_meta,
    }

    return snapshot


def compute_run_budget(
    usage_snapshot: Optional[Dict[str, Dict[str, Any]]] = None,
    runs_per_day: int = 6,
    serpapi_total_limit: Optional[int] = None,
    brave_total_limit: int = config.BRAVE_MONTHLY_QUOTA,
    now: Optional[datetime] = None,
) -> Dict[str, int]:
    """
    Compute safe target counts for the current automated cron run across SerpApi
    and Brave Search lanes using per-key deadline allocation (EDF). Enforces strict
    free ceilings (reserving 50 SerpApi credits for manual runs and capping Brave
    cron at 990/1000).
    """
    snap = usage_snapshot if usage_snapshot is not None else get_quota_snapshot()
    current_now = now or datetime.now(timezone.utc)
    rpd = max(1, int(runs_per_day))

    # SerpApi lane budget (per-key Earliest-Renewal-First deadline allocation)
    serp_info = snap.get("serpapi") or {}
    serp_used = max(0, int(serp_info.get("calls_used") or 0))
    serp_total = max(
        0,
        int(
            serpapi_total_limit
            if serpapi_total_limit is not None
            else (serp_info.get("monthly_limit") or config.SERPAPI_MONTHLY_QUOTA)
        ),
    )
    manual_reserve = 50 if serp_total >= 500 else min(50, max(0, serp_total // 5))
    serp_auto_cap = max(0, serp_total - manual_reserve)
    serp_remaining_auto = max(0, serp_auto_cap - serp_used)

    key_meta = (serp_info.get("metadata") or {}).get("keys") or _SERPAPI_LIVE_KEY_STATE
    key_entries: List[Dict[str, int]] = []
    if isinstance(key_meta, dict) and key_meta:
        for kinfo in key_meta.values():
            if not isinstance(kinfo, dict):
                continue
            left_val = int(kinfo.get("left", 0) or 0)
            if left_val > 0:
                key_entries.append(
                    {
                        "renewal_day": int(kinfo.get("renewal_day") or config.SERPAPI_KEY_1_RENEWAL_DAY),
                        "left": left_val,
                    }
                )
    if not key_entries:
        for cfg_key in config.get_serpapi_keys():
            key_entries.append(
                {
                    "renewal_day": int(cfg_key.get("renewal_day") or config.SERPAPI_KEY_1_RENEWAL_DAY),
                    "left": int(cfg_key.get("monthly_limit") or config.SERPAPI_PER_KEY_QUOTA),
                }
            )
    if not key_entries:
        key_entries = [
            {
                "renewal_day": config.SERPAPI_KEY_1_RENEWAL_DAY,
                "left": max(serp_remaining_auto, config.SERPAPI_PER_KEY_QUOTA),
            }
        ]

    # Sort soonest-expiring key first and distribute remaining auto budget across deadlines
    key_entries.sort(key=lambda item: compute_next_renewal_date(item["renewal_day"], current_now))
    unallocated = serp_remaining_auto
    needed_per_run = 0.0
    for item in key_entries:
        if unallocated <= 0:
            break
        alloc = min(item["left"], unallocated)
        if alloc <= 0:
            continue
        days_left = days_until_renewal(item["renewal_day"], current_now)
        needed_per_run += alloc / max(1, days_left * rpd)
        unallocated -= alloc
    if unallocated > 0:
        earliest_days = days_until_renewal(key_entries[0]["renewal_day"], current_now)
        needed_per_run += unallocated / max(1, earliest_days * rpd)

    serp_for_run = (
        min(serp_remaining_auto, max(1, min(10, math.ceil(needed_per_run))))
        if serp_remaining_auto > 0
        else 0
    )

    # Brave Search lane budget (uses free 1,000/mo quota actively with 990 cron cap)
    brave_info = snap.get("brave") or {}
    brave_used = max(0, int(brave_info.get("calls_used") or 0))
    brave_auto_cap = min(max(0, int(brave_total_limit)), config.BRAVE_CRON_MONTHLY_CAP)
    brave_remaining_auto = max(0, brave_auto_cap - brave_used)
    brave_days_left = days_until_renewal(config.BRAVE_RENEWAL_DAY, current_now)
    brave_runs_left = max(1, brave_days_left * rpd)
    brave_for_run = (
        min(brave_remaining_auto, max(1, min(18, math.ceil(brave_remaining_auto / brave_runs_left))))
        if brave_remaining_auto > 0
        else 0
    )

    return {
        "serpapi_targets": serp_for_run,
        "brave_targets": brave_for_run,
        "serpapi_auto_cap": serp_auto_cap,
        "serpapi_remaining_auto": serp_remaining_auto,
        "serpapi_manual_reserve": manual_reserve,
        "brave_auto_cap": brave_auto_cap,
        "brave_remaining_auto": brave_remaining_auto,
    }
