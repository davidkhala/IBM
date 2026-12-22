import os
import sys

from davidkhala.ibm.watsonx.data.integration import Client, connection_parser


def delete(client: Client, asset_id: str) -> None:
    client.request(f"{client.api_url}/v2/assets/{asset_id}", "DELETE")


def main() -> int:
    p = connection_parser(__doc__)
    p.add_argument("asset_id", nargs="+", help="asset id(s) to delete")
    args = p.parse_args()

    client = Client(args.region, os.environ["IBMCLOUD_API_KEY"], args.project_id)
    for asset_id in args.asset_id:
        delete(client, asset_id)
        print(f"deleted {asset_id}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
