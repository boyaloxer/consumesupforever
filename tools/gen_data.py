"""Writes ../Data.lua: the consumables Consumes Up Forever knows, from the wowsims Forever database.

    py tools/gen_data.py [--wowsims <path to the wowsims/forever checkout>] [--refresh]

The list of consumables, their levels, exclusive groups, classes and weapon enchants come from
wowsims' assets/database/db.json (update that checkout first: git fetch, git checkout origin/master).
Which buff each one leaves on the player - for a food the Well Fed behind its eating spell - and
how long it lasts come from the Forever client's DB2 tables, downloaded from wago.tools once and
kept in %TEMP%/consumesup (--refresh downloads them again).
"""
import argparse
import csv
import io
import json
import os
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
CACHE = os.path.join(os.environ.get("TEMP", "."), "consumeprep")
TABLES = ("SpellEffect", "SpellName", "SpellMisc", "SpellDuration")

# wowsims ConsumableType -> the page it is listed on (None: not a buff the button keeps up).
PAGE = {1: "potion", 2: "flask", 3: "food", 4: "scroll", 5: None, 6: "weapon", 7: "other", 8: None, 9: None,
        10: None, 11: "elixir", 12: None, 13: "weapon", None: "other"}
PAGE_ORDER = ("flask", "elixir", "scroll", "food", "weapon", "potion", "other")
CLASS = {1: "WARRIOR", 2: "PALADIN", 3: "HUNTER", 4: "ROGUE", 5: "PRIEST", 7: "SHAMAN", 8: "MAGE", 9: "WARLOCK",
         11: "DRUID"}

AURA_EFFECTS = {6, 27, 35, 65, 119, 128, 129, 143}   # apply aura and the area auras
MIN_BUFF_MS = 5 * 60 * 1000     # shorter than this is a cooldown to time, not a buff to keep up
ENCHANT_TEMPORARY, ENCHANT_IMBUE = 54, 360


def table(name, refresh):
    path = os.path.join(CACHE, name + ".csv")
    if refresh or not os.path.exists(path):
        os.makedirs(CACHE, exist_ok=True)
        url = "https://wago.tools/db2/%s/csv?product=wowf" % name
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with open(path, "wb") as f:
            f.write(urllib.request.urlopen(req, timeout=300).read())
    with io.open(path, encoding="utf-8", errors="ignore") as f:
        return list(csv.DictReader(f))


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wowsims", default=r"C:\Users\Vizer\dev\wowsims-forever")
    ap.add_argument("--refresh", action="store_true")
    ap.add_argument("--report", action="store_true", help="print what was left out and why")
    args = ap.parse_args()

    effects = {}
    for r in table("SpellEffect", args.refresh):
        effects.setdefault(int(r["SpellID"]), []).append(
            (int(r["Effect"]), int(r["EffectAura"]), int(r["EffectTriggerSpell"])))
    names = {int(r["ID"]): r["Name_lang"] for r in table("SpellName", args.refresh)}
    durations = {int(r["ID"]): int(r["Duration"]) for r in table("SpellDuration", args.refresh)}
    duration_of = {}
    for r in table("SpellMisc", args.refresh):
        if int(r["DifficultyID"]) == 0:
            duration_of[int(r["SpellID"])] = durations.get(int(r["DurationIndex"]), 0)

    def lasting(spell):
        """The spell puts an aura on its target that lasts long enough to be a buff."""
        if not any(e[0] in AURA_EFFECTS for e in effects.get(spell, ())):
            return False
        ms = duration_of.get(spell, 0)
        return ms < 0 or ms >= MIN_BUFF_MS

    def triggered(spell):
        return [e[2] for e in effects.get(spell, ()) if e[2] > 0]

    db = json.load(io.open(os.path.join(args.wowsims, "assets", "database", "db.json"), encoding="utf-8"))
    try:
        rev = subprocess.check_output(["git", "-C", args.wowsims, "log", "-1", "--format=%h %ad", "--date=short"],
                                      text=True).strip()
    except Exception:  # noqa
        rev = "unknown"

    out, left_out = [], []
    for c in db["consumables"]:
        page = PAGE.get(c.get("type"))
        if not page:
            continue
        uses = [e["buffId"] for e in c.get("itemEffects", []) if e.get("buffId")]
        entry = {"id": c["id"], "page": page, "name": c["name"], "lvl": c.get("lvl", 0)}
        if c.get("groupKey"):
            entry["group"], entry["groupName"] = c["groupKey"], c.get("groupName") or c["groupKey"]
        if c.get("classAllowlist"):
            entry["classes"] = [CLASS[x] for x in c["classAllowlist"] if x in CLASS]
        if c.get("holiday"):
            entry["holiday"] = c["holiday"]

        if page == "weapon":
            kinds = {e[0] for u in uses for e in effects.get(u, ())}
            if ENCHANT_IMBUE in kinds:
                entry["imbue"] = True
            elif ENCHANT_TEMPORARY not in kinds and c.get("type") == 13:
                entry["imbue"] = True      # no row says which: wowsims types it as an imbue
            entry["enchant"] = (c.get("temporaryEnchant") or {}).get("effectId", 0)
            entry["subclasses"] = c.get("weaponSubclassMask", 0)
            entry["invtypes"] = c.get("weaponInventoryTypeMask", 0)
        else:
            auras, eating = [], None
            for u in uses:
                behind = [t for t in triggered(u) if lasting(t)]
                if lasting(u):
                    auras.append(u)         # the on-use spell is the buff
                elif behind:                # a food: the buff is what its eating spell triggers
                    auras += behind
                    if page == "food":
                        eating = u
            auras = sorted(set(auras))
            if not auras:
                if page == "food" and uses and any(e[1] in (23, 226) for e in effects.get(uses[0], ())):
                    # Eating that ends in a buff the tables do not name: found in game by its name.
                    entry["auras"], entry["eat"], entry["wellFed"] = [], uses[0], True
                    out.append(entry)
                    left_out.append((c["name"], "kept, Well Fed by name only"))
                    continue
                left_out.append((c["name"], "no lasting buff"))
                continue
            entry["auras"] = auras
            if eating:
                entry["eat"] = eating
            entry["auraNames"] = sorted({names[a] for a in auras if a in names})
            if "Well Fed" in entry["auraNames"]:
                entry["wellFed"] = True     # one Well Fed at a time, whichever food gave it
                entry.setdefault("group", "Well Fed")
                entry.setdefault("groupName", "Well Fed")
        out.append(entry)

    out.sort(key=lambda e: (PAGE_ORDER.index(e["page"]), -e["lvl"], e["name"]))

    lines = [
        "-- Generated by tools/gen_data.py from the wowsims Forever database (%s) and the client's" % rev,
        "-- spell tables. Do not edit by hand: run the script again when new consumables appear.",
        "local _, ns = ...",
        "ns.DataVersion = %s" % lua_str("wowsims " + rev),
        "ns.Data = {",
    ]
    for e in out:
        f = ["id = %d" % e["id"], "page = %s" % lua_str(e["page"]), "name = %s" % lua_str(e["name"]),
             "lvl = %d" % e["lvl"]]
        if "auras" in e:
            f.append("auras = { %s }" % ", ".join(str(a) for a in e["auras"]))
        if "eat" in e:
            f.append("eat = %d" % e["eat"])
        if e.get("wellFed"):
            f.append("wellFed = true")
        if "group" in e:
            f.append("group = %s" % lua_str(e["group"]))
            f.append("groupName = %s" % lua_str(e["groupName"]))
        if "classes" in e:
            f.append("classes = { %s }" % ", ".join("%s = true" % k for k in e["classes"]))
        if "holiday" in e:
            f.append("holiday = %s" % lua_str(e["holiday"]))
        if e["page"] == "weapon":
            f.append("imbue = %s" % ("true" if e.get("imbue") else "false"))
            f.append("enchant = %d" % e["enchant"])
            if e["subclasses"]:
                f.append("subclasses = %d" % e["subclasses"])
            if e["invtypes"]:
                f.append("invtypes = %d" % e["invtypes"])
        lines.append("    { %s }," % ", ".join(f))
    lines.append("}")
    with io.open(os.path.join(HERE, "..", "Data.lua"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")

    counts = {}
    for e in out:
        counts[e["page"]] = counts.get(e["page"], 0) + 1
    print("Data.lua: %d consumables %s" % (len(out), counts))
    if args.report:
        for name, why in left_out:
            print("  %-40s %s" % (name, why))
        for e in out:
            if e["page"] in ("food", "potion", "other"):
                print("  + %-8s L%-2d %-36s %s %s" % (e["page"], e["lvl"], e["name"], e.get("auras"),
                                                     e.get("auraNames")))


if __name__ == "__main__":
    sys.exit(main())
