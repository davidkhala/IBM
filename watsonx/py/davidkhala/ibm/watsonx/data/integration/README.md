# CP4D as a Service Pipeline scripts

Download Orchestration Pipelines (asset type `orchestration_flow`) from a CP4D as a Service project, together with the assets they reference (jobs, DataStage flows, connections, parameter sets, ...); upload a downloaded pipeline as a new copy; delete assets.

Run from `watsonx/py`:
```powershell
$env:IBMCLOUD_API_KEY = "<api key>"
uv run python -m davidkhala.ibm.watsonx.data.integration.download --region au-syd --project-id <project guid> --asset-id <pipeline id>
```

Options shared by all modules:

| Option | Description |
| --- | --- |
| `--region` | required, region code such as `ca-tor` or `au-syd` (the `<region>` in the portal URL `https://<region>.dai.cloud.ibm.com`) |
| `--project-id` | required, project GUID |

The API URL is `https://api.<region>.dai.cloud.ibm.com`; `Client(region, api_key, project_id)` builds it from the region code.

## download
`python -m davidkhala.ibm.watsonx.data.integration.download`

1. Get an IAM token from `IBMCLOUD_API_KEY`.
2. Roots are the `--asset-id` assets, or else every asset of each `--asset-type` listed via `POST /v2/asset_types/<type>/search`.
3. For each asset, save `asset.json` (metadata and entity) and all its attachments. A pipeline version attachment is a zip (`pipeline.json`, `pipeline.yaml`); it is saved as `.zip` and extracted next to it.
4. Every UUID found in the asset entity or attachments is resolved with `GET /v2/assets/{id}`; if it is an asset in the project it is downloaded too, recursively. `data_asset` keeps metadata only (no data files).
5. For a pipeline, also save, for every version, the Tekton template (`<version_id>.tekton.yaml`) and the editor flow JSON (`<version_id>.flow.json`, same format as `pipeline.json` in a version zip) from `/apis/v1/pipeline_versions/{id}/templates?format=all`, and download the jobs whose `asset_ref` is the pipeline. Version `<pipeline_id>-0` is the working copy that trial runs execute; a pipeline never saved as a version only has this one. UUIDs in the templates are followed as in step 4.

Output layout: `output/<asset_type>/<name>-<asset_id>/{asset.json, <attachments>}`

| Option | Description |
| --- | --- |
| `--asset-type` (repeatable) | every asset of this type is a root, any type, e.g. `orchestration_flow` (pipelines), `data_intg_flow`, `job` |
| `--asset-id` (repeatable) | this asset is a root, any type (the pipeline id in the portal URL `.../orchestration-flow/<id>`); when given, `--asset-type` is ignored |
| `--output` | output directory, default `./output` |

One of `--asset-id` or `--asset-type` is required. Pipelines (`orchestration_flow`) additionally get their version templates and jobs downloaded.

Connection secrets are masked by the platform and are not downloaded.

## upload
`python -m davidkhala.ibm.watsonx.data.integration.upload --file <id>-0.flow.json --name <new name>`

Creates a new pipeline from `<version_id>.flow.json` (or a version `.zip`) written by `download`. References inside the file (parameter sets, jobs, flows) keep their original ids, so upload into the same project.

## delete
`python -m davidkhala.ibm.watsonx.data.integration.delete <asset id> [<asset id> ...]`

Deletes assets by id with `DELETE /v2/assets/{id}`, e.g. a pipeline created by `upload`. There is no confirmation and no asset type check.

## Test
```
uv run pytest tests/test_integration.py
```
