"""Spouští SQL soubor Capstone části 1 proti školnímu ClickHouse.

Použití:
  python capstone_run.py setup            jen sekce 1 (databáze + tabulka)
  python capstone_run.py local <soubor>   import z lokálního .csv.gz (stejný SELECT jako v SQL souboru)
  python capstone_run.py s3               sekce 2 přesně podle SQL souboru (soubor musí být v /upload)
  python capstone_run.py check            sekce 3 a 4 (kontroly + Window dotazy)

Přihlášení se čte z ~/.dbt/profiles.yml, heslo se nikam nevypisuje.
"""
import re
import sys
from pathlib import Path

import clickhouse_connect
import yaml

SQL_FILE = Path(__file__).with_name("fenyko_matej_capstone_cast1.sql")
TABLE = "fenyko_matej_capstone_raw.beer_reviews"
EXPECTED_ROWS = 1_586_614

# Struktura zdrojového CSV (pro import bez S3)
CSV_STRUCTURE = (
    "brewery_id Nullable(Int64), brewery_name Nullable(String), review_time Nullable(Int64), "
    "review_overall Nullable(Float64), review_aroma Nullable(Float64), review_appearance Nullable(Float64), "
    "review_profilename Nullable(String), beer_style Nullable(String), review_palate Nullable(Float64), "
    "review_taste Nullable(Float64), beer_name Nullable(String), beer_abv Nullable(Float64), "
    "beer_beerid Nullable(Int64)"
)


def connect():
    cfg = yaml.safe_load((Path.home() / ".dbt" / "profiles.yml").read_text(encoding="utf-8"))
    o = cfg["dbs_project"]["outputs"]["dev"]
    return clickhouse_connect.get_client(
        host=o["host"], port=o["port"], username=o["user"], password=o["password"],
        secure=o["secure"], verify=o["verify"], send_receive_timeout=300,
    )


def sections():
    """Rozdělí SQL soubor na sekce 1-4 a každou na jednotlivé příkazy."""
    text = SQL_FILE.read_text(encoding="utf-8")
    parts = re.split(r"^-- ([1-4])\. .*$", text, flags=re.M)
    out = {}
    for num, body in zip(parts[1::2], parts[2::2]):
        body = re.sub(r"--.*", "", body)
        out[int(num)] = [s.strip() for s in body.split(";") if s.strip()]
    return out


def run(client, stmt):
    print("\n>>>", " ".join(stmt.split())[:110])
    if re.match(r"(CREATE|TRUNCATE|INSERT)", stmt):
        client.command(stmt)
        print("OK")
        return
    res = client.query(stmt)
    print(" | ".join(res.column_names))
    for row in res.result_rows[:130]:
        print(" | ".join(str(v) for v in row))


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode not in ("setup", "local", "s3", "check"):
        sys.exit(__doc__)
    sec = sections()
    client = connect()

    if mode == "setup":
        for s in sec[1]:
            run(client, s)
    elif mode == "local":
        insert = next(s for s in sec[2] if s.startswith("INSERT"))
        insert = re.sub(r"FROM s3\(.*\)$", f"FROM input('{CSV_STRUCTURE}') FORMAT CSVWithNames", insert, flags=re.S)
        data = Path(sys.argv[2]).read_bytes()
        client.command(f"TRUNCATE TABLE {TABLE}")
        # raw_insert neumí SELECT ... FROM input(), proto se dotaz posílá v parametru a data v těle požadavku
        client._raw_request(data, {"query": insert}, {"Content-Encoding": "gzip"})
    elif mode == "s3":
        for s in sec[2]:
            run(client, s)
    elif mode == "check":
        for s in sec[3] + sec[4]:
            run(client, s)

    if mode != "setup":
        n = client.command(f"SELECT count() FROM {TABLE}")
        print(f"\nŘádků v tabulce: {n} (očekáváno {EXPECTED_ROWS})")
        if int(n) != EXPECTED_ROWS:
            sys.exit("CHYBA: počet řádků nesedí")


if __name__ == "__main__":
    main()
