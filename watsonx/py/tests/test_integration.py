import json
import tempfile
import unittest
from pathlib import Path

from davidkhala.ibm.watsonx.data.integration import download

PID = "11111111-1111-1111-1111-111111111111"
JOB = "22222222-2222-2222-2222-222222222222"
FLOW = "33333333-3333-3333-3333-333333333333"
PIPELINE = "44444444-4444-4444-4444-444444444444"


class FakeClient:
    project_id = PID

    def __init__(self, assets):
        self.assets = assets

    def search(self, asset_type):
        return [a for a in self.assets.values() if a["metadata"]["asset_type"] == asset_type]

    def get_asset(self, asset_id):
        return self.assets.get(asset_id)

    def pipeline_templates(self, pipeline_id):
        return {f"{pipeline_id}-0": {"template": f"tasks: [{{job: {FLOW}}}]", "flow": {"nodes": []}}}

    def jobs_of(self, asset_id):
        return [JOB.upper()]

    def download_attachment(self, asset_id, attachment_id):
        return json.dumps({"nodes": [{"job": JOB, "project": PID}]}).encode()


def asset(asset_id, asset_type, name, entity=None, attachments=None):
    return {
        "metadata": {"asset_id": asset_id, "asset_type": asset_type, "name": name},
        "entity": entity or {},
        "attachments": attachments or [],
    }


class DownloadTest(unittest.TestCase):
    def test_find_uuids_lowercases(self):
        self.assertEqual(download.find_uuids(f"x {JOB.upper()} y"), {JOB})

    def test_safe_name(self):
        self.assertEqual(download.safe_name('a/b c:d'), "a_b_c_d")

    def test_download_follows_references(self):
        client = FakeClient({
            PIPELINE: asset(PIPELINE, "orchestration_flow", "my pipe", attachments=[{"id": "att", "name": "flow.json"}]),
            JOB: asset(JOB, "job", "my job"),
            FLOW: asset(FLOW, "data_intg_flow", "my flow"),
        })
        with tempfile.TemporaryDirectory() as tmp:
            saved = download.download(client, [download.PIPELINE_TYPE], Path(tmp))
            self.assertEqual(saved, 3)
            self.assertTrue((Path(tmp) / "orchestration_flow" / f"my_pipe-{PIPELINE}" / "flow.json").exists())
            self.assertTrue((Path(tmp) / "orchestration_flow" / f"my_pipe-{PIPELINE}" / f"{PIPELINE}-0.tekton.yaml").exists())
            self.assertTrue((Path(tmp) / "orchestration_flow" / f"my_pipe-{PIPELINE}" / f"{PIPELINE}-0.flow.json").exists())
            self.assertTrue((Path(tmp) / "job" / f"my_job-{JOB}" / "asset.json").exists())
            self.assertTrue((Path(tmp) / "data_intg_flow" / f"my_flow-{FLOW}" / "asset.json").exists())


if __name__ == "__main__":
    unittest.main()
