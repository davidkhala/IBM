"""Upload a pipeline file (flow JSON or version zip, as saved by the download module) as a new pipeline."""
import os
import sys
from pathlib import Path

from davidkhala.ibm.watsonx.data.integration import Client, connection_parser


def upload(client: Client, file: Path, name: str) -> str:
    """Create a new pipeline named `name` from `file`; return its id."""
    with file.open("rb") as fh:
        r = client.request(f"{client.api_url}/apis/v1/pipelines/upload", "POST", params={"name": name},
                           files={"uploadfile": (file.name, fh)})
    return r["id"]


def main() -> int:
    p = connection_parser(__doc__)
    p.add_argument("--file", type=Path, required=True,
                   help="<version_id>.flow.json or a version .zip written by the download module")
    p.add_argument("--name", required=True, help="name of the new pipeline")
    args = p.parse_args()

    pipeline_id = upload(Client(args.region, os.environ["IBMCLOUD_API_KEY"], args.project_id), args.file, args.name)
    print(f"created pipeline {args.name} ({pipeline_id})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
