"""Weekly updater for the Ethan v Trevor predictions site.

Pulls Premier League and Middlesbrough (Championship) fixtures and results from
football-data.org and writes them into the Supabase "fixtures" table.
It never touches picks ("preds") or lock-ins ("locks").

Needs three environment variables (set as GitHub Actions secrets):
  SUPABASE_URL          e.g. https://abcd1234.supabase.co
  SUPABASE_SERVICE_KEY  the Secret key (sb_secret_...) or legacy service_role key - keep secret
  FOOTBALL_DATA_TOKEN   free token from https://www.football-data.org/client/register
Optional: DAYS_BACK (default 10), DAYS_AHEAD (default 10), DRY_RUN=1 to print without writing.
"""
import json, os, re, sys, time, urllib.parse, urllib.request
from datetime import date, datetime, timedelta, timezone
from zoneinfo import ZoneInfo

UK = ZoneInfo("Europe/London")
TEAM = "Middlesbrough"
COMPS = {"PL": "Premier League", "ELC": "Championship"}

NAME_FIX = {  # football-data names -> names used on the site
    "Brighton & Hove Albion": "Brighton & Hove Albion",
    "Wolverhampton Wanderers": "Wolverhampton Wanderers",
}

def team_name(raw):
    n = (raw or "").strip()
    n = re.sub(r"\s+(FC|AFC)$", "", n)          # "Arsenal FC" -> "Arsenal", "Hull City AFC" -> "Hull City"
    return NAME_FIX.get(n, n)

def slug(s):
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")

# ---------------- HTTP helpers ----------------
def http(method, url, headers=None, body=None, tries=3):
    data = json.dumps(body).encode() if body is not None else None
    for attempt in range(tries):
        req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                txt = r.read().decode()
                return json.loads(txt) if txt else None
        except urllib.error.HTTPError as e:
            msg = e.read().decode()[:300]
            if e.code == 429 and attempt < tries - 1:
                time.sleep(65); continue
            raise RuntimeError(f"{method} {url} -> {e.code}: {msg}")

def fd_matches(comp, d_from, d_to, token):
    q = urllib.parse.urlencode({"dateFrom": d_from.isoformat(), "dateTo": d_to.isoformat()})
    out = http("GET", f"https://api.football-data.org/v4/competitions/{comp}/matches?{q}",
               {"X-Auth-Token": token})
    time.sleep(7)  # free tier: 10 calls a minute
    return (out or {}).get("matches", [])

class Supa:
    def __init__(self, url, key, dry=False):
        self.base = url.rstrip("/") + "/rest/v1/fixtures"
        self.h = {"apikey": key, "Content-Type": "application/json", "Prefer": "return=minimal"}
        if key.startswith("eyJ"):            # legacy service_role key (a JWT) also goes in Authorization
            self.h["Authorization"] = f"Bearer {key}"
        self.dry = dry
    def all(self):
        return http("GET", self.base + "?select=*&limit=5000", self.h)
    def patch(self, fid, changes):
        if self.dry: print("  DRY patch", fid, changes); return
        http("PATCH", self.base + "?id=eq." + urllib.parse.quote(fid), self.h, changes)
    def insert(self, row):
        if self.dry: print("  DRY insert", row); return
        http("POST", self.base, self.h, row)

# ---------------- main logic ----------------
def to_row(m, league):
    ko = datetime.fromisoformat(m["utcDate"].replace("Z", "+00:00")).astimezone(UK)
    home, away = team_name(m["homeTeam"].get("name")), team_name(m["awayTeam"].get("name"))
    ft = (m.get("score") or {}).get("fullTime") or {}
    finished = m.get("status") == "FINISHED" and ft.get("home") is not None
    timed = m.get("status") not in ("SCHEDULED",) or ko.strftime("%H:%M") != "00:00"
    return {
        "ext_id": m["id"], "league": league, "home": home, "away": away,
        "match_date": ko.date().isoformat(),
        "kick_off": ko.strftime("%H:%M") if timed else None,
        "home_score": ft.get("home") if finished else None,
        "away_score": ft.get("away") if finished else None,
        "postponed": m.get("status") in ("POSTPONED", "CANCELLED", "SUSPENDED"),
    }

def run(matches_by_comp, existing, db, today):
    by_ext = {f["ext_id"]: f for f in existing if f.get("ext_id")}
    by_pair = {(f["league"], f["home"], f["away"]): f for f in existing}
    by_id = {f["id"]: f for f in existing}
    added = scored = moved = linked = 0
    for comp, matches in matches_by_comp.items():
        league = COMPS[comp]
        for m in matches:
            r = to_row(m, league)
            if comp == "ELC" and TEAM not in (r["home"], r["away"]):
                continue
            cur = by_ext.get(r["ext_id"]) or by_pair.get((league, r["home"], r["away"]))
            if cur is None:
                fid = f'{r["match_date"]}-{slug(r["home"])}-{slug(r["away"])}'
                cur = by_id.get(fid)
            if cur is None:
                if r["postponed"] or date.fromisoformat(r["match_date"]) < today - timedelta(days=1) and r["home_score"] is None:
                    continue
                row = {k: r[k] for k in ("ext_id", "league", "home", "away", "match_date", "kick_off", "home_score", "away_score")}
                row["id"] = fid
                print(f'+ {r["match_date"]} {r["kick_off"] or "TBC"} {league}: {r["home"]} v {r["away"]}')
                db.insert(row); added += 1
                continue
            ch = {}
            if cur.get("ext_id") != r["ext_id"]: ch["ext_id"] = r["ext_id"]; linked += 1
            if r["home_score"] is not None and (cur.get("home_score"), cur.get("away_score")) != (r["home_score"], r["away_score"]):
                ch.update(home_score=r["home_score"], away_score=r["away_score"]); scored += 1
                print(f'= {cur["home"]} {r["home_score"]}-{r["away_score"]} {cur["away"]}')
            if r["home_score"] is None and not r["postponed"] and cur.get("home_score") is None:
                if cur.get("match_date") != r["match_date"] or (r["kick_off"] and cur.get("kick_off") != r["kick_off"]):
                    ch.update(match_date=r["match_date"], kick_off=r["kick_off"] or cur.get("kick_off")); moved += 1
                    print(f'~ {cur["home"]} v {cur["away"]} now {r["match_date"]} {r["kick_off"] or "TBC"}')
            if ch:
                ch["updated_at"] = datetime.now(timezone.utc).isoformat()
                db.patch(cur["id"], ch)
    print(f"Done: {added} fixtures added, {scored} scores filled, {moved} date/time changes, {linked} existing fixtures matched up.")
    return added, scored, moved

def main():
    url, key, tok = (os.environ.get(k, "").strip() for k in ("SUPABASE_URL", "SUPABASE_SERVICE_KEY", "FOOTBALL_DATA_TOKEN"))
    if not (url and key and tok):
        sys.exit("Missing SUPABASE_URL, SUPABASE_SERVICE_KEY or FOOTBALL_DATA_TOKEN.")
    back, ahead = int(os.environ.get("DAYS_BACK", 10)), int(os.environ.get("DAYS_AHEAD", 10))
    today = datetime.now(UK).date()
    db = Supa(url, key, dry=os.environ.get("DRY_RUN") == "1")
    existing = db.all()
    windows = [(today - timedelta(days=back), today), (today + timedelta(days=1), today + timedelta(days=ahead))]
    matches = {c: [m for a, b in windows for m in fd_matches(c, a, b, tok)] for c in COMPS}
    for c, ms in matches.items():
        mine = [m for m in ms if c == "PL" or TEAM in (team_name(m["homeTeam"].get("name")), team_name(m["awayTeam"].get("name")))]
        print(f"{COMPS[c]}: {len(ms)} matches from football-data.org ({len(mine)} relevant)")
    run(matches, existing, db, today)

if __name__ == "__main__":
    main()
