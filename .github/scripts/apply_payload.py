"""Write an HFS publisher payload into the dashboard CSV files.

Called by .github/workflows/publish.yml with two environment variables:
  EVENT_TYPE  hfs_trades | hfs_open
  PAYLOAD     the dispatch client_payload as JSON

hfs_trades  {"account": "Acc1", "prefix": "HFS", "rows": "<csv lines>"}
            Rows are appended to <prefix>_TradeCloseLog_<account>.csv.
            A row whose DealTicket is already in the file is skipped, so a
            resend never creates duplicates.
hfs_open    {"account": "Acc1", "prefix": "HFS", "csv": "<csv lines>"}
            Replaces <prefix>_OpenTrades_<account>.csv.

Every field is checked before it is written: the dashboard puts these values
straight into the page, so only plain trading text is accepted.
"""
import json
import os
import re
import sys

CLOSED_HEADER = "ExitTime,Symbol,Direction,Lot,EntryPrice,ExitPrice,NetProfit,Result,EntryTime_Epoch,DealTicket"
OPEN_HEADER = "Time,Symbol,Type,Entry,SL,TP,EntryType"

NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,32}$")
FIELD_RE = re.compile(r"^[A-Za-z0-9 ._:+\-/#()]{0,64}$")


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def clean_lines(text, n_fields, header):
    out = []
    for raw in (text or "").replace("\r", "").split("\n"):
        line = raw.strip()
        if not line or line == header:
            continue
        cols = line.split(",")
        if len(cols) != n_fields:
            print(f"::warning::skipped a row with {len(cols)} fields (expected {n_fields}): {line[:80]}")
            continue
        if not all(FIELD_RE.match(c) for c in cols):
            print(f"::warning::skipped a row with unexpected characters: {line[:80]}")
            continue
        out.append(",".join(c.strip() for c in cols))
    return out


def read_lines(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        return [l.rstrip("\r\n") for l in f if l.strip()]


def write_lines(path, header, rows):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(header + "\n")
        for r in rows:
            f.write(r + "\n")


def main():
    event = os.environ.get("EVENT_TYPE", "")
    try:
        payload = json.loads(os.environ.get("PAYLOAD") or "{}")
    except json.JSONDecodeError as e:
        fail(f"payload is not valid JSON: {e}")

    account = str(payload.get("account", ""))
    prefix = str(payload.get("prefix", "HFS"))
    if not NAME_RE.match(account):
        fail(f"bad account key {account!r} - letters, digits, _ and - only")
    if not NAME_RE.match(prefix):
        fail(f"bad file prefix {prefix!r}")

    if event == "hfs_trades":
        path = f"{prefix}_TradeCloseLog_{account}.csv"
        incoming = clean_lines(payload.get("rows", ""), 10, CLOSED_HEADER)
        existing = [l for l in read_lines(path) if l != CLOSED_HEADER]
        seen = {l.split(",")[-1] for l in existing}
        added = []
        for row in incoming:
            ticket = row.split(",")[-1]
            if not ticket.isdigit():
                print(f"::warning::skipped a row without a numeric DealTicket: {row[:80]}")
                continue
            if ticket in seen:
                continue
            seen.add(ticket)
            added.append(row)
        if added:
            write_lines(path, CLOSED_HEADER, existing + added)
        print(f"{path}: {len(added)} new trade(s), {len(incoming) - len(added)} already there or skipped")

    elif event == "hfs_open":
        path = f"{prefix}_OpenTrades_{account}.csv"
        rows = clean_lines(payload.get("csv", ""), 7, OPEN_HEADER)
        write_lines(path, OPEN_HEADER, rows)
        print(f"{path}: {len(rows)} open position(s)")

    else:
        fail(f"unknown event type {event!r}")


if __name__ == "__main__":
    main()
