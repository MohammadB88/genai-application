# Model-Free NIM

Deploys `meta/llama-3.2-1b-instruct` using [Model-Free NIM](https://docs.nvidia.com/nim/large-language-models/latest/deployment/model-free-nim.html):
a single generic NIM-LLM container image (not the per-model images used elsewhere in
this repo, e.g. `models/nvidia_nim/llama321b/`) that is told what to serve via the
`NIM_MODEL_PATH` env var, instead of via the image tag.

Three independent, self-contained kustomize dirs are provided:

| Dir | Approach |
|---|---|
| [`ngc/`](ngc/) | `NIM_MODEL_PATH=ngc://...` -- artifacts pulled directly from the NGC catalog over the internet at container startup. Plain `Deployment` + PVC + Service + Route + ServiceMonitor. |
| [`s3/`](s3/) | `NIM_MODEL_PATH=s3://...` -- artifacts pulled from an S3-compatible bucket (in-cluster MinIO). Plain `Deployment` + PVC + Service + Route + ServiceMonitor. |
| [`dynamo-s3/`](dynamo-s3/) | Same S3 sourcing as `s3/`, but served through the NVIDIA Dynamo Operator's disaggregated Frontend/Worker `DynamoGraphDeployment` instead of a plain `Deployment` -- see its own section below. |

All three cache downloaded/converted artifacts on a PVC mounted at `/opt/nim/.cache`
(`NIM_CACHE_PATH`), so a pod restart doesn't re-download.

`env_preparation/models_deploy.sh` discovers all three dirs automatically (it recurses
for `kustomization.yaml`), and will auto-create the `ngc-api-key` / `nim-pull-secret`
secrets for any of them (any `nvidia_nim/*` path). It does **not** auto-create the
`s3-model-artifacts` secret needed by `s3/` or `dynamo-s3/` -- see below.

## Before you deploy (both approaches)

Find the current generic NIM-LLM image tag: NGC Catalog -> "NIM for LLMs", and replace
`<REPLACE_WITH_NIM_LLM_IMAGE_TAG>` in `ngc/deployment.yaml` and `s3/deployment.yaml`.

## Approach 1: direct from NGC catalog

```sh
NGC_API_KEY=nvapi-... STORAGE_CLASS=<your-storage-class> \
  ./env_preparation/models_deploy.sh nvidia_nim/model-free/ngc -y
```

Or manually:

```sh
kubectl create namespace llms
oc create secret docker-registry nim-pull-secret -n llms \
  --docker-username='$oauthtoken' --docker-server='nvcr.io' \
  --docker-password='nvapi-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'
oc create secret generic ngc-api-key -n llms \
  --from-literal=NGC_API_KEY='nvapi-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'
kubectl apply -k models/nvidia_nim/model-free/ngc/
kubectl rollout status deployment/llama-3-2-1b-model-free-ngc -n llms
```

The cluster needs outbound internet access to `nvcr.io` / NGC for this to work.

## Approach 2: from S3 (MinIO)

![Overview: bootstrap phase downloads from NGC into a preload cache and syncs it to MinIO; runtime phase serves the model from that S3-cached copy](overview-model-s3.png)

NVIDIA doesn't document a standalone CLI for pre-populating an S3 bucket with NIM model
artifacts. The supported mechanism is that NIM builds its runtime manifest + downloaded
weights into `NIM_CACHE_PATH` (`/opt/nim/.cache`) on first start, and that's exactly the
directory structure `NIM_MODEL_PATH=s3://...` expects to read back later. So `s3/` runs
a private one-time bootstrap (its own PVC + Deployment, not `ngc/`'s) to build that
cache once, then syncs it to MinIO.

`pvc-preload.yaml` is `ReadWriteMany`, so the steps below assume your storage class
supports RWX -- the sync Job can mount the same PVC the bootstrap Deployment is still
using, no scale-down required. If your storage class only supports `ReadWriteOnce`,
switch `pvc-preload.yaml` to that and scale `llama-3-2-1b-model-free-s3-preload` to 0
before running the sync Job.

1. Make sure `ngc-api-key` and `nim-pull-secret` exist in `llms` (created automatically
   if you've already run `models_deploy.sh` against any `nvidia_nim/*` model; otherwise
   create them manually):
   ```sh
   oc create secret docker-registry nim-pull-secret -n llms \
     --docker-username='$oauthtoken' --docker-server='nvcr.io' \
     --docker-password='nvapi-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'
   oc create secret generic ngc-api-key -n llms \
     --from-literal=NGC_API_KEY='nvapi-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'
   ```
2. Apply the bootstrap PVC + Deployment and wait until it's ready -- this downloads the
   model into `llama-3-2-1b-model-free-s3-preload-cache`:
   ```sh
   kubectl apply -f models/nvidia_nim/model-free/s3/pvc-preload.yaml
   kubectl apply -f models/nvidia_nim/model-free/s3/preload-bootstrap.yaml
   kubectl rollout status deployment/llama-3-2-1b-model-free-s3-preload -n llms
   ```
3. Create the S3 credentials secret (defaults match the in-cluster MinIO instance from
   `s3_storage/minio_on_openshift/`, creds `minio` / `minio123` per this repo's defaults):
   ```sh
   oc create secret generic s3-model-artifacts -n llms \
     --from-literal=AWS_ACCESS_KEY_ID='minio' \
     --from-literal=AWS_SECRET_ACCESS_KEY='minio123' \
     --from-literal=AWS_REGION='us-east-1' \
     --from-literal=AWS_ENDPOINT_URL='http://minio-service.s3-storage.svc.cluster.local:9000' \
     --from-literal=AWS_S3_USE_PATH_STYLE='true'
   ```
4. Sync the cache to MinIO (creates the `nim-model-artifacts` bucket if missing) --
   this can run right after step 2, while the bootstrap Deployment is still up:
   ```sh
   kubectl apply -f models/nvidia_nim/model-free/s3/preload-s3-sync-job.yaml
   kubectl wait --for=condition=complete job/llama-3-2-1b-model-free-s3-sync -n llms --timeout=30m
   ```
5. Clean up the bootstrap resources -- neither is needed at runtime:
   ```sh
   kubectl delete -f models/nvidia_nim/model-free/s3/preload-bootstrap.yaml
   kubectl delete -f models/nvidia_nim/model-free/s3/pvc-preload.yaml
   ```
6. Deploy the S3-sourced variant:
   ```sh
   kubectl apply -k models/nvidia_nim/model-free/s3/
   kubectl rollout status deployment/llama-3-2-1b-model-free-s3 -n llms
   ```
   (`./env_preparation/models_deploy.sh nvidia_nim/model-free/s3` also works here -- it
   patches the PVC storage class and waits for readiness -- but it won't create the
   `s3-model-artifacts` secret from step 3, so create that first.)

From then on, `s3/deployment.yaml` never needs to reach NGC or the internet -- only the
in-cluster MinIO -- which is the point of this approach for restricted/air-gapped
clusters.

## Approach 3: from S3, via the Dynamo Operator (disaggregated Frontend/Worker)

`dynamo-s3/` demonstrates the same S3-sourced Model-Free NIM as `s3/`, but served
through the NVIDIA Dynamo Operator's disaggregated serving pattern (a
`DynamoGraphDeployment` with separate `Frontend` and `Worker` components) instead of a
plain `apps/v1` `Deployment`. It's adapted down from an NVIDIA NIM recipe originally
written for a 550B-parameter model on 8x H200 (TP=8) to this repo's existing
single-GPU `meta/llama-3.2-1b-instruct` -- the multi-GPU tensor-parallel,
speculative-decode, and KV-aware routing tuning from that recipe don't apply at this
scale and were dropped; see the comments in `dynamo-s3/deployment.yaml`.

**Extra prerequisite**: the Dynamo Operator + its CRDs must already be installed in the
cluster. That's not managed by this repo -- `kubectl apply -k dynamo-s3/` will fail with
`no matches for kind "DynamoGraphDeployment"` if it isn't.

Steps 1-5 (bootstrap PVC/Deployment, sync Job, `s3-model-artifacts` secret) are
identical to `s3/`'s, just against files in `dynamo-s3/` instead -- it doesn't depend on
`s3/` or `ngc/` having been deployed. Once the S3 bucket is populated:

```sh
kubectl apply -k models/nvidia_nim/model-free/dynamo-s3/
kubectl get dynamographdeployment llama-3-2-1b-dynamo-s3 -n llms -w
```

There's no `service.yaml` in `dynamo-s3/` -- the Dynamo Operator creates the Frontend
and Worker Services itself once it reconciles the `DynamoGraphDeployment`.
`route.yaml` / `servicemonitor.yaml` target the Frontend Service by the Operator's
observed `<name>-frontend` naming convention; run
`kubectl get svc -n llms` after deploying to confirm the actual name for your Operator
version and adjust those two files if it differs.

## Test

```sh
# ngc/
curl -sk "https://$(oc get route llama-3-2-1b-model-free-ngc -n llms -o jsonpath='{.spec.host}')/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{"model":"llama-3.2-1b-instruct","messages":[{"role":"user","content":"Hello!"}]}'

# s3/
curl -sk "https://$(oc get route llama-3-2-1b-model-free-s3 -n llms -o jsonpath='{.spec.host}')/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{"model":"llama-3.2-1b-instruct","messages":[{"role":"user","content":"Hello!"}]}'

# dynamo-s3/
curl -sk "https://$(oc get route llama-3-2-1b-dynamo-s3 -n llms -o jsonpath='{.spec.host}')/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{"model":"llama-3.2-1b-instruct","messages":[{"role":"user","content":"Hello!"}]}'
```
