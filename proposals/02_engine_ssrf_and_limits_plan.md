# APPLIED — Python Scraper SSRF, Size-Cap, Timeout & ToS Verification Record

> **Status:** **Applied on `security-compliance-audit` (commit `b6b47ab`)** after explicit Owner approval.
> **Trivial Rollback:** `git revert b6b47ab` cleanly restores prior `engine/stealth.py`, `engine/extractor.py`, and `tests/test_phase1_engine.py` behavior without touching any other commit.

---

## 1. Risks Addressed in `engine/`

| ID | File:Line | Risk | Concrete Mitigation Applied (`b6b47ab`) |
| --- | --- | --- | --- |
| **F-13a** | `engine/stealth.py:216-499`, `engine/validator.py:234-239` | **SSRF & Redirect-Chain SSRF** | Added `validate_public_target()` blocking non-`http`/`https` schemes, non-`80`/`443` ports, `localhost`/`.local`/`.internal`, and all non-public IPv4/IPv6 ranges (loopback, RFC1918, `169.254.169.254` metadata, CGNAT `100.64.0.0/10`, multicast, ULA, link-local, IPv4-mapped). Manual hop-by-hop redirect loop (`MAX_REDIRECT_HOPS = 5`) re-validates every redirect target and pins resolved public IPv4 via `session.curl_options[CurlOpt.RESOLVE]`. |
| **F-13b** | `engine/stealth.py:341-409`, `engine/validator.py:247`, `engine/extractor.py:448` | **Unbounded Response Body Size** | Enforces `MAX_RESPONSE_BYTES = 5 MiB` via `CurlOpt.MAXFILESIZE` on `session.curl_options` plus `_check_response_size_limit()` checking `Content-Length` and decoded body/text lengths (`ResponseTooLargeError`). |
| **F-13c** | `engine/extractor.py:487-492` | **Query String Interpolation** | Switched Hunter.io Domain Search lookup from string-interpolated URL to `stealth.get("https://api.hunter.io/v2/domain-search", params={"domain": domain, "api_key": HUNTER_API_KEY}, ...)`. |
| **F-13d** | `engine/stealth.py`, `engine/extractor.py`, `engine/validator.py` | **No `robots.txt` Check & Scraping/Outreach Legal/ToS Risk** | Behavioral throttling preserved; plain-English ToS/legal disclosures documented in Section 3 below and `SECURITY_AUDIT.md`. |

---

## 2. Before vs. After Fixed Small Query Set Comparison (0 API Credits Spent)

Executed end-to-end (`discovery.classify_candidate_url` -> `validator.validate_url` -> `extractor.extract_contacts` -> `scorer.score_lead` -> SQLite `upsert_lead`) across 5 representative cases **before** and **after** commit `b6b47ab`:

| Case | URLs Fetched (Before) | URLs Fetched (After) | Lead Status / Score / Angle (Before -> After) |
| --- | --- | --- | --- |
| `Bayou City Rooter` (`raw_url=None`) | `[]` | `[]` | `NO_WEBSITE` · `85 HOT` · `NO_WEBSITE` **-> Identical** |
| `Plumb Masters TX` (`m.facebook.com/...`) | `[]` | `[]` | `NO_WEBSITE` · `95 HOT` · `SOCIAL_ONLY` (`facebook.com/plumb.masters`) **-> Identical** |
| `Example Plumbing Co` (`https://example.com/?utm_...`) | `https://example.com/`, `https://example.com/contact` | `https://example.com/`, `https://example.com/contact` | `LIVE (200)` · `has_ssl=True` · `52 WARM` · `SEO_ANALYTICS` **-> Identical** |
| `Example Org HVAC` (`http://example.org/`) | `http://example.org/`, `http://example.org/contact` | `http://example.org/`, `http://example.org/contact` | `LIVE (200)` · `has_ssl=False` · `70 WARM` · `REDESIGN_SSL` **-> Identical** |
| `IANA Reserved Roofing` (`https://www.iana.org/domains/reserved`) | `https://www.iana.org/domains/reserved`, `https://www.iana.org/contact` | `https://www.iana.org/domains/reserved`, `https://www.iana.org/contact` | `LIVE (200)` · `email=iana@iana.org` (`FOUND_SCRAPE`) · `57 WARM` · `SEO_ANALYTICS` **-> Identical** |

**Post-Fix SSRF Target Verification (Same Harness):**
- `http://169.254.169.254/latest/meta-data/` -> `BLOCKED (UnsafeTargetError)`
- `http://127.0.0.1/` -> `BLOCKED (UnsafeTargetError)`
- `http://10.0.0.1/` -> `BLOCKED (UnsafeTargetError)`
- `http://localhost:8080/admin` -> `BLOCKED (UnsafeTargetError)`

**Automated Unit Test Verification:**
- `python -m unittest discover -s tests -v`: **32/32 OK** (`0.111s`), including `TestStealthSsrfAndSizeCaps` (all non-public IPv4/IPv6 ranges, DNS rebinding to `169.254.169.254`, 302 redirect to metadata IP blocked on hop 2 without issuing hop 2, 5 MiB oversized body rejection mapped cleanly to `BROKEN`, 5-hop redirect loop limit, and Hunter `params=` verification).

---

## 3. Plain-English Legal & ToS Risk Summary *(Not Legal Advice)*

- **Third-Party API Terms:**
  - **SerpApi / Brave Search / Hunter.io:** API keys remain server-side only (`.env` / GitHub Secrets) and metered via `prospectiq.api_quotas` (`250 / 1,000 / 50` monthly caps). Review each provider's current Terms of Service to confirm that storing extracted business data in a private CRM complies with their caching and retention clauses.
  - **DuckDuckGo HTML (`html.duckduckgo.com/html/`):** Automated scraping of DuckDuckGo's HTML search endpoint violates DuckDuckGo's Terms of Service and can result in IP blocking (`403`/`429`, already handled via `social_status = "BLOCKED"`). Consider removing or disabling the DDG fallback if strict ToS compliance is required.
- **Target SMB Websites (`robots.txt` & Anti-Bot):**
  - Accessing publicly available pages without authentication is generally lower risk than bypassing logins, **but** ignoring `robots.txt`, spoofing Chrome TLS fingerprints (`curl_cffi`), and violating individual site Terms of Use carry contractual and anti-scraping enforcement risks (IP bans, cease-and-desist notices).
- **Cold Outreach to Scraped Contacts (Personal Data & Anti-Spam Laws):**
  - **Sole-Proprietor Personal Data:** Many local service businesses (plumbers, roofers, detailers) publish personal Gmail addresses or owner mobile numbers. Under **GDPR** (EU/UK) and **CCPA/CPRA** (California), identifiable individual business emails and phones are personal data.
  - **GDPR / UK PECR:** Cold emailing individuals/sole traders in the EU/UK requires a valid lawful basis (and often prior consent under PECR for sole traders), plus **Article 14 transparency notice** within 30 days (or at first communication) disclosing the source of their data and their right to object/erasure.
  - **US CAN-SPAM Act:** Commercial outreach emails to US businesses must include accurate header/sender information, a truthful subject line, a valid physical postal address, and a clear, working opt-out mechanism honored within 10 business days.
  - **CASL (Canada):** Requires express or narrowly defined implied consent before sending commercial electronic messages to Canadian recipients.
  - **Mitigation:** ProspectIQ currently targets US local cities (`TX`, `FL`, `GA`, `NC`, `AZ`, `CO`), provides a Privacy Policy & Data Deletion / Opt-Out process (`muhammad.kamal.hq@gmail.com`), and maintains `prospectiq.exclusions` for permanent domain/email suppression. Consult qualified legal counsel before scaling automated cold outreach campaigns.
