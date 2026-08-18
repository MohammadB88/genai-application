# Model-Specific NIM from S3

Deploys `meta/llama-3.2-1b-instruct` using the same per-model NIM image as
[`../llama321b/`](../llama321b/) (`nvcr.io/nim/meta/llama-3.2-1b-instruct:1.12.0`), but
sources the model weights from an S3-compatible bucket (in-cluster MinIO) via
`NIM_MODEL_PATH=s3://...` instead of letting the image pull them from the NGC catalog on
first start.

This is conceptually similar to [`../model-free/s3/`](../model-free/s3/), which does the
same S3-sourcing trick but with the generic (model-free) NIM-LLM image. This dir is
fully self-contained -- its own PVC/Deployment/Job to populate its own S3 path -- and
has no runtime or setup dependency on `../model-free/` or `../llama321b/`. Use this dir
when you want to pin a specific per-model image tag (as the rest of
`models/nvidia_nim/` does) while still sourcing weights from S3 -- e.g. for
restricted/air-gapped clusters that shouldn't reach NGC at model-serving time.

`NIM_MODEL_PATH` is documented as a general nim-llm configuration option, not something
exclusive to the model-free image -- see NVIDIA's
[Model-Free NIM docs](https://docs.nvidia.com/nim/large-language-models/latest/deployment/model-free-nim.html)
for the underlying mechanism.

![Overview: bootstrap phase downloads from NGC into a preload cache and syncs it to MinIO; runtime phase serves the model from that S3-cached copy](overview-model-s3.png)

## Before you deploy

The S3 bucket needs a populated NIM cache at
`s3://nim-model-artifacts/meta/llama-3-2-1b-instruct-modelspecific`. NVIDIA doesn't
document a standalone CLI for pre-populating an S3 bucket with NIM model artifacts. The
supported mechanism is that NIM builds its runtime manifest + downloaded weights into
`NIM_CACHE_PATH` (`/opt/nim/.cache`) on first start, and that's exactly the directory
structure `NIM_MODEL_PATH=s3://...` expects to read back later. So this dir runs a
private one-time bootstrap (its own PVC + Deployment, using the same per-model image as
`./deployment.yaml`) to build that cache once, then syncs it to MinIO.

`pvc-preload.yaml` is `ReadWriteMany`, so the steps below assume your storage class
supports RWX -- the sync Job can mount the same PVC the bootstrap Deployment is still
using, no scale-down required. If your storage class only supports `ReadWriteOnce`,
switch `pvc-preload.yaml` to that and scale `llama3-2-1b-instruct-s3-preload` to 0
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
   model into `llama3-2-1b-instruct-s3-preload-cache`:
   ```sh
   kubectl apply -f models/nvidia_nim/llama321b-s3/pvc-preload.yaml
   kubectl apply -f models/nvidia_nim/llama321b-s3/preload-bootstrap.yaml
   kubectl rollout status deployment/llama3-2-1b-instruct-s3-preload -n llms
   ```
3. Create the S3 credentials secret (defaults match the in-cluster MinIO instance from
   `s3_storage/minio_on_openshift/`, creds `minio` / `minio123` per this repo's
   defaults; see `secret.yaml` for the exact command):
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
   kubectl apply -f models/nvidia_nim/llama321b-s3/preload-s3-sync-job.yaml
   kubectl wait --for=condition=complete job/llama3-2-1b-instruct-s3-sync -n llms --timeout=30m
   ```
5. Clean up the bootstrap resources -- neither is needed at runtime:
   ```sh
   kubectl delete -f models/nvidia_nim/llama321b-s3/preload-bootstrap.yaml
   kubectl delete -f models/nvidia_nim/llama321b-s3/pvc-preload.yaml
   ```

## Deploy

```sh
NGC_API_KEY=nvapi-... STORAGE_CLASS=<your-storage-class> \
  ./env_preparation/models_deploy.sh nvidia_nim/llama321b-s3 -y
```

Or manually:

```sh
kubectl create namespace llms
oc create secret docker-registry nim-pull-secret -n llms \
  --docker-username='$oauthtoken' --docker-server='nvcr.io' \
  --docker-password='nvapi-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'
oc create secret generic s3-model-artifacts -n llms \
  --from-literal=AWS_ACCESS_KEY_ID='minio' \
  --from-literal=AWS_SECRET_ACCESS_KEY='minio123' \
  --from-literal=AWS_REGION='us-east-1' \
  --from-literal=AWS_ENDPOINT_URL='http://minio-service.s3-storage.svc.cluster.local:9000' \
  --from-literal=AWS_S3_USE_PATH_STYLE='true'
kubectl apply -k models/nvidia_nim/llama321b-s3/
kubectl rollout status deployment/llama3-2-1b-instruct-s3 -n llms
```

(`NGC_API_KEY` is only needed here to build `nim-pull-secret` for pulling the container
image -- the model weights themselves come from S3, not NGC.)

## Test

```sh
curl -sk "https://$(oc get route llama3-2-1b-instruct-s3 -n llms -o jsonpath='{.spec.host}')/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{"model":"meta/llama-3.2-1b-instruct","messages":[{"role":"user","content":"Hello!"}]}'
```

## System Topology

![llama321b-s3 overview: system topology -- bootstrap namespace subsystem feeding MinIO S3, which the runtime namespace subsystem reads from to serve meta/llama-3.2-1b-instruct](llama321b-s3.svg)
