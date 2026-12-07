#!/usr/bin/env python3
"""Open an issue in the triage repository for new advisories that match watch.json.

Sources:
- New records of the CVE List.
- New entries of CISA’s catalog of Known Exploited Vulnerabilities (KEV).
- Releases of the upstream projects whose notes mention a security fix.
- Security advisories that the upstream projects publish on GitHub.
- Entries of the upstream projects’ announcement feeds that mention a security
  fix.

The issues of the triage repository are the only state. An issue lists one
match per line. A run reads these lines back and reports only matches that no
issue lists yet. Each run therefore looks further back than the interval of
the schedule, and a skipped run loses nothing.

An issue holds references and component names only, never text from an
advisory. The log holds counts, issue numbers, and the names of sources, with
the kind of error for an unreadable source.

A component of tier "hourly" is reported by every run, and one of tier "daily"
by the daily run. An exploited vulnerability is reported by every run.

Environment:
  TRIAGE_REPOSITORY  owner/name of the repository for the issues
  TRIAGE_TOKEN       token that may read and write issues there
  GITHUB_TOKEN       token for reading public repositories
  HEALTHCHECK_URL    ping URL: success after a clean run, /fail with the warnings

Standard library only.
"""

import argparse
import concurrent.futures
import datetime as dt
import http.client
import json
import os
import pathlib
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

DELTA_LOG = "https://raw.githubusercontent.com/CVEProject/cvelistV5/main/cves/deltaLog.json"
# CISA’s GitHub copy follows the catalog with a delay of several hours.
KEV_URLS = [
    "https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json",
    "https://raw.githubusercontent.com/cisagov/kev-data/main/known_exploited_vulnerabilities.json",
]
API = "https://api.github.com"
UTC = dt.timezone.utc

CVE_LOOKBACK = dt.timedelta(hours=6)
CVE_LOOKBACK_DAILY = dt.timedelta(hours=54)
GITHUB_LOOKBACK = dt.timedelta(days=4)
KEV_LOOKBACK = dt.timedelta(days=4)
FEED_LOOKBACK = dt.timedelta(days=4)
STATE_LOOKBACK = dt.timedelta(days=45)
STALLED_AFTER = dt.timedelta(hours=3)

TITLE = "Advisory matches"
TEST_TITLE = "Advisory watch test"
ACTION_LABEL = "action"
GENERIC_NAMES = {"", "n/a", "na", "unknown", "unspecified", "none"}
SECURITY_NOTES = re.compile(r"\bsecurity\b|\bCVE-\d{4}-\d+|\bGHSA-|vulnerabilit", re.IGNORECASE)
LINE = re.compile(r"^- (cve|kev|release|advisory|announcement|test) (\S+) (\S+)$", re.MULTILINE)
REF = re.compile(r"^[\w.+/@-]+$")
ATOM = "{http://www.w3.org/2005/Atom}"


class Unreadable(Exception):
    pass


def reason(error):
    """The message of another error than Unreadable can quote a source."""
    return str(error) if isinstance(error, Unreadable) else type(error).__name__


def request(url, *, token=None, data=None, method=None, headers=None, timeout=60, tries=3):
    headers = {"User-Agent": "advisory-watch", **(headers or {})}
    if url.startswith(API):
        headers |= {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
    body = json.dumps(data).encode() if isinstance(data, (dict, list)) else data
    for attempt in range(tries):
        try:
            req = urllib.request.Request(url, data=body, headers=headers, method=method)
            with urllib.request.urlopen(req, timeout=timeout) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            # A client error doesn’t change with a second request.
            if error.code < 500 and error.code not in (408, 429) or attempt == tries - 1:
                raise Unreadable(f"HTTP {error.code}") from error
        # A truncated response raises IncompleteRead, which is no OSError.
        except (OSError, http.client.HTTPException) as error:
            if attempt == tries - 1:
                raise Unreadable(type(error).__name__) from error
        time.sleep(2 * (attempt + 1))
    raise Unreadable("no response")


def parse_time(value):
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))


# --- watch list -----------------------------------------------------------


def compile_rules(watch):
    rules = {}
    for name, spec in watch["components"].items():
        flags = re.IGNORECASE
        rules[name] = {
            "tier": spec["tier"],
            "hosts": spec.get("hosts", []),
            "cna": [
                {
                    "vendor": re.compile(r["vendor"], flags),
                    "product": re.compile(r["product"], flags),
                    "text": re.compile(r["text"], flags) if "text" in r else None,
                }
                for r in spec.get("cna", [])
            ],
            "text": re.compile(spec["text"], flags) if "text" in spec else None,
            "text_any_vendor": spec.get("text_any_vendor", False),
            "kev": re.compile(spec["kev"], flags) if "kev" in spec else None,
            "github": [
                {
                    "repo": g["repo"],
                    "releases": g.get("releases", False),
                    "advisories": g.get("advisories", False),
                    "exclude": re.compile(g["exclude"], flags) if "exclude" in g else None,
                }
                for g in spec.get("github", [])
            ],
            "feeds": spec.get("feeds", []),
        }
    return rules


def check(watch, hosts_file):
    """Validate watch.json without network. Returns a list of problems."""
    problems = []
    try:
        rules = compile_rules(watch)
    except (KeyError, TypeError, re.error) as error:
        return [f"watch.json: {error!r}"]
    for name, rule in rules.items():
        if not re.fullmatch(r"[a-z0-9-]+", name):
            problems.append(f"{name}: a component name has lowercase letters, digits, and hyphens")
        if rule["tier"] not in ("hourly", "daily"):
            problems.append(f"{name}: tier is hourly or daily")
        for source in rule["github"]:
            if not re.fullmatch(r"[\w.-]+/[\w.-]+", source["repo"]):
                problems.append(f"{name}: {source['repo']} is not owner/name")
            if not (source["releases"] or source["advisories"]):
                problems.append(f"{name}: {source['repo']} reads neither releases nor advisories")
        for url in rule["feeds"]:
            if not re.fullmatch(r"https://[\w.-]+/\S*", url):
                problems.append(f"{name}: {url} is not an HTTPS URL")
    if hosts_file:
        hosts = sorted(json.loads(pathlib.Path(hosts_file).read_text())["hosts"])
        claimed = sorted(host for rule in rules.values() for host in rule["hosts"])
        if claimed != hosts:
            missing = sorted(set(hosts) - set(claimed))
            extra = sorted(set(claimed) - set(hosts)) + sorted({h for h in claimed if claimed.count(h) > 1})
            problems.append(f"hosts differ from {hosts_file}: no component for {missing}, remove {extra}")

    def record(vendor, product, title=""):
        return {"_affected": [{"vendor": vendor, "product": product}], "_text": title}

    expected = [
        (record("F5", "NGINX Open Source"), "nginx", True),
        (record("F5", "NGINX Unit"), "nginx", False),
        (record("Unknown", "Contact Form 7", "upload on nginx servers"), "nginx", False),
        (record("n/a", "n/a", "ExifTool before 13.50 allows code execution"), "exiftool", True),
        (record("nextcloud", "Nextcloud Android app"), "nextcloud", False),
        (record("PHP Group", "PHP"), "php", True),
    ]
    for summary, name, want in expected:
        if name in rules and (name in match_cve(summary, rules)) != want:
            problems.append(f"{name}: {summary['_affected'][0]} must {'match' if want else 'not match'}")

    def entry(title, updated, link):
        return f'<entry><title>{title}</title><updated>{updated}</updated><link href="{link}"/></entry>'

    feed = (
        '<feed xmlns="http://www.w3.org/2005/Atom">'
        + entry("Security release 2.0", "2026-01-05T10:00:00+04:00", "https://news.example/2026/2.0/")
        + entry("Release 1.9", "2026-01-04T10:00:00Z", "https://news.example/2026/1.9/")
        + entry("Security release 1.8", "2025-12-01T10:00:00Z", "https://news.example/2025/1.8/")
        + "</feed>"
    )
    start = dt.datetime(2026, 1, 1, tzinfo=UTC)
    try:
        if feed_refs(feed, "https://news.example/feed.xml", start) != ["news.example/2026/2.0/"]:
            problems.append("feeds: the sample feed must give its one new security entry")
        feed_refs(feed.replace("news.example/2026/2.0", "other.example/2.0"), "https://news.example/feed.xml", start)
        problems.append("feeds: an entry on another host must fail")
    except Unreadable as error:
        if "another host" not in str(error):
            problems.append(f"feeds: the sample feed is unreadable ({error})")
    return problems


# --- CVE List -------------------------------------------------------------


def read_deltas(start):
    """The delta log lists the newest fetch first. Read only as far as needed."""
    for size in (1 << 20, 1 << 22, None):
        headers = {"Range": f"bytes=0-{size - 1}"} if size else {}
        text = request(DELTA_LOG, headers=headers, timeout=120).decode("utf-8", "replace")
        decoder, position, deltas = json.JSONDecoder(), text.index("[") + 1, []
        while True:
            while position < len(text) and text[position] in " \r\n\t,":
                position += 1
            try:
                delta, position = decoder.raw_decode(text, position)
            except ValueError:
                break
            deltas.append(delta)
        if deltas and (size is None or parse_time(deltas[-1]["fetchTime"]) < start):
            return deltas
    raise Unreadable("empty delta log")


def summarize_cve(record):
    cna = record.get("containers", {}).get("cna", {})
    description = next(
        (d.get("value", "") for d in cna.get("descriptions", []) if d.get("lang", "").startswith("en")),
        "",
    )
    return {
        "id": record.get("cveMetadata", {}).get("cveId", ""),
        "_affected": cna.get("affected", []),
        "_text": f"{cna.get('title', '')}\n{description}",
    }


def match_cve(summary, rules):
    pairs = [
        ((a.get("vendor") or "").strip(), (a.get(field) or "").strip())
        for a in summary["_affected"]
        for field in ("product", "packageName")
        if a.get(field)
    ] or [("", "")]
    # A record that names another product doesn’t fall back to text matching.
    generic = all(v.lower() in GENERIC_NAMES and p.lower() in GENERIC_NAMES for v, p in pairs)
    hits = []
    for name, rule in rules.items():
        matched = any(
            r["vendor"].search(vendor)
            and r["product"].search(product)
            and (r["text"] is None or r["text"].search(summary["_text"]))
            for r in rule["cna"]
            for vendor, product in pairs
        )
        if not matched and rule["text"] and (generic or rule["text_any_vendor"]):
            matched = bool(rule["text"].search(summary["_text"]))
        if matched:
            hits.append(name)
    return hits


def cve_matches(rules, start, stats):
    deltas = read_deltas(start)
    newest = parse_time(deltas[0]["fetchTime"])
    if dt.datetime.now(UTC) - newest > dt.timedelta(hours=3):
        raise Unreadable("delta log is older than 3 hours")
    links = {
        item["cveId"]: item["githubLink"]
        for delta in deltas
        if parse_time(delta["fetchTime"]) >= start
        for item in delta.get("new", [])
    }
    stats["cve_records"] = len(links)
    matches, failed = [], 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
        futures = [pool.submit(request, url) for url in links.values()]
        for future in concurrent.futures.as_completed(futures):
            try:
                summary = summarize_cve(json.loads(future.result()))
            except (Unreadable, ValueError):
                failed += 1
                continue
            matches += [("cve", summary["id"], name) for name in match_cve(summary, rules)]
    # A record can disappear between the log and the download.
    if failed > max(3, len(links) // 20):
        raise Unreadable(f"{failed} of {len(links)} records")
    return matches


# --- KEV ------------------------------------------------------------------


def kev_matches(rules, relevant, stats):
    """relevant maps the CVE IDs of earlier and current matches to their components."""
    catalog = None
    for number, url in enumerate(KEV_URLS):
        try:
            catalog = json.loads(request(url, timeout=120))
            stats["kev_source"] = "cisa.gov" if number == 0 else "copy on GitHub"
            break
        except (Unreadable, ValueError):
            continue
    if catalog is None:
        raise Unreadable("both copies")
    first_day = (dt.datetime.now(UTC) - KEV_LOOKBACK).date()
    matches = []
    for entry in catalog.get("vulnerabilities", []):
        if dt.date.fromisoformat(entry["dateAdded"]) < first_day:
            continue
        text = f"{entry['vendorProject']} {entry['product']} {entry['vulnerabilityName']}"
        names = set(relevant.get(entry["cveID"], []))
        names |= {name for name, rule in rules.items() if rule["kev"] and rule["kev"].search(text)}
        matches += [("kev", entry["cveID"], name) for name in sorted(names)]
    return matches


# --- upstream projects on GitHub -------------------------------------------


def github_matches(rules, token, stats, warnings):
    start = dt.datetime.now(UTC) - GITHUB_LOOKBACK
    matches = []
    stats["github_sources"] = 0
    for name, rule in rules.items():
        for source in rule["github"]:
            repo = source["repo"]
            try:
                if source["releases"]:
                    stats["github_sources"] += 1
                    for release in json.loads(request(f"{API}/repos/{repo}/releases?per_page=15", token=token)):
                        if release.get("draft") or release.get("prerelease") or not release.get("published_at"):
                            continue
                        notes = f"{release.get('name') or ''}\n{release.get('body') or ''}"
                        if parse_time(release["published_at"]) >= start and SECURITY_NOTES.search(notes):
                            matches.append(("release", f"{repo}@{release['tag_name']}", name))
                if source["advisories"]:
                    stats["github_sources"] += 1
                    url = f"{API}/repos/{repo}/security-advisories?state=published&sort=published&direction=desc&per_page=30"
                    for advisory in json.loads(request(url, token=token)):
                        packages = " ".join(
                            (v.get("package") or {}).get("name") or "" for v in advisory.get("vulnerabilities") or []
                        )
                        text = f"{advisory.get('summary') or ''} {packages}"
                        if not advisory.get("published_at") or parse_time(advisory["published_at"]) < start:
                            continue
                        if source["exclude"] and source["exclude"].search(text):
                            continue
                        matches.append(("advisory", f"{repo}@{advisory['ghsa_id']}", name))
            except (Unreadable, ValueError, KeyError, TypeError) as error:
                warnings.append(f"{repo}: unreadable ({reason(error)})")
    return matches


# --- announcement feeds -----------------------------------------------------


def feed_refs(body, url, start):
    """The Atom entries since start that mention a security fix, as host and path."""
    host = urllib.parse.urlsplit(url).hostname
    try:
        entries = ET.fromstring(body).findall(f"{ATOM}entry")
    except ET.ParseError as error:
        raise Unreadable("no XML") from error
    # A feed in another format has no Atom entries.
    if not entries:
        raise Unreadable("no entries")
    refs = []
    for entry in entries:
        # A later edit of an entry changes this time, so the entry counts as new again.
        try:
            if parse_time(entry.findtext(f"{ATOM}updated") or "") < start:
                continue
        # The message of the error would hold text from the feed.
        except (ValueError, TypeError):
            raise Unreadable("an entry without a time") from None
        if not SECURITY_NOTES.search(" ".join(entry.itertext())):
            continue
        links = [link for link in entry.findall(f"{ATOM}link") if link.get("rel", "alternate") == "alternate"]
        page = urllib.parse.urlsplit(links[0].get("href") or "" if links else "")
        ref = f"{host}{page.path}"
        # The triage reads the page, so a feed can’t name a page of another host.
        if page.scheme != "https" or page.netloc.lower() != host:
            raise Unreadable("an entry links to another host")
        if page.query or not REF.match(ref):
            raise Unreadable("an entry has a link that is no reference")
        refs.append(ref)
    return refs


def feed_matches(rules, stats, warnings):
    start = dt.datetime.now(UTC) - FEED_LOOKBACK
    matches = []
    stats["feeds"] = 0
    for name, rule in rules.items():
        for url in rule["feeds"]:
            stats["feeds"] += 1
            try:
                matches += [("announcement", ref, name) for ref in feed_refs(request(url), url, start)]
            except Unreadable as error:
                warnings.append(f"{urllib.parse.urlsplit(url).hostname}: unreadable ({error})")
    return matches


# --- triage repository ----------------------------------------------------


def read_issues(repo, token):
    since = (dt.datetime.now(UTC) - STATE_LOOKBACK).strftime("%Y-%m-%dT%H:%M:%SZ")
    issues = []
    for page in range(1, 21):
        url = f"{API}/repos/{repo}/issues?state=all&since={since}&per_page=100&page={page}"
        batch = json.loads(request(url, token=token))
        issues += [issue for issue in batch if "pull_request" not in issue]
        if len(batch) < 100:
            return issues
    raise Unreadable("more than 2000 issues")


def known_matches(issues):
    known, relevant = set(), {}
    for issue in issues:
        if not issue["title"].startswith(TITLE):
            continue
        for kind, ref, component in LINE.findall(issue.get("body") or ""):
            known.add((kind, ref))
            if kind == "cve":
                relevant.setdefault(ref, []).append(component)
    return known, relevant


def stalled_issues(issues):
    now = dt.datetime.now(UTC)
    return [
        issue["number"]
        for issue in issues
        if issue["state"] == "open"
        and issue["title"].startswith((TITLE, TEST_TITLE))
        and ACTION_LABEL not in [label["name"] for label in issue["labels"]]
        and now - parse_time(issue["created_at"]) > STALLED_AFTER
    ]


def open_issue(repo, token, title, lines):
    body = "One match per line: kind, reference, component.\n\n" + "\n".join(lines) + "\n"
    issue = json.loads(request(f"{API}/repos/{repo}/issues", token=token, data={"title": title, "body": body}, tries=1))
    return issue["number"]


# --- run ------------------------------------------------------------------


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--watch", default=pathlib.Path(__file__).with_name("watch.json"))
    parser.add_argument("--daily", action="store_true", help="also report the components of tier daily")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--test", action="store_true", help="open a test issue and read no source")
    mode.add_argument("--dry-run", action="store_true", help="print the matches and write nothing")
    mode.add_argument("--check", action="store_true", help="validate watch.json and read no source")
    parser.add_argument("--hosts", help="with --check: dns/hosts.json, whose hosts the components must cover")
    args = parser.parse_args()

    watch = json.loads(pathlib.Path(args.watch).read_text())
    if args.check:
        problems = check(watch, args.hosts)
        print("\n".join(problems) or "watch.json is valid")
        return 1 if problems else 0

    rules = compile_rules(watch)
    repo, triage_token = os.environ.get("TRIAGE_REPOSITORY"), os.environ.get("TRIAGE_TOKEN")
    github_token, ping_url = os.environ.get("GITHUB_TOKEN"), os.environ.get("HEALTHCHECK_URL")
    now = dt.datetime.now(UTC)
    stamp = now.strftime("%Y-%m-%d %H:%M UTC")
    stats, warnings, matches, issues = {}, [], [], []

    if args.dry_run:
        known, relevant = set(), {}
    else:
        if not (repo and triage_token):
            sys.exit("Set TRIAGE_REPOSITORY and TRIAGE_TOKEN, or use --dry-run.")
        try:
            issues = read_issues(repo, triage_token)
        except (Unreadable, ValueError) as error:
            # Without the earlier matches, every match would look new.
            return finish([f"issues of the triage repository: unreadable ({reason(error)})"], ping_url)
        known, relevant = known_matches(issues)
        if stalled := stalled_issues(issues):
            warnings.append("no triage after 3 hours: " + ", ".join(f"#{number}" for number in stalled))

    if args.test:
        number = open_issue(repo, triage_token, f"{TEST_TITLE} ({stamp})", ["- test test test"])
        print(f"Opened test issue #{number}.")
        return finish(warnings, ping_url)

    try:
        matches += cve_matches(rules, now - (CVE_LOOKBACK_DAILY if args.daily else CVE_LOOKBACK), stats)
    except (Unreadable, ValueError, KeyError) as error:
        warnings.append(f"CVE List: unreadable ({reason(error)})")
    for _, ref, component in matches:
        relevant.setdefault(ref, []).append(component)
    try:
        matches += kev_matches(rules, relevant, stats)
    except (Unreadable, ValueError, KeyError) as error:
        warnings.append(f"KEV: unreadable ({reason(error)})")
    matches += github_matches(rules, github_token, stats, warnings)
    matches += feed_matches(rules, stats, warnings)

    exploited = {ref for kind, ref, _ in matches if kind == "kev"} | {r for k, r in known if k == "kev"}
    new = sorted(
        {
            (kind, ref, component)
            for kind, ref, component in matches
            if (kind, ref) not in known
            and REF.match(ref)
            and (args.daily or rules[component]["tier"] == "hourly" or kind == "kev" or ref in exploited)
        }
    )
    stats |= {"matches": len(matches), "new": len(new)}

    if args.dry_run:
        print(json.dumps({"stats": stats, "warnings": warnings, "new": new}, indent=2))
        return 0
    if new:
        lines = [f"- {kind} {ref} {component}" for kind, ref, component in new[:500]]
        try:
            stats["issue"] = open_issue(repo, triage_token, f"{TITLE}: {len(new)} ({stamp})", lines)
        except (Unreadable, ValueError, KeyError) as error:
            warnings.append(f"issue for {len(new)} matches: not created ({reason(error)})")
    print(" ".join(f"{key}={value}" for key, value in stats.items()))
    return finish(warnings, ping_url)


def finish(warnings, ping_url):
    """Report the warnings once, through the ping. The workflow fails only without it."""
    for warning in warnings:
        print(f"::warning::{warning}")
    if not ping_url:
        return 2 if warnings else 0
    try:
        if warnings:
            request(ping_url.rstrip("/") + "/fail", data="\n".join(warnings).encode(), method="POST", timeout=10)
        else:
            request(ping_url, timeout=10)
    except Unreadable as error:
        print(f"::error::ping failed ({error})")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
