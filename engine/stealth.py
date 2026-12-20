"""
stealth.py — Sole Outgoing HTTP Gateway & TLS Fingerprinting Shield.

All outgoing HTTP requests across discovery.py, validator.py, and extractor.py
MUST route through this module. Never import `requests` or `curl_cffi` directly
outside stealth.py.

v3.0 Upgrades:
- Mandatory secret redaction in every log message (zero API keys in app.log).
- Fixed libcurl DNS resolution: passes dnspython-resolved IPv4 addresses directly
  into libcurl via CurlOpt.RESOLVE on curl (6) host resolution errors, plus
  www./bare-domain DNS fallback.
- Coherent Sec-Ch-Ua-Platform headers matching the chosen User-Agent OS.
- SSRF guard & response size cap (`proposals/02`): validates every URL & redirect hop
  against private/loopback/link-local/metadata IP ranges, pins resolved IPv4 via
  CurlOpt.RESOLVE, and enforces a 5 MiB response body ceiling.
"""

import ipaddress
import logging
import random
import socket
import time
import urllib.parse
from typing import Any, Dict, List, Optional, Tuple, Union

try:
    from curl_cffi import requests
    from curl_cffi.requests import Response, Session
except ImportError:
    requests = None  # type: ignore
    Response = Any  # type: ignore
    Session = Any  # type: ignore

try:
    from curl_cffi.const import CurlOpt
except ImportError:
    try:
        from curl_cffi import CurlOpt  # type: ignore
    except ImportError:
        CurlOpt = None  # type: ignore

try:
    import dns.resolver
except ImportError:
    dns = None  # type: ignore

try:
    from engine.config import REQUEST_TIMEOUT, USER_AGENTS
except (ImportError, AttributeError):
    USER_AGENTS = [
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
    ]
    REQUEST_TIMEOUT = 25

try:
    from engine.logger import redact_url, setup_logger
    logger = setup_logger("stealth")
except Exception:
    logger = logging.getLogger("stealth")

    def redact_url(url: str) -> str:  # type: ignore
        return url


# In-memory DNS cache to avoid redundant lookups within a run
_DNS_IP_CACHE: Dict[str, Optional[str]] = {}

# SSRF & Resource Exhaustion Caps (proposals/02)
MAX_RESPONSE_BYTES = 5 * 1024 * 1024  # 5 MiB per HTTP response
MAX_REDIRECT_HOPS = 5
ALLOWED_SCHEMES = ("http", "https")
ALLOWED_PORTS = (None, 80, 443)


class UnsafeTargetError(ValueError):
    """Raised when a target URL resolves to a non-public IP or disallowed scheme/port."""


class ResponseTooLargeError(ValueError):
    """Raised when an HTTP response exceeds MAX_RESPONSE_BYTES."""


def _is_public_ip(ip_obj: Union[ipaddress.IPv4Address, ipaddress.IPv6Address]) -> bool:
    """
    Return True ONLY when an IP address is globally routable on the public internet.
    Explicitly rejects loopback, RFC1918 private, link-local (169.254.169.254 metadata),
    CGNAT (100.64.0.0/10), multicast (224.0.0.0/4 — note ipaddress.is_global is True for
    multicast!), reserved, unspecified, and IPv4-mapped non-public addresses.
    """
    mapped = getattr(ip_obj, "ipv4_mapped", None)
    if mapped is not None:
        ip_obj = mapped

    return bool(
        ip_obj.is_global
        and not ip_obj.is_private
        and not ip_obj.is_loopback
        and not ip_obj.is_link_local
        and not ip_obj.is_multicast
        and not ip_obj.is_reserved
        and not ip_obj.is_unspecified
    )


def human_delay(mode: str = "request", min_bound: float = 1.0, max_bound: float = 12.0) -> float:
    """
    Draw a randomized delay from a right-skewed log-normal behavioral curve and sleep.
    Replaces fixed sleep intervals with irregular human browsing cadence.
    """
    if mode == "batch":
        delay = random.lognormvariate(mu=2.8, sigma=0.4)
        delay = max(8.0, min(delay, 45.0))
    else:
        delay = random.lognormvariate(mu=0.55, sigma=0.45)
        delay = max(min_bound, min(delay, max_bound))

    logger.debug(f"Applying behavioral stealth delay: {delay:.2f}s (mode={mode})")
    time.sleep(delay)
    return delay


def _platform_from_ua(user_agent: str) -> str:
    ua_lower = user_agent.lower()
    if "macintosh" in ua_lower or "mac os x" in ua_lower:
        return '"macOS"'
    if "linux" in ua_lower:
        return '"Linux"'
    return '"Windows"'


def get_session(impersonate: str = "chrome124") -> Session:
    """
    Create and return a persistent curl_cffi Session configured with Chrome TLS
    fingerprinting, a single consistent User-Agent for session cohesion, and
    IPv4-preferred libcurl options to avoid Windows IPv6/DNS stalls.
    """
    if requests is None:
        raise RuntimeError(
            "curl_cffi is required by stealth.py but is not installed. "
            "Please install it via 'pip install curl_cffi'."
        )

    session = requests.Session(impersonate=impersonate, trust_env=True)

    # Prefer IPv4 when CurlOpt is available to avoid broken ISP IPv6 DNS timeouts
    if CurlOpt is not None and hasattr(CurlOpt, "IPRESOLVE"):
        try:
            session.curl_options = {CurlOpt.IPRESOLVE: 1}  # CURL_IPRESOLVE_V4 = 1
        except Exception as exc:
            logger.debug(f"Could not apply CurlOpt.IPRESOLVE: {exc}")

    selected_user_agent = random.choice(USER_AGENTS)
    platform_header = _platform_from_ua(selected_user_agent)

    session.headers.update(
        {
            "User-Agent": selected_user_agent,
            "Accept": (
                "text/html,application/xhtml+xml,application/xml;q=0.9,"
                "image/avif,image/webp,image/apng,*/*;q=0.8"
            ),
            "Accept-Language": "en-US,en;q=0.9",
            "Sec-Ch-Ua": '"Chromium";v="124", "Google Chrome";v="124", "Not-A.Brand";v="99"',
            "Sec-Ch-Ua-Mobile": "?0",
            "Sec-Ch-Ua-Platform": platform_header,
            "Sec-Fetch-Site": "none",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-User": "?1",
            "Sec-Fetch-Dest": "document",
            "Upgrade-Insecure-Requests": "1",
        }
    )

    logger.debug(f"Created persistent stealth session with User-Agent: {selected_user_agent}")
    return session


def resolve_host_ipv4(hostname: str) -> Optional[str]:
    """
    Resolve a hostname to an IPv4 address using system DNS first, then public DNS
    (Cloudflare 1.1.1.1 / Google 8.8.8.8 / Quad9 9.9.9.9) via dnspython.
    Returns the resolved IPv4 string (cached per run) or None if unresolvable.
    """
    host = hostname.strip().lower()
    if not host:
        return None
    if host in _DNS_IP_CACHE:
        return _DNS_IP_CACHE[host]

    # 1. Try OS resolver (IPv4)
    try:
        infos = socket.getaddrinfo(host, None, family=socket.AF_INET)
        if infos:
            ip = str(infos[0][4][0])
            _DNS_IP_CACHE[host] = ip
            return ip
    except Exception:
        pass

    # 2. Fallback to dnspython querying reliable public resolvers
    if dns is not None and hasattr(dns, "resolver"):
        try:
            resolver = dns.resolver.Resolver(configure=False)
            resolver.nameservers = ["1.1.1.1", "8.8.8.8", "9.9.9.9"]
            resolver.timeout = 4.0
            resolver.lifetime = 6.0
            answers = resolver.resolve(host, "A")
            for rdata in answers:
                ip = str(rdata.address)
                _DNS_IP_CACHE[host] = ip
                return ip
        except Exception as exc:
            logger.debug(f"dnspython A-record lookup failed for {host}: {exc}")

    _DNS_IP_CACHE[host] = None
    return None


def validate_public_target(url: str) -> str:
    """
    Enforce SSRF protection before any outbound request:
      - Allows only http:// and https:// schemes and ports 80 / 443.
      - Blocks localhost / .local / .internal hostnames.
      - Resolves hostnames and rejects non-public IPs (loopback, RFC1918,
        169.254.169.254 metadata, CGNAT, multicast, IPv6 ULA/link-local).
    Returns the validated public IP address to pin via CurlOpt.RESOLVE.
    """
    parsed = urllib.parse.urlsplit(url)
    scheme = parsed.scheme.lower()
    if scheme not in ALLOWED_SCHEMES:
        raise UnsafeTargetError(f"Blocked disallowed URL scheme: {parsed.scheme}")
    try:
        port = parsed.port
    except ValueError as exc:
        raise UnsafeTargetError(f"Invalid URL port: {exc}") from exc
    if port not in ALLOWED_PORTS:
        raise UnsafeTargetError(f"Blocked non-standard port: {port}")

    host = (parsed.hostname or "").strip().lower()
    if (
        not host
        or host in ("localhost", "localhost.localdomain")
        or host.endswith(".local")
        or host.endswith(".internal")
    ):
        raise UnsafeTargetError(f"Blocked local/internal hostname: {host}")

    # Direct IP literal check (blocks decimal/IPv4 and bracketed IPv6 literals)
    try:
        literal_ip = ipaddress.ip_address(host)
    except ValueError:
        literal_ip = None

    if literal_ip is not None:
        if not _is_public_ip(literal_ip):
            raise UnsafeTargetError(f"Blocked non-public IP literal: {host}")
        return str(getattr(literal_ip, "ipv4_mapped", None) or literal_ip)

    resolved_ip = resolve_host_ipv4(host)
    if not resolved_ip:
        raise RuntimeError(f"Could not resolve host: {host}")

    try:
        ip_obj = ipaddress.ip_address(resolved_ip)
    except ValueError as exc:
        raise UnsafeTargetError(f"Invalid resolved IP ({resolved_ip}) for host {host}") from exc

    if not _is_public_ip(ip_obj):
        raise UnsafeTargetError(f"Blocked non-public resolved IP ({resolved_ip}) for host {host}")
    return str(getattr(ip_obj, "ipv4_mapped", None) or ip_obj)


def _is_dns_resolution_error(exc: Exception) -> bool:
    msg = str(exc).lower()
    return (
        "could not resolve host" in msg
        or "curl: (6)" in msg
        or "resolve host" in msg
        or "name or service not known" in msg
    )


def _is_ssl_error(exc: Exception) -> bool:
    msg = str(exc).lower()
    return (
        "ssl" in msg
        or "certificate" in msg
        or "curl: (60)" in msg
        or "curl: (51)" in msg
        or "curl: (35)" in msg
    )


def _toggle_www_url(url: str) -> Optional[str]:
    """Return the alternate www./bare-domain URL for DNS fallback retries."""
    try:
        parsed = urllib.parse.urlsplit(url)
        host = parsed.hostname or ""
        if not host:
            return None
        alt_host = host[4:] if host.startswith("www.") else f"www.{host}"
        netloc = f"{alt_host}:{parsed.port}" if parsed.port else alt_host
        return urllib.parse.urlunsplit(
            (parsed.scheme, netloc, parsed.path, parsed.query, parsed.fragment)
        )
    except Exception:
        return None


def _get_with_optional_resolve(
    target_session: Session,
    target_url: str,
    effective_timeout: Union[int, float, Tuple[Union[int, float], Union[int, float]]],
    impersonate: Optional[str] = None,
    resolved_ip: Optional[str] = None,
    **kwargs: Any,
) -> Response:
    """
    Issue the underlying curl_cffi GET, temporarily applying CurlOpt.MAXFILESIZE
    (5 MiB cap) and CurlOpt.RESOLVE onto `target_session.curl_options` (the
    instance attribute curl_cffi reads per request, NOT a `.get()` keyword arg).
    """
    call_kwargs = dict(kwargs)
    extra_opts = dict(call_kwargs.pop("curl_options", None) or {})

    if CurlOpt is not None and hasattr(CurlOpt, "MAXFILESIZE"):
        extra_opts[CurlOpt.MAXFILESIZE] = MAX_RESPONSE_BYTES

    if resolved_ip and CurlOpt is not None and hasattr(CurlOpt, "RESOLVE"):
        parsed = urllib.parse.urlsplit(target_url)
        host = parsed.hostname
        if host:
            # Skip CurlOpt.RESOLVE for literal IP hosts
            is_ip_literal = False
            try:
                ipaddress.ip_address(host)
                is_ip_literal = True
            except ValueError:
                pass
            if not is_ip_literal:
                resolve_entries: List[str] = [
                    f"{host}:443:{resolved_ip}",
                    f"{host}:80:{resolved_ip}",
                ]
                extra_opts[CurlOpt.RESOLVE] = resolve_entries

    session_opts = getattr(target_session, "curl_options", None)
    restore_opts: Optional[Dict[Any, Any]] = None
    if extra_opts and isinstance(session_opts, dict):
        restore_opts = dict(session_opts)
        merged = dict(session_opts)
        merged.update(extra_opts)
        target_session.curl_options = merged

    try:
        if impersonate:
            return target_session.get(
                target_url,
                timeout=effective_timeout,
                impersonate=impersonate,
                **call_kwargs,
            )
        return target_session.get(target_url, timeout=effective_timeout, **call_kwargs)
    finally:
        if restore_opts is not None:
            target_session.curl_options = restore_opts


def _check_response_size_limit(resp: Response) -> None:
    """Enforce MAX_RESPONSE_BYTES against Content-Length header and downloaded body."""
    headers = getattr(resp, "headers", None) or {}
    if isinstance(headers, dict):
        raw_cl = headers.get("content-length") or headers.get("Content-Length")
    else:
        raw_cl = headers.get("content-length") if hasattr(headers, "get") else None
    if raw_cl is not None:
        cl_int: Optional[int] = None
        try:
            cl_int = int(str(raw_cl).strip())
        except (ValueError, TypeError):
            cl_int = None
        if cl_int is not None and cl_int > MAX_RESPONSE_BYTES:
            raise ResponseTooLargeError(
                f"Response Content-Length ({cl_int}) exceeded {MAX_RESPONSE_BYTES} byte limit"
            )

    body = getattr(resp, "content", None)
    if isinstance(body, (bytes, bytearray)) and len(body) > MAX_RESPONSE_BYTES:
        raise ResponseTooLargeError(
            f"Response body ({len(body)} bytes) exceeded {MAX_RESPONSE_BYTES} byte limit"
        )
    text_body = getattr(resp, "text", None)
    if isinstance(text_body, str) and len(text_body.encode("utf-8", errors="ignore")) > MAX_RESPONSE_BYTES:
        raise ResponseTooLargeError(
            f"Response text exceeded {MAX_RESPONSE_BYTES} byte limit"
        )


def _fetch_single_hop_with_recovery(
    target_session: Session,
    hop_url: str,
    effective_timeout: Union[int, float, Tuple[Union[int, float], Union[int, float]]],
    impersonate: Optional[str] = None,
    allow_http_fallback: bool = True,
    **kwargs: Any,
) -> Tuple[Response, str]:
    """
    Validate a single URL hop against SSRF rules, pin its validated public IPv4
    via CurlOpt.RESOLVE, handle www./bare DNS fallback and HTTPS SSL -> HTTP fallback,
    and verify the response stays within MAX_RESPONSE_BYTES.
    """
    safe_url = redact_url(hop_url)
    effective_url = hop_url

    try:
        pinned_ip = validate_public_target(hop_url)
    except UnsafeTargetError:
        raise
    except Exception as dns_exc:
        alt_url = _toggle_www_url(hop_url)
        if alt_url:
            alt_ip = validate_public_target(alt_url)
            logger.info(
                f"DNS recovery: retrying alternate host {redact_url(alt_url)} ({alt_ip})"
            )
            effective_url = alt_url
            pinned_ip = alt_ip
        else:
            raise dns_exc

    try:
        resp = _get_with_optional_resolve(
            target_session,
            effective_url,
            effective_timeout,
            impersonate=impersonate,
            resolved_ip=pinned_ip,
            allow_redirects=False,
            **kwargs,
        )
    except Exception as exc:
        # Retry plain HTTP once on HTTPS SSL failure (helps detect No-SSL pitches)
        if allow_http_fallback and _is_ssl_error(exc) and effective_url.startswith("https://"):
            http_url = "http://" + effective_url[8:]
            http_ip = validate_public_target(http_url)
            logger.warning(
                f"HTTPS SSL error for {safe_url}. Falling back once to HTTP: {redact_url(http_url)}"
            )
            effective_url = http_url
            resp = _get_with_optional_resolve(
                target_session,
                http_url,
                effective_timeout,
                impersonate=impersonate,
                resolved_ip=http_ip,
                allow_redirects=False,
                **kwargs,
            )
        else:
            raise

    _check_response_size_limit(resp)
    return resp, effective_url


def _execute_get(
    target_session: Session,
    target_url: str,
    effective_timeout: Union[int, float, Tuple[Union[int, float], Union[int, float]]],
    impersonate: Optional[str] = None,
    allow_http_fallback: bool = True,
    **kwargs: Any,
) -> Response:
    """
    Execute GET request with SSRF protection & IP pinning on every redirect hop,
    DNS recovery, optional HTTP fallback on SSL failure, and 5 MiB response size cap.
    """
    hop_kwargs = dict(kwargs)
    follow_redirects = bool(hop_kwargs.pop("allow_redirects", True))
    current_url = target_url

    for hop in range(MAX_REDIRECT_HOPS + 1):
        # Query params apply only to the initial request hop; redirect Location URLs include their own.
        current_kwargs = hop_kwargs if hop == 0 else {k: v for k, v in hop_kwargs.items() if k != "params"}
        resp, effective_url = _fetch_single_hop_with_recovery(
            target_session=target_session,
            hop_url=current_url,
            effective_timeout=effective_timeout,
            impersonate=impersonate,
            allow_http_fallback=allow_http_fallback,
            **current_kwargs,
        )

        if follow_redirects and int(getattr(resp, "status_code", 0)) in (301, 302, 303, 307, 308):
            headers = getattr(resp, "headers", None) or {}
            location = headers.get("location") or headers.get("Location") if hasattr(headers, "get") else None
            if location:
                raw_location = str(location).strip()
                try:
                    next_url = urllib.parse.urljoin(effective_url, raw_location)
                except ValueError as exc:
                    logger.warning(
                        f"Ignoring malformed redirect Location on {redact_url(effective_url)}: {exc}"
                    )
                    return resp
                logger.debug(
                    f"Following redirect hop {hop + 1}/{MAX_REDIRECT_HOPS} -> {redact_url(next_url)}"
                )
                current_url = next_url
                continue

        return resp

    raise ValueError(f"Exceeded max redirect hops ({MAX_REDIRECT_HOPS})")


def get(
    url: str,
    session: Optional[Session] = None,
    timeout: Optional[Union[int, float, Tuple[Union[int, float], Union[int, float]]]] = None,
    impersonate: str = "chrome124",
    apply_delay: bool = True,
    allow_http_fallback: bool = True,
    **kwargs: Any,
) -> Response:
    """
    Execute a stealth HTTP GET request with Chrome TLS fingerprinting, SSRF target
    validation, 5 MiB response cap, secret-safe logging, DNS recovery, and timing jitter.
    """
    if requests is None:
        raise RuntimeError(
            "curl_cffi is required by stealth.py but is not installed. "
            "Please install it via 'pip install curl_cffi'."
        )

    # Validate target BEFORE sleeping behavioral delay so SSRF attempts fail fast
    validate_public_target_precheck = None
    try:
        validate_public_target_precheck = validate_public_target(url)
    except UnsafeTargetError:
        raise
    except Exception:
        # Defer www. fallback / DNS error handling to _execute_get after delay
        validate_public_target_precheck = None
    _ = validate_public_target_precheck

    if apply_delay:
        human_delay(mode="request")

    if isinstance(timeout, tuple):
        effective_timeout = timeout
    elif timeout is not None:
        effective_timeout = (10, timeout)
    else:
        effective_timeout = (10, REQUEST_TIMEOUT)

    safe_url = redact_url(url)

    if session is not None:
        logger.debug(f"Executing stealth GET via persistent session to {safe_url}")
        return _execute_get(
            session,
            url,
            effective_timeout,
            impersonate=impersonate,
            allow_http_fallback=allow_http_fallback,
            **kwargs,
        )

    logger.debug(f"Executing stealth GET via one-off session to {safe_url}")
    temp_session = get_session(impersonate=impersonate)
    try:
        return _execute_get(
            temp_session,
            url,
            effective_timeout,
            impersonate=impersonate,
            allow_http_fallback=allow_http_fallback,
            **kwargs,
        )
    finally:
        temp_session.close()
