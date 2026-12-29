"""Compare a UTC GKG window against Bronze by record ID and multiplicity, read-only."""
import argparse
from collections import Counter
from datetime import datetime, timedelta, timezone
import io
import json
import urllib.request
import zipfile

from google.cloud import bigquery


def source_ids(stamp):
    url = f"https://data.gdeltproject.org/gdeltv2/{stamp}.gkg.csv.zip"
    with urllib.request.urlopen(url, timeout=60) as response:
        if response.geturl() != url:
            raise ValueError(f"Unexpected redirect for {stamp}")
        data = response.read()
    # Use physical lines, independently of the production CSV parser.
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        if len(archive.namelist()) != 1:
            raise ValueError(f"Unexpected archive layout for {stamp}")
        with archive.open(archive.namelist()[0]) as member:
            ids = Counter(line.split(b"\t", 1)[0].decode("ascii") for line in member)
    if not ids or not all(value.startswith(stamp + "-") for value in ids):
        raise ValueError(f"Missing or invalid source IDs for {stamp}")
    return ids


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("start", help="First 15-minute batch in UTC, YYYYMMDDHHMM")
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--project", help="Compare all four source files with retained Bronze rows")
    target.add_argument("--source-only", action="store_true", help="Reference window with no warehouse lookup")
    args = parser.parse_args()
    start = datetime.strptime(args.start, "%Y%m%d%H%M").replace(tzinfo=timezone.utc)
    if start.minute % 15 or len(args.start) != 12:
        parser.error("Use a 15-minute UTC boundary")
    stamps = [(start + timedelta(minutes=15*i)).strftime("%Y%m%d%H%M%S") for i in range(4)]
    source = {stamp: source_ids(stamp) for stamp in stamps}
    result = {"source_rows": {stamp: sum(ids.values()) for stamp, ids in source.items()}}
    expected = sum(source.values(), Counter())
    result["source_total"] = sum(expected.values())
    if args.project:
        client = bigquery.Client(project=args.project)
        config = bigquery.QueryJobConfig(maximum_bytes_billed=500_000_000, query_parameters=[
            bigquery.ArrayQueryParameter("stamps", "STRING", stamps)])
        job = client.query("""
            SELECT source_record_id FROM bronze.gdelt_news_raw
            WHERE SUBSTR(source_record_id, 1, 14) IN UNNEST(@stamps)
        """, job_config=config)
        actual = Counter(row["source_record_id"] for row in job.result())
        result.update(job_id=job.job_id, bronze_rows=sum(actual.values()),
                      missing=sum((expected-actual).values()), extra=sum((actual-expected).values()))
    print(json.dumps(result, sort_keys=True))
    return int(bool(result.get("missing") or result.get("extra")))


if __name__ == "__main__":
    raise SystemExit(main())
