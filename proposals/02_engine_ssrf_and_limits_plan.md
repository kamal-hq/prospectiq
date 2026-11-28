# NEEDS APPROVAL — Python Scraper SSRF, Size-Cap, Timeout & ToS Proposal

> **Governance Status:** **NEEDS APPROVAL** (`AGENTS.md` Hard Stop: *"Altering any API request logic, endpoints, or pagination methods"*). No files in `engine/` were modified during the audit. Exact proposed diffs are saved in `proposals/02_engine_ssrf_and_limits.diff`.

---

## 1. Confirmed Risks in `engine/`

| ID | File:Line | Risk | Concrete Impact |
| --- | --- | --- | --- |
| **F-13a** | `engine/stealth.py:220-340`, `engine/validator.py:234-239` | **SSRF & Redirect-Chain SSRF** | `validator.py` calls `stealth.get(clean_url, allow_redirects=True)` on arbitrary external URLs returned by Google Maps/Brave/HTML links without blocking private/loopback/link-local/cloud-metadata IP ranges (`127.0.0.0/8`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.169.254`, `::1`, `fc00::/7`, `fe80::/10`). A malicious business listing or redirect could force the GitHub Actions runner or local workstation to probe internal services or cloud metadata endpoints. |
| **F-13b** | `engine/stealth.py:246-252`, `engine/validator.py:247`, `engine/extractor.py:448` | **Unbounded Response Body Size** | `curl_cffi` downloads responses into memory without `CurlOpt.MAXFILESIZE` or a byte cap. A tarpit or multi-hundred-MB file linked as a business website can exhaust RAM or stall the 25-minute GitHub Actions job timeout. |
| **F-13c** | `engine/extractor.py:487` | **Query String Interpolation** | `f"https://api.hunter.io/v2/domain-search?domain={domain}&api_key={HUNTER_API_KEY}"` interpolates `domain` directly into the URL string rather than passing `params={"domain": domain, "api_key": HUNTER_API_KEY}`. While `domain` is extracted via `urlsplit().hostname`, using `params=` prevents parameter injection and ensures proper URL encoding. |
| **F-13d** | `engine/stealth.py`, `engine/extractor.py`, `engine/validator.py` | **No `robots.txt` Check & Scraping/Outreach Legal/ToS Risk** | ProspectIQ does not parse target `robots.txt`, and scrapes DuckDuckGo HTML (`html.duckduckgo.com/html/`) and third-party business sites while rotating browser User-Agents and Chrome TLS fingerprints. |

---

## 2. Safe Rollout Plan (When Approved)

1. Apply `proposals/02_engine_ssrf_and_limits.diff` to `engine/stealth.py` and `engine/extractor.py`.
2. Add unit tests in `tests/test_phase1_engine.py` verifying:
   - `http://127.0.0.1/`, `http://169.254.169.254/latest/meta-data/`, `http://10.0.0.1/`, `file:///etc/passwd`, and `http://example.com:8080/` raise `UnsafeTargetError`.
   - A 302 redirect from a public URL to `http://169.254.169.254/` is blocked at hop 2.
   - Responses exceeding `5 MiB` raise an error and map cleanly to `BROKEN` in `validator.py` without crashing the job.
   - Public HTTPS/HTTP business websites and SerpApi/Brave/Hunter API endpoints continue working identically.
3. Run `python -m unittest discover -s tests -v` and one controlled `--mock` run before enabling in production CI.
4. **Compatibility Note:** Keep HTTPS-to-HTTP SSL fallback inside `_execute_get()` wrapped around the hop loop so `REDESIGN_SSL` detection continues working identically for SMB sites with expired SSL certificates.

---

## 3. Plain-English Legal & ToS Risk Summary *(Not Legal Advice)*

- **Third-Party API Terms:**
  - **SerpApi / Brave Search / Hunter.io:** Paid/free-tier API keys are kept server-side only (`.env` / GitHub Secrets) and metered via `prospectiq.api_quotas` (`250 / 1,000 / 50` monthly caps). Review each provider's current Terms of Service to confirm that storing extracted business data in a private CRM complies with their caching and retention clauses.
  - **DuckDuckGo HTML (`html.duckduckgo.com/html/`):** Automated scraping of DuckDuckGo's HTML search endpoint violates DuckDuckGo's Terms of Service and can result in IP blocking (`403`/`429`, already handled via `social_status = "BLOCKED"`). Consider removing or disabling the DDG fallback if strict ToS compliance is required.
- **Target SMB Websites (`robots.txt` & Anti-Bot):**
  - Accessing publicly available pages without authentication is generally lower risk than bypassing logins, **but** ignoring `robots.txt`, spoofing Chrome TLS fingerprints (`curl_cffi`), and violating individual site Terms of Use carry contractual and anti-scraping enforcement risks (IP bans, cease-and-desist notices).
- **Cold Outreach to Scraped Contacts (Personal Data & Anti-Spam Laws):**
  - **Sole-Proprietor Personal Data:** Many local service businesses (plumbers, roofers, detailers) publish personal Gmail addresses or owner mobile numbers. Under **GDPR** (EU/UK) and **CCPA/CPRA** (California), identifiable individual business emails and phones are personal data.
  - **GDPR / UK PECR:** Cold emailing individuals/sole traders in the EU/UK requires a valid lawful basis (and often prior consent under PECR for sole traders), plus **Article 14 transparency notice** within 30 days (or at first communication) disclosing the source of their data and their right to object/erasure.
  - **US CAN-SPAM Act:** Commercial outreach emails to US businesses must include accurate header/sender information, a truthful subject line, a valid physical postal address, and a clear, working opt-out mechanism honored within 10 business days.
  - **CASL (Canada):** Requires express or narrowly defined implied consent before sending commercial electronic messages to Canadian recipients.
  - **Mitigation:** ProspectIQ currently targets US local cities (`TX`, `FL`, `GA`, `NC`, `AZ`, `CO`), provides a Privacy Policy & Data Deletion / Opt-Out process (`muhammad.kamal.hq@gmail.com`), and maintains `prospectiq.exclusions` for permanent domain/email suppression. Consult qualified legal counsel before scaling automated cold outreach campaigns.
