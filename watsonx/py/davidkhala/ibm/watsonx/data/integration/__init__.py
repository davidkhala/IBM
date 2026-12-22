import argparse

import requests
from davidkhala.utils.http_request import Request
from requests import HTTPError

IAM_URL = "https://iam.cloud.ibm.com/identity/token"
TIMEOUT = 60


def api_url(region: str) -> str:
    """Platform API base URL of a region code (e.g. `ca-tor`, `au-syd`), mirroring the portal `https://<region>.dai.cloud.ibm.com`."""
    return f"https://api.{region}.dai.cloud.ibm.com"


class Client(Request):
    def __init__(self, region: str, api_key: str, project_id: str):
        super().__init__()
        self.api_url = api_url(region)
        self.api_key = api_key
        self.project_id = project_id
        self.options["timeout"] = TIMEOUT
        self.options["headers"]["Project-ID"] = project_id
        self.login()

    def login(self):
        self.options["headers"].pop("Authorization", None)
        r = super().request(IAM_URL, "POST",
                            data={"grant_type": "urn:ibm:params:oauth:grant-type:apikey", "apikey": self.api_key})
        self.set_bearer(r["access_token"])

    def request(self, url, method: str, params: dict | None = None, **kwargs):
        """Call the platform API with `project_id` added to the query; the IAM token is renewed once on 401."""
        params = {"project_id": self.project_id, **(params or {})}
        try:
            return super().request(url, method, params=params, **kwargs)
        except HTTPError as e:
            if e.response.status_code != 401:
                raise
        self.login()
        return super().request(url, method, params=params, **kwargs)

    def search(self, asset_type: str):
        """Yield all assets of a type in the project."""
        body = {"query": "*:*", "limit": 100}
        while True:
            data = self.request(f"{self.api_url}/v2/asset_types/{asset_type}/search", "POST", json=body)
            yield from data.get("results", [])
            nxt = data.get("next")
            if not nxt or not data.get("results"):
                return
            body = {k: nxt[k] for k in ("query", "limit", "bookmark") if k in nxt}

    def get_asset(self, asset_id: str) -> dict | None:
        try:
            return self.request(f"{self.api_url}/v2/assets/{asset_id}", "GET")
        except HTTPError as e:
            if e.response.status_code in (400, 403, 404):  # not an asset of this project
                return None
            raise

    def pipeline_templates(self, pipeline_id: str) -> dict[str, dict]:
        """Tekton template and editor flow of every version of a pipeline, including the working copy `<id>-0`
        (the only one a never-saved VOLATILE pipeline has; it is what trial runs execute)."""
        r = self.request(f"{self.api_url}/apis/v1/pipeline_versions", "GET",
                         params={"resource_key.type": "PIPELINE", "resource_key.id": pipeline_id})
        version_ids = [v["id"] for v in r.get("versions", [])]
        if f"{pipeline_id}-0" not in version_ids:
            version_ids.append(f"{pipeline_id}-0")
        templates = {}
        for vid in version_ids:
            try:
                templates[vid] = self.request(f"{self.api_url}/apis/v1/pipeline_versions/{vid}/templates", "GET",
                                              params={"format": "all"})
            except HTTPError as e:
                if e.response.status_code != 404:
                    raise
        return templates

    def jobs_of(self, asset_id: str) -> list[str]:
        r = self.request(f"{self.api_url}/v2/jobs", "GET", params={"asset_ref": asset_id, "limit": 200})
        return [j["metadata"]["asset_id"] for j in r.get("results", [])]

    def download_attachment(self, asset_id: str, attachment_id: str) -> bytes:
        url = self.request(f"{self.api_url}/v2/assets/{asset_id}/attachments/{attachment_id}", "GET")["url"]
        if url.startswith("/"):
            f = requests.get(self.api_url + url, headers=self.options["headers"], timeout=TIMEOUT)
        else:  # signed object-storage URL: must not carry the bearer token
            f = requests.get(url, timeout=TIMEOUT)
        f.raise_for_status()
        return f.content


def connection_parser(description: str) -> argparse.ArgumentParser:
    """Argument parser with the options shared by the download, upload and delete modules."""
    p = argparse.ArgumentParser(description=description)
    p.add_argument("--region", required=True, help="region code, e.g. ca-tor, au-syd")
    p.add_argument("--project-id", required=True, help="project GUID")
    return p
