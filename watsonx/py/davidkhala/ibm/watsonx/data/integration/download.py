import io
import json
import os
import re
import sys
import zipfile
from pathlib import Path

from davidkhala.ibm.watsonx.data.integration import Client, connection_parser

PIPELINE_TYPE = "orchestration_flow"
# Attachments of these asset types are data payloads, not definitions: keep metadata only.
NO_ATTACHMENT_TYPES = {"data_asset"}
UUID_RE = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I)


def find_uuids(text: str) -> set[str]:
    return {m.lower() for m in UUID_RE.findall(text)}


def safe_name(name: str) -> str:
    return re.sub(r'[\\/:*?"<>|\s]+', "_", name).strip("._") or "unnamed"


def save_asset(client: Client, asset: dict, out: Path) -> set[str]:
    """Write asset metadata + attachments; return UUIDs referenced by its content."""
    meta = asset["metadata"]
    folder = out / meta["asset_type"] / f"{safe_name(meta['name'])}-{meta['asset_id']}"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "asset.json").write_text(json.dumps(asset, indent=2, ensure_ascii=False), encoding="utf-8")

    refs = find_uuids(json.dumps(asset.get("entity", {})))
    if meta["asset_type"] not in NO_ATTACHMENT_TYPES:
        for att in asset.get("attachments", []):
            content = client.download_attachment(meta["asset_id"], att["id"])
            name = safe_name(att.get("name") or Path(att.get("object_key") or att["id"]).name)
            if zipfile.is_zipfile(io.BytesIO(content)):  # pipeline versions are zip files holding pipeline.json
                (folder / f"{name}.zip").write_bytes(content)
                with zipfile.ZipFile(io.BytesIO(content)) as z:
                    z.extractall(folder / name)
                    for member in z.namelist():
                        refs |= find_uuids(z.read(member).decode("utf-8", errors="ignore"))
            else:
                (folder / name).write_bytes(content)
                refs |= find_uuids(content.decode("utf-8", errors="ignore"))
    if meta["asset_type"] == PIPELINE_TYPE:
        for vid, forms in client.pipeline_templates(meta["asset_id"]).items():
            (folder / f"{vid}.tekton.yaml").write_text(forms["template"], encoding="utf-8")
            flow = json.dumps(forms["flow"], indent=2, ensure_ascii=False) if not isinstance(forms["flow"], str) else forms["flow"]
            (folder / f"{vid}.flow.json").write_text(flow, encoding="utf-8")
            refs |= find_uuids(forms["template"]) | find_uuids(flow)
        refs |= {j.lower() for j in client.jobs_of(meta["asset_id"])}
    refs.discard(meta["asset_id"].lower())
    refs.discard(client.project_id.lower())
    return refs


def download(client: Client, asset_types: list[str], out: Path, asset_ids: list[str] | None = None) -> int:
    """Download root assets (the given ids, or all assets of asset_types) and what they reference."""
    queue: list[str] = [i.lower() for i in asset_ids or []]
    if not queue:
        for t in asset_types:
            for item in client.search(t):
                queue.append(item["metadata"]["asset_id"])
    seen: set[str] = set(queue)
    print(f"found {len(queue)} root asset(s)")

    saved = 0
    while queue:
        asset = client.get_asset(queue.pop(0))
        if asset is None:
            continue
        saved += 1
        meta = asset["metadata"]
        print(f"[{saved}] {meta['asset_type']}: {meta['name']} ({meta['asset_id']})")
        for ref in save_asset(client, asset, out):
            if ref not in seen:
                seen.add(ref)
                queue.append(ref)
    return saved


def main() -> int:
    p = connection_parser(__doc__)
    p.add_argument("--asset-type", action="append", default=None,
                   help="download every asset of this type (e.g. orchestration_flow, data_intg_flow, job), repeatable")
    p.add_argument("--asset-id", action="append", default=None,
                   help="download this asset (any type), repeatable; when given, --asset-type is ignored")
    p.add_argument("--output", type=Path, default=Path("output"), help="output directory (default ./output)")
    args = p.parse_args()
    if not args.asset_id and not args.asset_type:
        p.error("--asset-id or --asset-type is required")

    client = Client(args.region, os.environ["IBMCLOUD_API_KEY"], args.project_id)
    saved = download(client, args.asset_type or [], args.output, args.asset_id)
    print(f"saved {saved} asset(s) to {args.output.resolve()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
